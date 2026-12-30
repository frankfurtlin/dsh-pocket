#!/usr/bin/env python3
"""GitHub Trending / Product Hunt 权重与「热榜不落一条」的回归测试。

    python3 tools/pocket/tests/test_digest_trending.py
"""

from __future__ import annotations

import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
DIGEST = os.path.join(os.path.dirname(HERE), 'digest.py')
spec = importlib.util.spec_from_file_location('pocket_digest_trending', DIGEST)
digest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(digest)

CFG = digest.load_config()
AT = '2026-12-27T10:00:00+08:00'


def gh(i: int, title: str | None = None, *, summary: str = 'Open source agent toolkit') -> dict:
    title = title or f'owner/repo-{i}'
    return {
        'id': f'gh-trending:{title}',
        'title': title,
        'summary': summary,
        'source': 'GitHub Trending',
        'url': f'https://github.com/{title}',
        'publishedAt': AT,
        'tags': ['开源与工具'],
        'score': 10 - i,
        'rank': 0.8 - i * 0.01,
    }


def news(i: int, *, source: str = 'AI HOT') -> dict:
    return {
        'id': f'news-{i}',
        'title': f'News item {i}',
        'summary': 'A different news item.',
        'source': source,
        'url': f'https://example.com/{i}',
        'publishedAt': AT,
        'tags': ['AI 工程'],
        'score': 20 - i,
        'rank': 0.9 - i * 0.01,
    }


class TrendingConfigTest(unittest.TestCase):
    def test_github_and_producthunt_have_raised_source_weights(self) -> None:
        self.assertEqual(digest.source_weight('GitHub Trending', CFG), 1.6)
        self.assertEqual(digest.source_weight('Product Hunt', CFG), 1.4)
        self.assertGreater(digest.source_weight('GitHub Trending', CFG),
                           digest.source_weight('OpenAI News', CFG))
        self.assertGreater(digest.source_weight('Product Hunt', CFG),
                           digest.source_weight('Hacker News', CFG))

    def test_github_trending_is_always_included(self) -> None:
        self.assertIn('GitHub Trending', digest.quotas(CFG)['always_include'])
        self.assertIn('GitHub Trending', digest.quotas({})['always_include'])
        self.assertEqual(digest.always_include_sources(CFG), {'GitHub Trending', '中国高层会议'})
        self.assertEqual(digest.always_include_sources({}), {'GitHub Trending', '中国高层会议'})

    def test_disabling_github_also_removes_it_from_always_include(self) -> None:
        out = digest.apply_source_overrides(digest.load_config(), {'disabled': ['GitHub Trending']})
        self.assertNotIn('GitHub Trending', digest.quotas(out)['always_include'])
        # 没显式写 always_include 的配置也要用默认值过滤，别留下已关闭的源。
        bare = digest.load_config()
        bare['quotas'].pop('always_include', None)
        out = digest.apply_source_overrides(bare, {'disabled': ['GitHub Trending']})
        self.assertNotIn('GitHub Trending', digest.always_include_sources(out))


class TrendingDedupTest(unittest.TestCase):
    def test_github_items_with_the_same_simhash_are_never_merged(self) -> None:
        # 「x/agent-kit」与「y/agent-kit」的实词相同，simhash 完全一致；热榜必须两条都在。
        a, b = gh(0, 'x/agent-kit'), gh(1, 'y/agent-kit')
        self.assertEqual(digest.item_simhash(a), digest.item_simhash(b))
        kept, groups = digest.dedup_titles([a, b], CFG)
        self.assertEqual([it['id'] for it in kept], [a['id'], b['id']])
        self.assertEqual(groups, [])

    def test_mixed_language_simhash_keeps_distinct_english_parts(self) -> None:
        # 此前 `（今日 +N stars）` 带中文就只取中文 2-gram，整页热榜撞成同一个 hash。
        a = {'title': 'alpha/one', 'summary': 'English radar description（今日 +10 stars）'}
        b = {'title': 'beta/two', 'summary': 'Game art toolkit（今日 +20 stars）'}
        self.assertNotEqual(digest.item_simhash(a), digest.item_simhash(b))
        self.assertLess(digest.simhash_similarity(digest.item_simhash(a), digest.item_simhash(b)),
                        digest.SIMHASH_THRESHOLD)

    def test_cross_batch_simhash_does_not_drop_github_items(self) -> None:
        item = gh(0)
        state = {'hash': [{'h': digest.item_simhash(item), 't': AT, 'id': 'some-other-push'}]}
        kept, hits = digest.cross_batch_hashes([item], state, CFG)
        self.assertEqual([it['id'] for it in kept], [item['id']])
        self.assertEqual(hits, [])

    def test_negative_score_does_not_drop_github_items(self) -> None:
        item = gh(0)
        item['score'] = 0
        other = news(0)
        other['score'] = 0
        kept, dropped = digest.drop_irrelevant([item, other], CFG)
        self.assertEqual([it['id'] for it in kept], [item['id']])
        self.assertEqual([it['id'] for it in dropped], [other['id']])


class TrendSelectionTest(unittest.TestCase):
    def test_all_fresh_github_items_survive_quota_and_state(self) -> None:
        items = [gh(i) for i in range(5)]
        state = {'gh-trending:owner/repo-0': AT}
        picked = digest.pick_fresh(items, state, CFG)
        ids = [it['id'] for it in picked]
        for it in items[1:]:
            self.assertIn(it['id'], ids)
        self.assertNotIn(items[0]['id'], ids, '15 天内推过的同一项目不能再推')

    def test_merge_pending_keeps_every_github_item_beyond_max_items(self) -> None:
        pending = [gh(0, 'old/a'), news(100)]
        fresh = [gh(1, 'new/b'), gh(2, 'new/c'), news(101), news(102)]
        merged = digest.merge_pending(pending, fresh, 1, digest.quotas(CFG)['always_include'])
        ids = [it['id'] for it in merged]
        self.assertIn(pending[0]['id'], ids)
        self.assertIn(fresh[0]['id'], ids)
        self.assertIn(fresh[1]['id'], ids)
        self.assertEqual(sum(1 for it in merged if it['source'] != 'GitHub Trending'), 1)

    def test_github_items_are_always_p1_and_do_not_take_the_two_normal_p1_slots(self) -> None:
        trending = [gh(i) for i in range(4)]
        ordinary = [news(i) for i in range(4)]
        for i, item in enumerate(trending):
            item['rank'] = 0.99 - i * 0.01
            item['score'] = 30 - i
        items = trending + ordinary
        digest.assign_tiers(items, CFG)
        self.assertEqual([it['tier'] for it in trending], ['P1'] * 4)
        self.assertEqual([it['id'] for it in items if it['tier'] == 'P0'],
                         [ordinary[0]['id']])
        self.assertEqual([it['id'] for it in ordinary if it['tier'] == 'P1'],
                         [ordinary[1]['id'], ordinary[2]['id']])


if __name__ == '__main__':
    unittest.main()
