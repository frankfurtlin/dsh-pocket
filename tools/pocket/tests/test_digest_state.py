#!/usr/bin/env python3
"""`digest.py` 跨批次去重状态的回归测试（标准库 unittest，不需要网络）。

    python3 tools/pocket/tests/test_digest_state.py
"""

from __future__ import annotations

import importlib.util
import json
import os
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
DIGEST = os.path.join(os.path.dirname(HERE), 'digest.py')

spec = importlib.util.spec_from_file_location('pocket_digest', DIGEST)
digest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(digest)

TZ = timezone(timedelta(hours=8))
CFG = {'max_items': 6}

RANK_CFG = {
    'topics': [{'label': 'T', 'weight': 2,
                'keywords': ['alpha', 'beta', 'gamma', 'delta']}],
    'source_weights': {'default': 1.0, 'official': 1.4, 'paper': 1.2,
                       'media': 1.0, 'social': 0.8},
    'source_kinds': {'官方源': 'official', 'arXiv': 'paper'},
    'source_kind_prefixes': {'X：': 'social'},
}


def iso(days_ago: float) -> str:
    return (datetime.now(TZ) - timedelta(days=days_ago)).isoformat()


def item(item_id: str, source: str = 'AI HOT', published: str = '') -> dict:
    return {'id': item_id, 'title': item_id, 'source': source, 'publishedAt': published}


class StateTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self._old = digest.STATE_DIR, digest.STATE_FILE
        digest.STATE_DIR = self._tmp.name
        digest.STATE_FILE = os.path.join(self._tmp.name, 'state.json')

    def tearDown(self) -> None:
        digest.STATE_DIR, digest.STATE_FILE = self._old
        self._tmp.cleanup()

    # ── 读写容错 ──────────────────────────────────────────────────────────
    def test_missing_state_reads_as_empty(self) -> None:
        self.assertEqual(digest.load_state(), {})

    def test_corrupt_state_reads_as_empty_instead_of_crashing(self) -> None:
        with open(digest.STATE_FILE, 'w', encoding='utf-8') as handle:
            handle.write('{not json')
        self.assertEqual(digest.load_state(), {})

    def test_state_that_is_not_an_object_reads_as_empty(self) -> None:
        with open(digest.STATE_FILE, 'w', encoding='utf-8') as handle:
            json.dump(['nope'], handle)
        self.assertEqual(digest.load_state(), {})

    def test_save_then_load_round_trips(self) -> None:
        digest.save_state({'a': iso(0), 'b': iso(6)})
        self.assertEqual(sorted(digest.load_state()), ['a', 'b'])
        self.assertEqual(os.stat(digest.STATE_FILE).st_mode & 0o777, 0o600)

    # ── 过期清理 ──────────────────────────────────────────────────────────
    def test_entries_older_than_the_window_are_dropped(self) -> None:
        state = {'old': iso(digest.STATE_KEEP_DAYS + 1), 'new': iso(0)}
        self.assertEqual(list(digest.prune_state(state)), ['new'])

    def test_an_unparsable_stamp_is_kept_rather_than_re_pushing(self) -> None:
        self.assertEqual(list(digest.prune_state({'bad': 'yesterday'})), ['bad'])

    # ── 选条 ──────────────────────────────────────────────────────────────
    def test_items_pushed_within_the_window_are_not_selected_again(self) -> None:
        items = [item('a'), item('b')]
        self.assertEqual(digest.pick_fresh(items, {'a': iso(1), 'b': iso(2)}, CFG), [])
        self.assertEqual([i['id'] for i in digest.pick_fresh(items, {'a': iso(1)}, CFG)], ['b'])

    def test_old_items_do_not_crowd_out_new_ones(self) -> None:
        # 打分靠前的老条目已经推过，名额要让给后面的新条目，而不是整轮空转。
        ranked = [item(f'old{i}') for i in range(4)] + [item(f'new{i}') for i in range(4)]
        state = {f'old{i}': iso(1) for i in range(4)}
        self.assertEqual([i['id'] for i in digest.pick_fresh(ranked, state, CFG)],
                         ['new0', 'new1', 'new2', 'new3'])

    def test_total_is_still_capped_by_max_items(self) -> None:
        ranked = [item(f'n{i}') for i in range(6)] + [item(f'a{i}', source='arXiv') for i in range(3)]
        self.assertEqual(len(digest.pick_fresh(ranked, {}, {'max_items': 3})), 3)

    def test_per_source_caps_still_apply(self) -> None:
        # R4：配额改成 quotas（缺省 arXiv 4 / 新闻 8），而且分两轮——第一轮严格，
        # 条数不够 12 的第二轮放开单源/单主题补位（论文配额不放）。
        # 这里池子里只有 14 条、max_items 又给到 20：第一轮 4 篇论文 + 2 条新闻，
        # 第二轮只补新闻、不放论文配额，最终 4 论文 + 9 新闻（论文配额是硬上限）。
        ranked = [item(f'p{i}', source='arXiv') for i in range(5)]
        ranked += [item(f'n{i}', source='AI HOT') for i in range(9)]
        picked = digest.pick_fresh(ranked, {}, {'max_items': 20})
        self.assertEqual(sum(1 for i in picked if i['source'] == 'arXiv'), 4)
        self.assertEqual(sum(1 for i in picked if i['source'] != 'arXiv'), 9)

    def test_first_round_caps_hold_when_the_pool_is_big_enough(self) -> None:
        # 池子够大时第一轮就选满 max_items，单源上限生效（AI HOT 只能进 2 条）。
        ranked = [item(f'n{i}', source='AI HOT') for i in range(6)]
        ranked += [item(f'm{i}', source=f'媒体{i}') for i in range(6)]
        picked = digest.pick_fresh(ranked, {}, {'max_items': 6, 'quotas': {'per_topic_max': 100}})
        self.assertEqual(len(picked), 6)
        self.assertEqual(sum(1 for i in picked if i['source'] == 'AI HOT'), 2)

    # ── 空批次 ────────────────────────────────────────────────────────────
    def test_empty_payload_writes_no_history_batch(self) -> None:
        digest.write_history(self._tmp.name, {'schema': 1, 'generatedAt': iso(0), 'items': []})
        self.assertEqual(os.listdir(os.path.join(self._tmp.name, 'history'))
                         if os.path.isdir(os.path.join(self._tmp.name, 'history')) else [], [])


class ScoringTest(unittest.TestCase):
    """相关性密度 / 源权重 / 新鲜度 / rank 的回归测试。"""

    # ── 相关性 ────────────────────────────────────────────────────────────
    def test_relevance_grows_with_hits_but_caps_at_three(self) -> None:
        one, _ = digest.score('alpha', RANK_CFG)
        three, _ = digest.score('alpha beta gamma', RANK_CFG)
        four, _ = digest.score('alpha beta gamma delta', RANK_CFG)
        self.assertEqual((one, three, four), (2, 6, 6))

    def test_a_keyword_in_the_title_counts_double(self) -> None:
        body, _ = digest.score('alpha', RANK_CFG)
        title, _ = digest.score('alpha', RANK_CFG, title='alpha')
        self.assertEqual((body, title), (2, 4))

    def test_a_title_hit_is_not_counted_twice_when_the_word_also_appears_in_the_text(self) -> None:
        relevance, _ = digest.score('alpha alpha', RANK_CFG, title='alpha')
        self.assertEqual(relevance, 4)

    def test_tags_still_name_the_matched_topics(self) -> None:
        _, tags = digest.score('alpha', RANK_CFG)
        self.assertEqual(tags, ['T'])

    # ── 源权重 ────────────────────────────────────────────────────────────
    def test_source_weight_prefers_exact_then_prefix_then_default(self) -> None:
        self.assertEqual(digest.source_weight('官方源', RANK_CFG), 1.4)
        self.assertEqual(digest.source_weight('X：某人', RANK_CFG), 0.8)
        self.assertEqual(digest.source_weight('没列过的源', RANK_CFG), 1.0)

    def test_unknown_kind_falls_back_to_default_instead_of_crashing(self) -> None:
        cfg = {'source_weights': {'default': 1.0}, 'source_kinds': {'源': 'nope'}}
        self.assertEqual(digest.source_weight('源', cfg), 1.0)

    # ── 新鲜度与 rank ─────────────────────────────────────────────────────
    def test_freshness_curve_is_three_to_zero_over_thirty_six_hours(self) -> None:
        at = datetime(2026, 11, 30, 12, 0, tzinfo=TZ)

        def fresh(hours: float) -> float:
            published = (at - timedelta(hours=hours)).isoformat()
            return digest.freshness({'publishedAt': published, 'source': '媒体'}, at)

        self.assertAlmostEqual(fresh(0), 3.0)
        self.assertAlmostEqual(fresh(12), 2.0)
        self.assertAlmostEqual(fresh(24), 1.0)
        self.assertAlmostEqual(fresh(36), 0.0)
        self.assertAlmostEqual(fresh(48), 0.0)

    def test_arxiv_freshness_counts_days(self) -> None:
        at = datetime(2026, 11, 30, 12, 0, tzinfo=TZ)
        published = (at - timedelta(days=1)).isoformat()
        self.assertAlmostEqual(
            digest.freshness({'publishedAt': published, 'source': 'arXiv'}, at), 2.0)

    def test_missing_or_bad_published_at_gets_no_freshness_bonus(self) -> None:
        self.assertEqual(digest.freshness({'publishedAt': ''}, None), 0.0)
        self.assertEqual(digest.freshness({'publishedAt': 'yesterday'}, None), 0.0)

    def test_rank_is_the_weighted_sum_of_normalized_parts(self) -> None:
        at = datetime(2026, 11, 30, 12, 0, tzinfo=TZ)
        items = [{'score': 3, 'source': '官方源', 'publishedAt': at.isoformat()}]
        digest.rank_items(items, RANK_CFG, at)
        self.assertEqual(items[0]['sourceWeight'], 1.4)
        # 单条批次：三项各自就是本批最大值 → 归一后全是 1，rank = 0.55+0.20+0.25。
        self.assertEqual(items[0]['rankParts'],
                         {'relevance': 1.0, 'source': 1.0, 'freshness': 1.0})
        self.assertAlmostEqual(items[0]['rank'], 1.0)


if __name__ == '__main__':
    sys.exit(unittest.main(verbosity=2))
