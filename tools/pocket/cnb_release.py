#!/usr/bin/env python3
"""从「CNB 构建完成」一路走到「手机上能收到更新」，不需要人盯着。

之前这一段是两个手工步骤：等附件（cnb_fetch_sign.py 之前要人轮询）、再跑
release.py。第二次做同一件事就该有工具，所以合成一个：

    python3 tools/pocket/cnb_release.py              # 等 main 最新提交
    python3 tools/pocket/cnb_release.py --commit X   # 指定提交
    python3 tools/pocket/cnb_release.py --no-publish # 只下载+签名
    python3 tools/pocket/cnb_release.py --wait 1800  # 等附件的秒数

幂等：如果线上清单已经是这个版本，直接跳过（重复运行不会重复发布）。

建议用**后台作业**跑（DSH 的 run_in_background / cron），这样退出码会通知到人；
用 nohup 起的进程不会叫醒任何人 —— 2026-12-04 就是这样漏掉过一次发布。
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
LOG = '/root/logs/pocket/cnb-release.log'
MANIFEST = 'https://static.frankfurtlin.top/apps/pocket/update.json'
ATTACHMENT = ('https://cnb.cool/frankslin/frankfurtlin/dsh-pocket'
              '/-/commit-assets/download/{commit}/app-release-unsigned.apk')


class Fail(RuntimeError):
    """不该被跳过的前置条件。"""


def log(message: str) -> None:
    line = f'{time.strftime("%F %T")} {message}'
    print(line, flush=True)
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        with open(LOG, 'a', encoding='utf-8') as handle:
            handle.write(line + '\n')
    except OSError:
        pass


def head_commit() -> str:
    done = subprocess.run(['git', '-C', ROOT, 'rev-parse', 'HEAD'], capture_output=True, text=True, check=True)
    return done.stdout.strip()


def version_of(commit: str) -> str:
    """这个提交的 pubspec 版本（完整 `1.6.1+32`）。"""
    done = subprocess.run(['git', '-C', ROOT, 'show', f'{commit}:app/pubspec.yaml'],
                          capture_output=True, text=True)
    if done.returncode != 0:
        raise Fail(f'读不到 {commit[:8]} 的 pubspec.yaml')
    for line in done.stdout.splitlines():
        if line.startswith('version:'):
            return line.split(':', 1)[1].strip()
    raise Fail(f'{commit[:8]} 的 pubspec.yaml 没有 version')


def published_version() -> str:
    try:
        with urllib.request.urlopen(f'{MANIFEST}?__cb={int(time.time() * 1000)}', timeout=30) as response:
            return str(json.loads(response.read()).get('version') or '')
    except Exception:  # noqa: BLE001 — 读不到就当没发布过
        return ''


def asset_ready(commit: str) -> bool:
    url = ATTACHMENT.format(commit=commit)
    try:
        request = urllib.request.Request(url, headers={'User-Agent': 'dsh-pocket-release/1.0'})
        with urllib.request.urlopen(request, timeout=60) as response:
            head = response.read(2)
        return head == b'PK'
    except Exception:  # noqa: BLE001 — 404 = 还没构建完
        return False


def run(*args: str) -> None:
    log(f'$ {" ".join(args)}')
    done = subprocess.run(args, cwd=ROOT)
    if done.returncode != 0:
        raise Fail(f'{" ".join(args)} 退出码 {done.returncode}')


def main() -> int:
    parser = argparse.ArgumentParser(description='CNB 构建 → 签名 → 发布，一条命令')
    parser.add_argument('--commit', help='要发布的提交（默认 main 的 HEAD）')
    parser.add_argument('--wait', type=int, default=2700, help='等附件的最长秒数（默认 45 分钟）')
    parser.add_argument('--no-publish', action='store_true', help='只下载+签名，不发布')
    args = parser.parse_args()

    commit = args.commit or head_commit()
    full = version_of(commit)
    log(f'提交 {commit[:8]} 版本 {full}')

    online = published_version()
    if online == full:
        log(f'线上清单已经是 {full}，跳过（幂等）')
        return 0

    deadline = time.time() + args.wait
    while not asset_ready(commit):
        if time.time() >= deadline:
            raise Fail(f'等了 {args.wait}s 仍未等到 {commit[:8]} 的构建附件')
        log('附件还没就绪，60s 后再看')
        time.sleep(60)

    log('附件就绪，下载 + 签名')
    run(sys.executable, os.path.join(HERE, 'cnb_fetch_sign.py'), '--commit', commit)
    if args.no_publish:
        log('按 --no-publish 停在这里（已签好 dist/app-arm64-release.apk）')
        return 0

    log('发布到 COS + 清单 + GitHub Release')
    run(sys.executable, os.path.join(HERE, 'release.py'))
    log(f'完成：线上清单 {published_version()}')
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except Fail as error:
        log(f'中止：{error}')
        sys.exit(1)
