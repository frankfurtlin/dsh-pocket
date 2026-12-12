#!/usr/bin/env python3
"""P1（2026-12-12）的回归测试：阅读回执 → 来源/方向点击率乘数。

    python3 tools/pocket/tests/test_digest_engagement.py
"""

from __future__ import annotations

import importlib.util
import json
import os
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
DIGEST = os.path.join(os.path.dirname(HERE), 'digest.py')
spec = importlib.util.spec_from_file_location('pocket_digest_engagement', DIGEST)
digest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(digest)

CFG = digest.load_config()
TZ = timezone(timedelta(hours=8))


def batch_file(root: str, batch_id: str, items: list[dict]) -> None:
    path = os.path.join(root, f'{batch_id}.json')
    with open(path, 'w', encoding='utf-8') as handle:
        json.dump({'schema': 1, 'items': items}, handle)


def feedback_file(root: str, rows: list[dict]) -> None:
    with open(os.path.join(root, 'device-20261212.jsonl'), 'w', encoding='utf-8') as handle:
        for row in rows:
            handle.write(json.dumps(row, ensure_ascii=False) + '\n')


def item(item_id: str, source: str, tags: list[str]) -> dict:
    return {'id': item_id, 'title': item_id, 'source': source, 'tags': tags,
            'url': f'https://example.com/{item_id}', 'rank': 1.0, 'score': 1.0}


class EngagementTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.hist = os.path.join(self.tmp.name, 'history')
        self.feedback = os.path.join(self.tmp.name, 'feedback')
        os.makedirs(self.hist)
        os.makedirs(self.feedback)
        batch_file(self.hist, '20261212-1200', [
            item('a1', 'SourceA', ['AI 工程']), item('a2', 'SourceA', ['AI 工程']),
            item('b1', 'SourceB', ['开源与工具']), item('b2', 'SourceB', ['开源与工具']),
        ])

    def tearDown(self):
        self.tmp.cleanup()

    def factors(self):
        with mock.patch.object(digest, 'history_dir', return_value=self.hist), \
                mock.patch.dict(os.environ, {'POCKET_FEEDBACK_DIR': self.feedback}), \
                mock.patch.multiple(digest, ENGAGEMENT_MIN_READS=1,
                                    ENGAGEMENT_MIN_IMPRESSIONS=1):
            return digest.engagement_factors(CFG)

    def test_read_source_gets_a_bigger_factor(self):
        feedback_file(self.feedback, [
            {'event': 'read', 'id': 'a1'}, {'event': 'read', 'id': 'a2'},
        ])
        factors = self.factors()
        self.assertEqual(factors['reads'], 2)
        self.assertGreater(factors['source']['SourceA'], factors['source']['SourceB'])
        self.assertGreater(factors['topic']['AI 工程'], factors['topic']['开源与工具'])

    def test_no_receipts_means_no_adjustment(self):
        factors = self.factors()
        self.assertEqual(factors['source'], {})
        self.assertEqual(factors['topic'], {})

    def test_unknown_ids_are_ignored(self):
        feedback_file(self.feedback, [{'event': 'read', 'id': 'nope'}])
        factors = self.factors()
        self.assertEqual(factors['reads'], 0)
        self.assertEqual(factors['source'], {})

    def test_apply_engagement_moves_read_source_up(self):
        feedback_file(self.feedback, [{'event': 'read', 'id': 'a1'}])
        items = [item('a1', 'SourceA', ['AI 工程']), item('b1', 'SourceB', ['开源与工具'])]
        items[0]['rank'] = 0.5
        items[1]['rank'] = 0.6
        with mock.patch.object(digest, 'history_dir', return_value=self.hist), \
                mock.patch.dict(os.environ, {'POCKET_FEEDBACK_DIR': self.feedback}), \
                mock.patch.multiple(digest, ENGAGEMENT_MIN_READS=1,
                                    ENGAGEMENT_MIN_IMPRESSIONS=1):
            digest.apply_engagement(items, CFG)
        self.assertEqual(items[0]['id'], 'a1')
        self.assertIn('engagementFactor', items[0])


if __name__ == '__main__':
    unittest.main()
