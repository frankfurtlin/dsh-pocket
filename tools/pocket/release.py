#!/usr/bin/env python3
"""一条命令把「CNB 云端构建并已签名」的 release 包发布到所有对外位置。

本地构建已彻底禁用（2026-12-17）：这个脚本只发布 CNB 产物，不会构建，也拒绝
`app/build/` 里的本地 APK。发布不靠记忆，任何一步失败就整体中止，不会出现
「Release 更新了但清单没更新」这种半发布状态：

    CHANGELOG.md        版本段必须存在，否则拒绝发布（Release 说明直接取自它）
    COS 上的 APK        pocket/apk/dsh-pocket-<ver>-<build>-arm64.apk（不可变缓存）
    GitHub Release      v<ver>，说明取 CHANGELOG 对应段
    COS 上的清单        pocket/update.json —— App 的自动检查读的就是它

清单里的下载地址指向 **COS**（国内直连快），GitHub Release 作为归档与来源记录。
APK 一旦上传就不再覆盖：路径里带版本号与 build 号，清单更新只是换一个指针。

用法：

    git push origin main                            # CNB 云端编译（未签名包作为提交附件）
    python3 tools/pocket/cnb_release.py             # 等附件 → 签名 → 发布（推荐一条命令）
    # 或分步：
    python3 tools/pocket/cnb_fetch_sign.py          # 附件 → dist/app-arm64-release.apk
    python3 tools/pocket/release.py                 # 只发布，不构建
    python3 tools/pocket/release.py --dry-run       # 只检查与打印，不写任何远程
    python3 tools/pocket/release.py --skip-github   # 只发 COS + 清单

前置：`app/pubspec.yaml` 的 version 与 `app/lib/state/app_info.dart` 一致，
CHANGELOG.md 里有这个版本的段落，`/root/.secrets/cos.env` 可读，`gh` 已登录。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import time
import urllib.request
from datetime import datetime, timedelta, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import manifest_sign  # noqa: E402 — 清单签名，见该文件头

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
APP = os.path.join(ROOT, 'app')
# 默认只发布 CNB 构建、cnb_fetch_sign.py 签名后的产物；本地构建已禁用。
DEFAULT_APK = os.path.join(ROOT, 'dist/app-arm64-release.apk')
CHANGELOG = os.path.join(ROOT, 'CHANGELOG.md')
PUBSPEC = os.path.join(APP, 'pubspec.yaml')
APP_INFO = os.path.join(APP, 'lib/state/app_info.dart')

COS_ENV = '/root/.secrets/cos.env'
PREFIX = 'apps/pocket'
# 过渡期：1.1.2 及更早读的是 /pocket/update.json。等所有在用的版本都 ≥1.1.3
# 之后可以删掉这条，把 LEGACY_PREFIX 置空。
LEGACY_PREFIX = 'pocket'
REPO = 'frankfurtlin/dsh-pocket'
SIGNER = 'CN=DSH Pocket'
TZ = timezone(timedelta(hours=8))


class Fail(Exception):
    """A precondition the release must not skip past."""


def sh(*args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(args, capture_output=True, text=True, cwd=ROOT)
    if check and result.returncode != 0:
        raise Fail(f'命令失败：{" ".join(args)}\n{result.stderr.strip()[:400]}')
    return result


def read_version() -> tuple[str, str, str]:
    """(完整版本 1.1.0+5, 名字 1.1.0, build 5)"""
    text = open(PUBSPEC, encoding='utf-8').read()
    match = re.search(r'^version:\s*(\S+)\s*$', text, re.M)
    if not match:
        raise Fail('pubspec.yaml 里找不到 version')
    full = match.group(1)
    name, _, build = full.partition('+')
    if not build:
        raise Fail(f'version 缺少 build 号：{full}')

    info = open(APP_INFO, encoding='utf-8').read()
    if f"defaultValue: '{full}'" not in info:
        raise Fail(
            f'app/lib/state/app_info.dart 的默认版本不是 {full}；'
            '两处必须一致，否则「关于」页和 APK 会打架'
        )
    return full, name, build


def changelog_section(name: str) -> str:
    """CHANGELOG.md 里 `## <name> · …` 那一段（不含标题行）。"""
    text = open(CHANGELOG, encoding='utf-8').read()
    lines = text.split('\n')
    start = None
    for index, line in enumerate(lines):
        if re.match(rf'^##\s+{re.escape(name)}(\s|·|$)', line):
            start = index
            break
    if start is None:
        raise Fail(f'CHANGELOG.md 里没有 {name} 的段落；先在 CHANGELOG 里写清变化再发布')
    body: list[str] = []
    for line in lines[start + 1:]:
        if line.startswith('## '):
            break
        body.append(line)
    section = '\n'.join(body).strip()
    if not section:
        raise Fail(f'CHANGELOG.md 的 {name} 段落是空的')
    return section


def resolve_apk(explicit: str | None) -> str:
    """选出可发布的 APK：只接受 CNB 构建并签名的产物，拒绝本地 app/build 包。"""
    apk = explicit if explicit is not None else DEFAULT_APK
    build_root = os.path.realpath(os.path.join(APP, 'build'))
    resolved = os.path.realpath(apk)
    if resolved == build_root or resolved.startswith(build_root + os.sep):
        raise Fail(
            '本地构建已禁用：不能发布 app/build 里的 APK；'
            '请用 CNB 构建并由 cnb_fetch_sign.py 签名的 dist/app-arm64-release.apk'
        )
    if not os.path.exists(apk):
        raise Fail(
            f'没有 release 包：{apk}\n'
            '先让 CNB 云端编译并签名：git push origin main → python3 tools/pocket/cnb_release.py'
        )
    return apk


def verify_apk(path: str, name: str, build: str) -> None:
    if not os.path.exists(path):
        raise Fail(
            f'没有 release 包：{path}\n'
            '先让 CNB 云端编译并签名：git push origin main → python3 tools/pocket/cnb_release.py'
        )

    build_tools = sorted(
        (os.path.join('/root/toolchain/android/build-tools', d)
         for d in os.listdir('/root/toolchain/android/build-tools')),
        key=lambda p: [int(x) for x in re.findall(r'\d+', os.path.basename(p)) or [0]],
    )
    if not build_tools:
        raise Fail('找不到 Android build-tools')
    aapt = os.path.join(build_tools[-1], 'aapt')
    apksigner = os.path.join(build_tools[-1], 'apksigner')
    java = '/root/toolchain/jdk/bin'

    env = {**os.environ, 'PATH': f'{java}:{os.environ.get("PATH", "")}'}
    badging = subprocess.run([aapt, 'dump', 'badging', path], capture_output=True, text=True, env=env).stdout
    if "package: name='top.frankfurtlin.dshpocket'" not in badging:
        raise Fail(f'APK 不是新包 top.frankfurtlin.dshpocket：\n{badging.splitlines()[:1]}')
    if f"versionName='{name}'" not in badging:
        raise Fail(f'APK 的 versionName 不是 {name}：\n{badging.splitlines()[:1]}')
    if f"versionCode='{build}'" not in badging:
        raise Fail(f'APK 的 versionCode 不是 {build}（pubspec 的 +{build}）')
    if "native-code: 'arm64-v8a'" not in badging:
        raise Fail('这个包不是 arm64-v8a')

    certs = subprocess.run([apksigner, 'verify', '--print-certs', path],
                           capture_output=True, text=True, env=env)
    if certs.returncode != 0 or SIGNER not in certs.stdout:
        raise Fail(f'签名不对（应为 {SIGNER}）：\n{certs.stdout[:300]}{certs.stderr[:200]}')


def digest_of(path: str) -> tuple[str, int]:
    hasher = hashlib.sha256()
    with open(path, 'rb') as body:
        for chunk in iter(lambda: body.read(1 << 20), b''):
            hasher.update(chunk)
    return hasher.hexdigest(), os.path.getsize(path)


def cos_client():
    for line in open(COS_ENV, encoding='utf-8'):
        line = line.strip()
        if line and not line.startswith('#') and '=' in line:
            key, value = line.split('=', 1)
            os.environ.setdefault(key.strip(), value.strip())
    from qcloud_cos import CosConfig, CosS3Client

    client = CosS3Client(CosConfig(Region=os.environ['COS_REGION'],
                                   SecretId=os.environ['COS_SECRET_ID'],
                                   SecretKey=os.environ['COS_SECRET_KEY']))
    return client, os.environ['COS_BUCKET'], os.environ['COS_EO_DOMAIN'].rstrip('/')


def upload_apk(client, bucket: str, eo: str, path: str, key: str) -> str:
    size = os.path.getsize(path)
    with open(path, 'rb') as body:
        client.put_object(
            Bucket=bucket, Key=key, Body=body, ContentLength=str(size),
            ContentType='application/vnd.android.package-archive',
            # 路径里带版本号，内容永不变：浏览器与 CDN 都可以长缓存。
            CacheControl='public, max-age=31536000, immutable',
        )
    return f'{eo}/{key}'


def github_release(name: str, apk: str, asset: str, notes: str, tag: str, dry: bool) -> str:
    # gh 用本地文件名当资产名，所以先复制成目标名字再传（改名的 CDN 路径会 404）。
    named = f'/tmp/{asset}'
    if not dry:
        import shutil
        shutil.copyfile(apk, named)
    apk = named if not dry else apk
    existing = sh('gh', 'release', 'view', tag, '-R', REPO, check=False)
    if existing.returncode != 0:
        if dry:
            return f'（dry-run）将创建 Release {tag}'
        sh('gh', 'release', 'create', tag, apk, '-R', REPO,
           '--title', f'DSH Pocket {name}', '--notes-file', '/tmp/dsh-release-notes.md',
           '--latest')
        return f'Release {tag} 已创建'

    if dry:
        return f'（dry-run）Release {tag} 已存在，将更新说明与资产'
    sh('gh', 'release', 'edit', tag, '-R', REPO,
       '--title', f'DSH Pocket {name}', '--notes-file', '/tmp/dsh-release-notes.md', '--latest')
    sh('gh', 'release', 'upload', tag, f'{apk}#{asset}', '-R', REPO, '--clobber')
    return f'Release {tag} 已更新'


def write_manifest(client, bucket: str, eo: str, full: str, name: str,
                   url: str, asset: str, size: int, digest: str, notes: str,
                   rollout: int = 100) -> str:
    manifest = {
        'schema': 1,
        'version': full,
        'tag': f'v{name}',
        'assets': {'arm64': {'name': asset, 'url': url, 'size': size, 'sha256': digest}},
        'notes': notes,
        'publishedAt': datetime.now(TZ).isoformat(timespec='seconds'),
        # 灰度：百分数，App 用 deviceId+版本号哈希分桶，只有落在前 N% 的设备自动提示。
        'rollout': rollout,
    }
    try:
        manifest = manifest_sign.sign(manifest)
    except manifest_sign.SignError as error:
        raise Fail(f'清单签名失败，不能发布：{error}') from error
    body = json.dumps(manifest, ensure_ascii=False, indent=1).encode()
    for prefix in filter(None, (PREFIX, LEGACY_PREFIX)):
        client.put_object(Bucket=bucket, Key=f'{prefix}/update.json', Body=body,
                          ContentType='application/json', CacheControl='public, max-age=60')
    return f'{eo}/{PREFIX}/update.json'


def read_manifest(url: str, expect_version: str, budget_seconds: float = 90.0) -> dict:
    """读回清单；CDN 的 max-age=60 可能还在发上一版，按预算重试。"""
    started = time.time()
    last = ''
    while True:
        probe = f'{url}?__cb={int(time.time() * 1000)}'
        try:
            with urllib.request.urlopen(probe, timeout=30) as response:
                published = json.loads(response.read())
            if published.get('version') == expect_version:
                return published
            last = str(published.get('version'))
        except Exception as error:  # noqa: BLE001 — 重试预算内都算「还没生效」
            last = f'{type(error).__name__}'
        if time.time() - started >= budget_seconds:
            print(f'校验      等了 {budget_seconds:.0f}s 清单仍是 {last}，按发布结果继续（内容已写入）')
            with urllib.request.urlopen(f'{url}?__cb={int(time.time() * 1000)}', timeout=30) as response:
                return json.loads(response.read())
        time.sleep(3)


def verify_public(url: str, expect_bytes: int | None = None) -> None:
    try:
        with urllib.request.urlopen(url, timeout=30) as response:
            status = response.status
            length = response.headers.get('Content-Length')
    except Exception as error:  # noqa: BLE001 — a failing check should read like one
        raise Fail(f'发布后无法访问 {url}：{error}') from error
    if status != 200:
        raise Fail(f'{url} 返回 {status}')
    if expect_bytes is not None and length and int(length) != expect_bytes:
        raise Fail(f'{url} 的大小是 {length}，应为 {expect_bytes}')


def main() -> int:
    parser = argparse.ArgumentParser(description='发布 DSH Pocket 的 release 包')
    parser.add_argument('--dry-run', action='store_true', help='只检查，不写任何远程')
    parser.add_argument('--skip-github', action='store_true', help='不创建/更新 GitHub Release')
    parser.add_argument('--skip-cos', action='store_true', help='只发 GitHub Release（清单写 GitHub 地址）')
    parser.add_argument(
        '--rollout',
        type=int,
        default=100,
        help='清单里的灰度百分比（0-100，默认 100 全量）；只影响自动提示，手动检查照样能看到',
    )
    parser.add_argument(
        '--apk',
        help='指定要发布的 APK（默认 dist/app-arm64-release.apk，由 cnb_fetch_sign.py 生成）；'
             '不接受 app/build 里的本地构建产物。',
    )
    args = parser.parse_args()

    full, name, build = read_version()
    notes = changelog_section(name)
    apk = resolve_apk(args.apk)
    print(f'版本      {full}')
    print(f'APK       {apk}')

    verify_apk(apk, name, build)
    digest, size = digest_of(apk)
    print(f'尺寸      {size / 1048576:.1f} MB')
    print(f'sha256    {digest}')
    print(f'说明      CHANGELOG 的 {name} 段（{len(notes.splitlines())} 行）')

    asset = f'dsh-pocket-{name}-{build}-arm64.apk'
    tag = f'v{name}'
    notes_file = '/tmp/dsh-release-notes.md'
    with open(notes_file, 'w', encoding='utf-8') as handle:
        handle.write(notes + '\n\n')
        handle.write('## Install\n\n```bash\n')
        handle.write(f'curl -LO https://static.frankfurtlin.top/{PREFIX}/apk/{asset}\n')
        handle.write('```\n\nAndroid 8.0+, arm64. New package: install fresh and reconfigure hosts/permissions; the old app data is not imported.\n')

    client, bucket, eo = cos_client()
    url = f'{eo}/{PREFIX}/apk/{asset}'
    if not args.skip_cos:
        if args.dry_run:
            print(f'（dry-run）将上传 {PREFIX}/apk/{asset}')
        else:
            url = upload_apk(client, bucket, eo, apk, f'{PREFIX}/apk/{asset}')
            print(f'COS 上传  {url}')

    manifest_url = ''
    if not args.skip_cos:
        if args.dry_run:
            manifest_url = f'{eo}/{PREFIX}/update.json'
            probe = manifest_sign.sign({
                'schema': 1, 'version': full, 'tag': f'v{name}',
                'assets': {'arm64': {'name': asset, 'url': url, 'size': size, 'sha256': digest}},
                'notes': notes, 'publishedAt': datetime.now(TZ).isoformat(timespec='seconds'),
                'rollout': args.rollout,
            })
            if not manifest_sign.verify(probe):
                raise Fail('清单签名自检失败（私钥或规范化规则有问题），不能发布')
            print(f'（dry-run）将写清单 {manifest_url}（签名 ✓，rollout {args.rollout}%）')
        else:
            manifest_url = write_manifest(client, bucket, eo, full, name, url, asset, size, digest, notes,
                                          rollout=args.rollout)
            print(f'清单      {manifest_url}')

    if not args.skip_github:
        print(github_release(name, apk, asset, notes, tag, args.dry_run))

    if not args.dry_run:
        verify_public(url, size)
        print(f'校验      {url} 可访问')
        if manifest_url:
            # 清单的 Cache-Control 是 max-age=60：刚写完就去读，CDN 还可能在
            # 发上一版（2026-12-04 就这样误报过一次「清单里的版本是旧版」）。
            # 这里按发布后的 90 秒预算重试，并在 URL 上带 __cb 绕开边缘缓存。
            published = read_manifest(manifest_url, full)
            if published.get('version') != full:
                raise Fail(f'清单里的版本是 {published.get("version")}，应为 {full}')
            print(f'校验      清单版本 {published["version"]} ✓')
            if not manifest_sign.verify(published):
                raise Fail('发布出去的清单验签失败（公钥见 tools/pocket/manifest_sign.py）')
            print('校验      清单签名 ✓')

    print('\n发布完成。')
    print(f'  安装包  {url}')
    print(f'  版本    {full}')
    print(f'  字节    {size}')
    print(f'  sha256  {digest}')
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except Fail as failure:
        print(f'\n中止：{failure}', file=sys.stderr)
        sys.exit(1)
