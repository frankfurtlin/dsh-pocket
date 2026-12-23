#!/usr/bin/env python3
"""每天 08:15 / 18:15 的每日简报：从最近 24 小时批次里挑最重要的 8 条，写 summary.json。

App 后台大约每 30 分钟拉 digest.json 时顺带看 summary.json：id 变了且用户在
消息页还没看到这版时才弹一条「每日简报」，其余新内容只进消息页、不打扰。
cron 在 08:15 / 18:15 调用；同一时段重复运行会覆盖成同一份。
"""
from __future__ import annotations

import json
import os
import re
import sys
from datetime import datetime, timedelta, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import digest  # noqa: E402

TZ = timezone(timedelta(hours=8))
SUMMARY_HOURS = (8, 18)
SUMMARY_ITEMS = 8
WINDOW_HOURS = 24
TIER_ORDER = {'P0': 0, 'P1': 1, 'P2': 2, 'P3': 3}


def _recent_batch_files(root: str, now_dt: datetime) -> list[str]:
    cutoff = now_dt - timedelta(hours=WINDOW_HOURS)
    out: list[str] = []
    for path in digest.glob.glob(os.path.join(root, '*.json')):
        name = os.path.basename(path)
        if name in ('index.json', 'summary.json'):
            continue
        try:
            stamp = datetime.strptime(name[:-5], '%Y%m%d-%H%M').replace(tzinfo=TZ)
        except ValueError:
            continue
        if stamp >= cutoff:
            out.append(path)
    return sorted(out)


def _source_at(path: str, payload: dict) -> str:
    """The batch timestamp an item came from; matches `/timeline`'s feedAt.

    Raw batch items do not carry `feedAt` (the timeline server stamps them with
    the batch time). The brief is read straight from `summary.json`, so fill the
    same field while merging; a missing feedAt also stops the App from telling
    whether a P0 is newer than the brief.
    """
    generated = payload.get('generatedAt')
    if isinstance(generated, str) and generated:
        return generated
    name = os.path.basename(path)
    if name != 'digest.json' and name.endswith('.json'):
        try:
            stamp = datetime.strptime(name[:-5], '%Y%m%d-%H%M').replace(tzinfo=TZ)
        except ValueError:
            return ''
        return stamp.isoformat()
    return ''


def collect(now_dt: datetime) -> list[dict]:
    secret = digest._secret_dir()
    root = digest.history_dir()
    pool: dict[str, dict] = {}
    digest_path = os.path.join(digest.PUBLISH_ROOT, secret, 'digest.json')
    for path in _recent_batch_files(root, now_dt) + [digest_path]:
        try:
            with open(path, encoding='utf-8') as handle:
                payload = json.load(handle)
        except (OSError, json.JSONDecodeError):
            continue
        if not isinstance(payload, dict):
            continue
        source_at = _source_at(path, payload)
        for item in payload.get('items') or []:
            if isinstance(item, dict) and item.get('id'):
                copy = dict(item)
                if not copy.get('feedAt') and source_at:
                    copy['feedAt'] = source_at
                pool[str(copy['id'])] = copy
    items = list(pool.values())
    digest.assign_tiers(items)
    items.sort(key=lambda it: (TIER_ORDER.get(it.get('tier'), 9), -float(it.get('rank') or 0),
                               -float(it.get('score') or 0)))
    out = []
    for item in items[:SUMMARY_ITEMS]:
        out.append({
            'id': item.get('id'),
            'title': item.get('title') or '',
            'url': item.get('url') or '',
            'source': item.get('source') or '',
            'tier': item.get('tier') or 'P2',
            'summary': item.get('summary') or '',
            'why': item.get('why') or [],
            'publishedAt': item.get('publishedAt') or '',
            'feedAt': item.get('feedAt') or '',
            'tags': item.get('tags') or [],
            'rank': item.get('rank') or 0,
            'score': item.get('score') or 0,
            # 消息页的简报直接读 summary.json，点开仍要进完整阅读器：
            # 这几项跟着条目一起复制，否则服务器上的 AI 摘要/延伸阅读点不到。
            'aiSummary': item.get('aiSummary'),
            'aiDetail': item.get('aiDetail'),
            'related': item.get('related') or [],
        })
    return out


def build(now_dt: datetime) -> dict:
    slot = '08' if now_dt.hour < 12 else '18'
    return {
        'schema': 1,
        'id': f"{now_dt:%Y%m%d}-{slot}",
        'at': now_dt.isoformat(),
        'items': collect(now_dt),
    }


def main() -> int:
    now_dt = digest.now()
    if now_dt.hour not in SUMMARY_HOURS and '--force' not in sys.argv:
        print(f'[skip] {now_dt:%H:%M} 不是摘要时段', file=sys.stderr)
        return 0
    payload = build(now_dt)
    if not payload['items']:
        print('[skip] 最近 24 小时没有可摘要的条目', file=sys.stderr)
        return 0
    secret = digest._secret_dir()
    target = os.path.join(digest.PUBLISH_ROOT, secret, 'summary.json')
    digest._write_atomic(target, payload)
    p0 = sum(1 for it in payload['items'] if it['tier'] == 'P0')
    p1 = sum(1 for it in payload['items'] if it['tier'] == 'P1')
    print(f"[summary] {payload['id']} → {target}（{len(payload['items'])} 条，P0 {p0} / P1 {p1}）")
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
