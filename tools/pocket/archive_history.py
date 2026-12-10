#!/usr/bin/env python3
"""把推送（digest.json 与 history/*.json）归档到 COS，本地一份都不删。

跑法（cron，每 6 小时，digest.py 之后）：

    python3 tools/pocket/archive_history.py [--dry-run]

为什么：用户要求「保留所有历史推送」，本地目录（/srv/hermes/pocket/<secret>/）
是唯一给 App 读的地方，但它只有一块盘、也没备份。历史不再按 30 天删之后，
这里给每一批做一个 COS 副本，盘坏了 / 误删了还能捞回来。

布局（与 upload_logs.py 同一个桶、同一份凭据）：

    本地  /srv/hermes/pocket/<secret>/digest.json          →  COS pocket/digest/<secret>/digest.json
    本地  /srv/hermes/pocket/<secret>/history/<id>.json    →  COS pocket/digest/<secret>/history/<id>.json
    本地  /srv/hermes/pocket/<secret>/history/index.json   →  COS pocket/digest/<secret>/history/index.json

幂等：按「文件名 → 字节数」的本地记录跳过没变的文件（每个文件只在上传成功后
才记进记录）；记录文件在 ~/.cache/pocket-digest/cos-archive.json，坏掉就当空表
重传一遍——重复上传是安全的，漏传不是。
"""
from __future__ import annotations

import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SECRET_CONFIG = os.path.join(HERE, 'publish.json')
STATE_FILE = os.path.join(os.path.expanduser('~'), '.cache', 'pocket-digest', 'cos-archive.json')
LOCAL_ROOT = '/srv/hermes/pocket'
PREFIX = 'pocket/digest'


def load_cos():
    """读 COS 凭据并返回 (client, bucket)；凭据文件缺失就退出（cron 里会留日志）。"""
    path = os.environ.get('COS_ENV_FILE', '/root/.secrets/cos.env')
    try:
        with open(path, encoding='utf-8') as handle:
            for line in handle:
                line = line.strip()
                if line and not line.startswith('#') and '=' in line:
                    key, value = line.split('=', 1)
                    os.environ.setdefault(key.strip(), value.strip())
    except FileNotFoundError:
        sys.exit(f'缺少 {path}')
    from qcloud_cos import CosConfig, CosS3Client
    return (
        CosS3Client(CosConfig(Region=os.environ['COS_REGION'],
                              SecretId=os.environ['COS_SECRET_ID'],
                              SecretKey=os.environ['COS_SECRET_KEY'])),
        os.environ['COS_BUCKET'],
    )


def secret_of() -> str:
    """发布目录名（publish.json 的 path）；它同时是 App 的访问凭据。"""
    try:
        with open(SECRET_CONFIG, encoding='utf-8') as handle:
            return str(json.load(handle)['path']).strip()
    except (FileNotFoundError, KeyError, json.JSONDecodeError, TypeError, OSError) as exc:
        sys.exit(f'读不到 {SECRET_CONFIG}：{type(exc).__name__}')


def load_state() -> dict[str, int]:
    try:
        with open(STATE_FILE, encoding='utf-8') as handle:
            value = json.load(handle)
        return {str(k): int(v) for k, v in value.items()} if isinstance(value, dict) else {}
    except (FileNotFoundError, json.JSONDecodeError, ValueError, OSError, TypeError):
        return {}


def save_state(state: dict[str, int]) -> None:
    os.makedirs(os.path.dirname(STATE_FILE), exist_ok=True)
    tmp = STATE_FILE + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as handle:
        json.dump(state, handle, ensure_ascii=False, sort_keys=True, indent=0)
    os.replace(tmp, STATE_FILE)


def local_files(root: str) -> list[tuple[str, str]]:
    """(本地路径, COS 里的相对 key) —— digest.json 与 history/ 下的 json。"""
    out: list[tuple[str, str]] = []
    digest = os.path.join(root, 'digest.json')
    if os.path.isfile(digest):
        out.append((digest, 'digest.json'))
    history = os.path.join(root, 'history')
    if os.path.isdir(history):
        for name in sorted(os.listdir(history)):
            if name.endswith('.json'):
                out.append((os.path.join(history, name), f'history/{name}'))
    return out


def main() -> int:
    dry_run = '--dry-run' in sys.argv[1:]
    secret = secret_of()
    root = os.path.join(LOCAL_ROOT, secret)
    if not os.path.isdir(root):
        print(f'没有本地目录 {root}，跳过')
        return 0
    files = local_files(root)
    if not files:
        print('没有可归档的文件')
        return 0

    state = load_state()
    pending = [(path, rel) for path, rel in files
               if state.get(rel) != os.path.getsize(path)]
    print(f'共 {len(files)} 个文件，待上传 {len(pending)} 个'
          f'{"（dry-run）" if dry_run else ""}')
    if dry_run or not pending:
        return 0

    client, bucket = load_cos()
    for path, rel in pending:
        key = f'{PREFIX}/{secret}/{rel}'
        size = os.path.getsize(path)
        client.upload_file(
            Bucket=bucket, Key=key, LocalFilePath=path,
            ContentType='application/json', CacheControl='private, max-age=0',
            EnableMD5=False, MAXThread=2,
        )
        state[rel] = size
        save_state(state)                 # 每个文件成功就落一次，半路失败不丢进度
        print(f'archived {rel} ({size} B) → {key}')
    print(f'完成：{len(pending)} 个文件')
    return 0


if __name__ == '__main__':
    sys.exit(main())
