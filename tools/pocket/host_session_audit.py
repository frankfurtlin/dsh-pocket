#!/usr/bin/env python3
"""DSH 主机会话日志体检（P2 可观测性 / 保留策略）。

只读扫描 ~/.dsh/sessions：压缩大小、事件行数（只解压最大的几个）、按年龄分桶。
可选 --archive-older-than N：把超过 N 天的会话目录移到备份目录（默认 dry-run，
需要 --apply），不删除，不动仍在运行的会话（通过最近修改时间判断）。

用法：
    python3 tools/pocket/host_session_audit.py
    python3 tools/pocket/host_session_audit.py --top 5 --json
    python3 tools/pocket/host_session_audit.py --archive-older-than 90 --apply \
        --backup /root/backups/dsh-sessions-20261215
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import time
from pathlib import Path

DAY = 86400


def find_sessions(root: Path) -> list[dict]:
    rows: list[dict] = []
    for path in root.rglob('session.v4.jsonl.zstd'):
        try:
            stat = path.stat()
        except OSError:
            continue
        rows.append({
            'session': path.parent.name,
            'workspace': path.parent.parent.name,
            'path': str(path),
            'bytes': stat.st_size,
            'mtime': stat.st_mtime,
        })
    rows.sort(key=lambda r: r['bytes'], reverse=True)
    return rows


def line_count(path: str) -> int | None:
    """解压数行；zstd 不在或文件坏了返回 None。"""
    if not shutil.which('zstd'):
        return None
    try:
        proc = subprocess.run(['zstd', '-dc', path], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              timeout=30, check=False)
        if proc.returncode != 0:
            return None
        return proc.stdout.count(b'\n')
    except (OSError, subprocess.TimeoutExpired):
        return None


def summary(root: Path, top: int = 10, count_lines: int = 3, now: float | None = None) -> dict:
    now = time.time() if now is None else now
    rows = find_sessions(root)
    total = sum(r['bytes'] for r in rows)
    buckets = {'<7d': 0, '7-30d': 0, '30-90d': 0, '>90d': 0}
    for row in rows:
        age = (now - row['mtime']) / DAY
        key = '<7d' if age < 7 else '7-30d' if age < 30 else '30-90d' if age < 90 else '>90d'
        buckets[key] += 1
    top_rows = rows[:top]
    for row in top_rows[:max(0, count_lines)]:
        row['events'] = line_count(row['path'])
    return {
        'root': str(root),
        'sessions': len(rows),
        'compressedMB': round(total / 1024 / 1024, 1),
        'ageBuckets': buckets,
        'top': top_rows,
    }


def archive_old(root: Path, days: int, backup: Path, apply: bool, now: float | None = None) -> list[dict]:
    """把创建/最后修改早于 days 的会话目录移到 backup；返回移动清单（dry-run 也列出）。"""
    now = time.time() if now is None else now
    cutoff = now - days * DAY
    moved: list[dict] = []
    for row in find_sessions(root):
        if row['mtime'] >= cutoff:
            continue
        session_dir = Path(row['path']).parent
        target_root = backup / row['workspace'] / session_dir.name
        moved.append({'session': row['session'], 'workspace': row['workspace'], 'to': str(target_root),
                      'bytes': row['bytes']})
        if apply:
            target_root.parent.mkdir(parents=True, exist_ok=True)
            if target_root.exists():
                continue
            shutil.move(str(session_dir), str(target_root))
    return moved


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument('--root', default=os.path.expanduser('~/.dsh/sessions'))
    parser.add_argument('--top', type=int, default=10)
    parser.add_argument('--json', action='store_true')
    parser.add_argument('--archive-older-than', type=int, default=0, metavar='DAYS')
    parser.add_argument('--apply', action='store_true', help='真正移动；不带时只打印计划')
    parser.add_argument('--backup', default='')
    args = parser.parse_args()
    root = Path(args.root)
    if not root.is_dir():
        print(f'没有会话目录: {root}')
        return 1
    data = summary(root, top=args.top)
    if args.archive_older_than:
        if not args.backup:
            parser.error('--archive-older-than 需要 --backup 目录')
        plan = archive_old(root, args.archive_older_than, Path(args.backup), apply=args.apply)
        data['archivePlan'] = plan
        data['archived'] = args.apply
    if args.json:
        print(json.dumps(data, ensure_ascii=False, indent=2))
    else:
        print(f"会话 {data['sessions']} 个，压缩后 {data['compressedMB']} MB；"
              f"年龄 {data['ageBuckets']}")
        for row in data['top']:
            events = f" · {row['events']} 事件" if row.get('events') is not None else ''
            print(f"  {row['bytes']/1024/1024:6.2f} MB  {row['workspace']}/{row['session']}{events}")
        if 'archivePlan' in data:
            verb = '已移动' if args.apply else '计划移动（dry-run）'
            print(f'{verb} {len(data["archivePlan"])} 个超过 {args.archive_older_than} 天的会话:')
            for row in data['archivePlan'][:20]:
                print(f"  {row['workspace']}/{row['session']} → {row['to']}")
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
