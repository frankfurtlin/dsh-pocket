#!/usr/bin/env python3
"""每日摘要：最近 24h 批次 + 当前 digest 合并，按 tier 排序取 8 条。"""
import importlib.util
import json
import os
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import digest  # noqa: E402
import daily_summary  # noqa: E402

TZ = timezone(timedelta(hours=8))


def write_json(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', encoding='utf-8') as f:
        json.dump(obj, f, ensure_ascii=False)


class SummaryTest(unittest.TestCase):
    def test_merges_recent_batches_and_sorts_by_tier(self):
        with tempfile.TemporaryDirectory() as tmp:
            hist = os.path.join(tmp, 'history')
            pub = os.path.join(tmp, 'publish')
            now = datetime(2026, 12, 15, 18, 20, tzinfo=TZ)
            write_json(os.path.join(hist, '20261215-1700.json'), {
                'items': [{'id': 'old', 'title': 'old', 'source': 'S', 'score': 10, 'rank': 0.9,
                           'alsoIn': ['x'], 'feedAt': '2026-12-15T17:00:00+08:00',
                           'tags': ['AI'], 'summary': '原文', 'why': ['为什么'],
                           'aiSummary': {'tldr': '一句话'}, 'aiDetail': {'sections': []},
                           'related': [{'title': '别处', 'url': 'https://example.com/rel'}]}],
            })
            # 超过 24 小时的批次不应该进摘要
            write_json(os.path.join(hist, '20261213-1700.json'), {
                'items': [{'id': 'ancient', 'title': 'ancient', 'score': 10, 'rank': 0.99}],
            })
            write_json(os.path.join(pub, 'secret', 'digest.json'), {
                'generatedAt': '2026-12-15T18:10:00+08:00',
                'items': [{'id': 'new', 'title': 'new', 'source': 'S', 'score': 2, 'rank': 0.2}],
            })
            with mock.patch.object(digest, 'history_dir', return_value=hist), \
                    mock.patch.object(digest, '_secret_dir', return_value='secret'), \
                    mock.patch.object(digest, 'PUBLISH_ROOT', pub):
                payload = daily_summary.build(now)
            ids = [it['id'] for it in payload['items']]
            self.assertEqual(payload['id'], '20261215-18')
            self.assertEqual(ids, ['old', 'new'])
            self.assertEqual(payload['items'][0]['tier'], 'P0')
            # 简报条目必须带上阅读器和列表列需要的字段；不是只有标题/摘要。
            first = payload['items'][0]
            self.assertEqual(first['feedAt'], '2026-12-15T17:00:00+08:00')
            self.assertEqual(first['tags'], ['AI'])
            self.assertEqual(first['rank'], 0.9)
            self.assertEqual(first['aiSummary'], {'tldr': '一句话'})
            self.assertEqual(first['aiDetail'], {'sections': []})
            self.assertEqual(first['related'][0]['title'], '别处')
            self.assertNotIn('alsoIn', first)


if __name__ == '__main__':
    unittest.main()
