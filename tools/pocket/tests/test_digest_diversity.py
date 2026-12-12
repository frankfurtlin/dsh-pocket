#!/usr/bin/env python3
"""P0（2026-12-12）的回归测试：MMR 多样性排序 + 一批内容的指标。

    python3 tools/pocket/tests/test_digest_diversity.py
"""

from __future__ import annotations

import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
DIGEST = os.path.join(os.path.dirname(HERE), 'digest.py')
spec = importlib.util.spec_from_file_location('pocket_digest_diversity', DIGEST)
digest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(digest)

CFG = digest.load_config()


def item(item_id: str, title: str, rank: float, source: str = '媒体', summary: str = '') -> dict:
    return {'id': item_id, 'title': title, 'summary': summary, 'source': source,
            'url': f'https://example.com/{item_id}', 'rank': rank, 'score': rank * 10,
            'tags': ['AI 工程']}


class MmrTest(unittest.TestCase):
    def test_mmr_prefers_a_different_topic_after_the_top_item(self):
        same_a = item('a', 'OpenAI 发布 GPT-6.3，推理能力提升', 10.0, summary='OpenAI GPT-6.3 发布')
        same_b = item('b', 'OpenAI 发布 GPT-6.3，推理能力提升', 9.0, summary='OpenAI GPT-6.3 发布')
        other = item('c', 'Flutter 新渲染引擎的设计取舍', 8.0)
        ordered = digest.mmr_order([same_a, same_b, other], lam=0.6)
        self.assertEqual([it['id'] for it in ordered], ['a', 'c', 'b'])

    def test_mmr_lambda_one_keeps_rank_order(self):
        items = [item('a', 'one', 10.0), item('b', 'two', 9.0), item('c', 'three', 8.0)]
        ordered = digest.mmr_order(items, lam=1.0)
        self.assertEqual([it['id'] for it in ordered], ['a', 'b', 'c'])


class DiversifyTest(unittest.TestCase):
    def test_near_duplicate_is_replaced_by_a_dissimilar_candidate(self):
        a = item('a', 'OpenAI 发布 GPT-6.3，推理能力提升', 10.0, summary='OpenAI GPT-6.3 发布')
        b = item('b', 'OpenAI 发布 GPT-6.3，推理能力提升', 9.0, summary='OpenAI GPT-6.3 发布')
        c = item('c', 'Flutter 新渲染引擎的设计取舍', 8.0)
        d = item('d', 'Rust 异步运行时的调度策略', 5.0)
        slate = [a, b, c]
        out = digest.diversify_slate(slate, [a, b, c, d], CFG)
        self.assertIn('d', [it['id'] for it in out])
        self.assertNotIn('b', [it['id'] for it in out])

    def test_reserved_source_is_not_swapped_out(self):
        a = item('gh1', 'agent tool', 10.0, source='GitHub Trending')
        b = item('gh2', 'agent tool', 9.0, source='GitHub Trending')
        c = item('m', 'other', 8.0)
        d = item('x', 'unrelated', 1.0)
        out = digest.diversify_slate([a, b, c], [a, b, c, d], CFG)
        self.assertTrue(any(it['source'] == 'GitHub Trending' for it in out))


class MetricsTest(unittest.TestCase):
    def test_metrics_report_source_and_topic_diversity(self):
        items = [item('a', 'a', 3.0, source='S1'), item('b', 'b', 2.0, source='S1'),
                 item('c', 'c', 1.0, source='S2')]
        m = digest.slate_metrics(items, CFG)
        self.assertEqual(m['n'], 3)
        self.assertEqual(m['sources'], 2)
        self.assertAlmostEqual(m['max_source_share'], 0.67)
        self.assertEqual(m['topics'], 1)

    def test_empty_slate_has_zero_metrics(self):
        m = digest.slate_metrics([], CFG)
        self.assertEqual(m['n'], 0)
        self.assertEqual(m['avg_similarity'], 0.0)


if __name__ == '__main__':
    unittest.main()
