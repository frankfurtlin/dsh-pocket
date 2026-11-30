#!/usr/bin/env python3
"""第一批 R1 + R5 + R2 的回归测试（标准库 unittest，不需要网络）。

    python3 tools/pocket/tests/test_digest_r1r5r2.py

覆盖：
  R1  新鲜度相对化 / age 分布 / arXiv 14 天兜底 / 市场报告目录与 warn
  R5  句末截断 / sources 统计 / why 与 section
  R2  标题去重（英文词集、中文 2-gram、源名减词）/ simhash 阈值边界 /
      alsoIn 与「N 个源都在报」/ state 里的 hash 清理与上限
"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
DIGEST = os.path.join(os.path.dirname(HERE), 'digest.py')

spec = importlib.util.spec_from_file_location('pocket_digest_r1r5r2', DIGEST)
digest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(digest)

TZ = timezone(timedelta(hours=8))
AT = datetime(2026, 11, 30, 12, 0, tzinfo=TZ)

CFG = {
    'topics': [{'label': 'T', 'weight': 2, 'keywords': ['alpha']}],
    'source_weights': {'default': 1.0, 'official': 1.4, 'paper': 1.2,
                       'media': 1.0, 'social': 0.8},
    'source_kinds': {'官方源': 'official', 'arXiv': 'paper', '每日市场报告': 'official'},
    'source_kind_prefixes': {'X：': 'social'},
}


def item(item_id: str, hours_ago: float | None, source: str = '媒体',
         title: str | None = None, score: int = 1) -> dict:
    published = '' if hours_ago is None else (AT - timedelta(hours=hours_ago)).isoformat()
    return {'id': item_id, 'title': title or item_id, 'summary': '', 'source': source,
            'publishedAt': published, 'tags': ['T'], 'score': score}


def capture_stderr(fn, *args, **kwargs):
    buffer = io.StringIO()
    with contextlib.redirect_stderr(buffer):
        result = fn(*args, **kwargs)
    return result, buffer.getvalue()


class R1FreshnessTest(unittest.TestCase):
    def test_newest_candidate_scores_three_and_oldest_zero(self) -> None:
        items = [item('new', 1), item('mid', 10), item('old', 20)]
        scores = digest.relative_freshness(items, AT)
        self.assertEqual(len(scores), 3)
        self.assertAlmostEqual(scores[0], 3.0)
        self.assertAlmostEqual(scores[1], 3.0 * (1 - (10 - 1) / (20 - 1)))
        self.assertAlmostEqual(scores[2], 0.0)

    def test_missing_time_and_single_item_behave(self) -> None:
        self.assertEqual(digest.relative_freshness([item('only', 5)], AT), [3.0])
        self.assertEqual(digest.relative_freshness([item('none', None)], AT), [0.0])

    def test_freshness_is_not_zero_for_a_recent_batch(self) -> None:
        # 回归：旧的绝对曲线 36h 就归零，44 条候选全部 0 分。相对化后最新一条必须是 3。
        items = [item('a', 40), item('b', 60), item('c', 90)]
        self.assertEqual(max(digest.relative_freshness(items, AT)), 3.0)
        self.assertAlmostEqual(min(digest.relative_freshness(items, AT)), 0.0, places=6)

    def test_arxiv_keeps_the_absolute_per_day_curve(self) -> None:
        items = [item('paper', 24, source='arXiv'), item('news-new', 1), item('news-old', 50)]
        scores = digest.relative_freshness(items, AT)
        self.assertAlmostEqual(scores[0], 2.0)          # 1 天 → 2 分，不参与相对化
        self.assertAlmostEqual(scores[1], 3.0)
        self.assertAlmostEqual(scores[2], 0.0)

    def test_age_stats_reports_min_median_max(self) -> None:
        stats = digest.age_stats([item('a', 1), item('b', 2), item('c', 3), item('x', None)], AT)
        self.assertEqual(stats, {'n': 3, 'min': 1.0, 'median': 2.0, 'max': 3.0})

    def test_rank_uses_the_relative_freshness(self) -> None:
        # R3：三项各自归一后按默认 0.55/0.20/0.25 加权；最新一条三项都拿满 = 1.0，
        # 最旧一条新鲜度 0、源权重 1.0/1.4 → 0.55 + 0.20×(1/1.4)。
        items = [item('new', 1, source='官方源', score=3), item('old', 30, source='媒体', score=3)]
        digest.rank_items(items, CFG, AT)
        self.assertEqual(items[0]['sourceWeight'], 1.4)
        self.assertEqual(items[0]['freshness'], 3.0)
        self.assertEqual(items[0]['rankParts'],
                         {'relevance': 1.0, 'source': 1.0, 'freshness': 1.0})
        self.assertAlmostEqual(items[0]['rank'], 1.0)
        self.assertEqual(items[1]['freshness'], 0.0)
        self.assertAlmostEqual(items[1]['rank'], 0.55 + 0.20 * (1 / 1.4), places=4)


class R1ArxivTest(unittest.TestCase):
    def entries(self, hours_ago: list[float]) -> list[dict]:
        return [{'id': f'p{i}', 'title': f'Paper {i}', 'source': 'arXiv', 'score': 1,
                 'publishedAt': (AT - timedelta(hours=h)).isoformat()}
                for i, h in enumerate(hours_ago)]

    def test_no_recent_paper_widens_to_fourteen_days_and_caps_at_two(self) -> None:
        # 7 天内 0 条（周末延迟），8~12 天前有 4 条 → 放宽到 14 天，最多取 2 条。
        entries = self.entries([24 * 8, 24 * 9, 24 * 10, 24 * 12])
        (kept, widened), err = capture_stderr(digest._select_arxiv, entries, 7, AT)
        self.assertTrue(widened)
        self.assertEqual(len(kept), 2)
        self.assertIn('放宽到 14 天', err)
        self.assertEqual([e['id'] for e in kept], ['p0', 'p1'])   # 按发布时间新→旧

    def test_recent_papers_do_not_trigger_the_fallback(self) -> None:
        entries = self.entries([24, 24 * 2, 24 * 9])
        kept, widened = digest._select_arxiv(entries, 7, AT)
        self.assertFalse(widened)
        self.assertEqual([e['id'] for e in kept], ['p0', 'p1'])

    def test_nothing_within_fourteen_days_returns_empty_and_warns(self) -> None:
        (kept, widened), err = capture_stderr(
            digest._select_arxiv, self.entries([24 * 20]), 7, AT)
        self.assertEqual(kept, [])
        self.assertTrue(widened)
        self.assertIn('也是 0 条', err)

    def test_warning_mentions_the_widened_window(self) -> None:
        entries = self.entries([24 * 9, 24 * 10])
        _, err = capture_stderr(digest._select_arxiv, entries, 7, AT)
        self.assertIn('[warn]', err)
        self.assertIn('14', err)


class R1MarketTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = self._tmp.name
        self._old_env = os.environ.get('POCKET_MARKET_REPORTS')

    def tearDown(self) -> None:
        if self._old_env is None:
            os.environ.pop('POCKET_MARKET_REPORTS', None)
        else:
            os.environ['POCKET_MARKET_REPORTS'] = self._old_env
        self._tmp.cleanup()

    def write_report(self, name: str, hours_ago: float = 1) -> str:
        path = os.path.join(self.root, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'w', encoding='utf-8') as handle:
            handle.write('<html></html>')
        stamp = (datetime.now(TZ) - timedelta(hours=hours_ago)).timestamp()
        os.utime(path, (stamp, stamp))
        return path

    def test_env_var_roots_are_used_and_reports_found(self) -> None:
        self.write_report('reports/2026-11-30.html')
        os.environ['POCKET_MARKET_REPORTS'] = self.root
        got = digest.from_market({})
        self.assertEqual(len(got), 1)
        self.assertTrue(got[0]['id'].startswith('market:'))

    def test_missing_roots_warn_instead_of_silently_returning_empty(self) -> None:
        os.environ['POCKET_MARKET_REPORTS'] = os.path.join(self.root, 'nope')
        got, err = capture_stderr(digest.from_market, {})
        self.assertEqual(got, [])
        self.assertIn('[warn] 市场报告目录都不存在', err)
        self.assertIn('0 份', err)

    def test_existing_root_without_html_also_warns(self) -> None:
        os.makedirs(os.path.join(self.root, 'empty'))
        os.environ['POCKET_MARKET_REPORTS'] = os.path.join(self.root, 'empty')
        got, err = capture_stderr(digest.from_market, {})
        self.assertEqual(got, [])
        self.assertIn('[warn] 市场报告 0 份', err)
        self.assertNotIn('目录都不存在', err)

    def test_stale_report_is_skipped_with_a_warning(self) -> None:
        self.write_report('reports/old.html', hours_ago=digest.MARKET_REPORT_MAX_AGE_H + 12)
        os.environ['POCKET_MARKET_REPORTS'] = self.root
        got, err = capture_stderr(digest.from_market, {})
        self.assertEqual(got, [])
        self.assertIn('[warn]', err)
        self.assertIn('本轮不推', err)


class R5SummaryTest(unittest.TestCase):
    def test_truncates_at_the_last_sentence_end_within_the_limit(self) -> None:
        text = '甲' * 150 + '。' + '乙' * 100 + '。' + '丙' * 100 + '。'
        out = digest.clip_summary(text, 280)
        self.assertLessEqual(len(out), 280)
        self.assertTrue(out.endswith('。'))
        self.assertEqual(out, '甲' * 150 + '。' + '乙' * 100 + '。')

    def test_hard_cuts_when_there_is_no_sentence_end(self) -> None:
        text = 'x' * 400
        out = digest.clip_summary(text, 280)
        self.assertEqual(len(out), 280)
        self.assertEqual(out, text[:280])

    def test_short_text_is_returned_unchanged_and_whitespace_collapsed(self) -> None:
        self.assertEqual(digest.clip_summary('  a   b  '), 'a b')
        self.assertEqual(digest.clip_summary('short.'), 'short.')

    def test_english_sentence_ends_also_count(self) -> None:
        text = 'A' * 200 + '. ' + 'B' * 200
        out = digest.clip_summary(text, 280)
        self.assertTrue(out.endswith('.'))
        self.assertEqual(len(out), 201)


class R5SourcesAndWhyTest(unittest.TestCase):
    def test_collect_items_counts_each_source_and_marks_failures(self) -> None:
        def ok(_cfg):
            return [{'id': 'a'}, {'id': 'b'}]

        def empty(_cfg):
            return []

        def boom(_cfg):
            raise RuntimeError('上游 500')

        (items, stats), err = capture_stderr(
            digest.collect_items, {}, ingestors=[('甲', ok), ('乙', empty), ('丙', boom)])
        self.assertEqual([i['id'] for i in items], ['a', 'b'])
        self.assertEqual(stats, [{'name': '甲', 'ok': True, 'count': 2},
                                 {'name': '乙', 'ok': False, 'count': 0},
                                 {'name': '丙', 'ok': False, 'count': 0}])

    def test_a_failing_source_prints_warn_and_still_counts_the_rest(self) -> None:
        def ok(_cfg):
            return [{'id': 'a'}]

        def boom(_cfg):
            raise RuntimeError('boom')

        (_, stats), err = capture_stderr(
            digest.collect_items, {}, ingestors=[('丙', boom), ('甲', ok)])
        self.assertIn('抓取失败', err)
        self.assertEqual([s['name'] for s in stats], ['丙', '甲'])

    def test_warn_is_written_for_a_failing_source(self) -> None:
        def boom(_cfg):
            raise RuntimeError('boom')

        (_, _), err = capture_stderr(digest.collect_items, {}, ingestors=[('丙', boom)])
        self.assertIn('[warn] 丙 抓取失败', err)

    def test_section_is_derived_from_source_kinds(self) -> None:
        self.assertEqual(digest.section_for({'id': 'a', 'source': '官方源'}, CFG), '官方')
        self.assertEqual(digest.section_for({'id': 'a', 'source': 'arXiv'}, CFG), '论文')
        self.assertEqual(digest.section_for({'id': 'a', 'source': 'X：某人'}, CFG), '社交')
        self.assertEqual(digest.section_for({'id': 'a', 'source': '没列过的媒体'}, CFG), '媒体')
        self.assertEqual(digest.section_for({'id': 'market:x.html', 'source': '每日市场报告'}, CFG), '市场')

    def test_why_records_only_true_reasons(self) -> None:
        fresh_official = {'id': 'a', 'source': '官方源', 'publishedAt': AT.isoformat(),
                          'tags': ['T1', 'T2']}
        self.assertEqual(digest.build_why(fresh_official, CFG, AT),
                         ['一手官方', '2 个方向命中', '6 小时内'])
        quiet_media = {'id': 'b', 'source': '没列过的媒体', 'publishedAt': '',
                       'tags': ['T1']}
        self.assertEqual(digest.build_why(quiet_media, CFG, AT), ['媒体报道'])


class R2TitleDedupTest(unittest.TestCase):
    def make(self, item_id: str, title: str, source: str, rank: float) -> dict:
        return {'id': item_id, 'title': title, 'summary': '', 'source': source,
                'publishedAt': AT.isoformat(), 'tags': ['T'], 'score': 1,
                'rank': rank, 'why': ['媒体报道'], 'section': '媒体', 'sourceWeight': 1.0}

    def test_english_same_event_merges_and_keeps_the_highest_rank(self) -> None:
        items = [
            self.make('low', 'Claude Skills over MCP public beta launched by Anthropic', 'Source B', 2.0),
            self.make('high', 'Anthropic launches Claude Skills over MCP in public beta', 'Source A', 5.0),
        ]
        kept, groups = digest.dedup_titles(items)
        self.assertEqual([i['id'] for i in kept], ['high'])
        self.assertEqual(kept[0]['alsoIn'], ['low'])
        self.assertIn('2 个源都在报', kept[0]['why'])
        self.assertEqual(groups[0]['n'], 2)
        self.assertEqual(groups[0]['via'], 'words')

    def test_chinese_same_event_merges_with_two_grams(self) -> None:
        items = [
            self.make('a', 'Anthropic 推出 Claude 桌面版安装包', '公众号：甲', 3.0),
            self.make('b', 'Anthropic 推出 Claude 桌面版安装程序', '公众号：乙', 1.0),
        ]
        kept, groups = digest.dedup_titles(items)
        self.assertEqual([i['id'] for i in kept], ['a'])
        self.assertEqual(kept[0]['alsoIn'], ['b'])
        self.assertEqual(groups[0]['via'], 'words')

    def test_chinese_source_name_words_are_not_treated_as_shared_content(self) -> None:
        # 同一个公众号的两篇不同文章：源名里的「卡兹克」不能把标题撑成同一事件。
        items = [
            self.make('a', '卡兹克分享两个优化用户体验和产品动效的 Prompt', '公众号：数字生命卡兹克', 3.0),
            self.make('b', '卡兹克回答读者关于职业选择与写作节奏的问题', '公众号：数字生命卡兹克', 1.0),
        ]
        kept, groups = digest.dedup_titles(items)
        self.assertEqual(len(kept), 2)
        self.assertEqual(groups, [])

    def test_two_items_of_the_same_source_do_not_claim_multiple_sources(self) -> None:
        items = [
            self.make('a', 'Claude Skills over MCP public beta launched by Anthropic', 'Only', 3.0),
            self.make('b', 'Anthropic launches Claude Skills over MCP in public beta', 'Only', 1.0),
        ]
        kept, _ = digest.dedup_titles(items)
        self.assertEqual(len(kept), 1)
        self.assertFalse(any('个源都在报' in why for why in kept[0]['why']))

    def test_unrelated_titles_are_not_merged(self) -> None:
        items = [
            self.make('a', 'OpenAI ships a new coding agent', 'X：甲', 3.0),
            self.make('b', 'Nvidia pauses server shipments to Southeast Asia', 'X：乙', 1.0),
        ]
        kept, groups = digest.dedup_titles(items)
        self.assertEqual(len(kept), 2)
        self.assertEqual(groups, [])

    def test_titles_with_shared_noise_below_threshold_stay_separate(self) -> None:
        # 交集 4 个词，但比例 0.5 < 0.6：光「词一样」不够，还要足够像。
        items = [
            self.make('a', 'Anthropic launches Claude agent tool use runtime for teams', 'A', 3.0),
            self.make('b', 'Google ships Gemini agent tool use runtime and a new pricing page today', 'B', 1.0),
        ]
        kept, _ = digest.dedup_titles(items)
        self.assertEqual(len(kept), 2)


class R2SimhashTest(unittest.TestCase):
    def test_identical_texts_are_fully_similar(self) -> None:
        value = digest.simhash('Anthropic launches Claude Skills over MCP')
        self.assertEqual(digest.simhash_similarity(value, value), 1.0)

    def test_threshold_boundary_is_59_of_64_bits(self) -> None:
        base = 0
        five_bits = 0b11111
        six_bits = 0b111111
        self.assertGreaterEqual(digest.simhash_similarity(base, five_bits), digest.SIMHASH_THRESHOLD)
        self.assertLess(digest.simhash_similarity(base, six_bits), digest.SIMHASH_THRESHOLD)

    def test_near_identical_texts_land_above_the_threshold(self) -> None:
        base = ' '.join(f'word{i}' for i in range(100))
        a = digest.simhash(base)
        b = digest.simhash(base + ' today')
        self.assertGreaterEqual(digest.simhash_similarity(a, b), digest.SIMHASH_THRESHOLD)

    def test_empty_text_hashes_to_zero(self) -> None:
        self.assertEqual(digest.simhash('   '), 0)
        self.assertEqual(digest.item_simhash({'title': '', 'summary': ''}), 0)

    def test_simhash_is_the_second_lock_when_word_matching_misses(self) -> None:
        # 把第一把锁关掉，只留 simhash：两条标题+摘要完全一致、源不同 → 必须合并。
        items = [
            {'id': 'a', 'title': 'Claude 推出桌面版安装包', 'summary': '同一篇报道的正文摘要。' * 20,
             'source': 'A', 'publishedAt': AT.isoformat(), 'score': 1, 'rank': 3.0, 'why': []},
            {'id': 'b', 'title': 'Claude 推出桌面版安装包', 'summary': '同一篇报道的正文摘要。' * 20,
             'source': 'B', 'publishedAt': AT.isoformat(), 'score': 1, 'rank': 1.0, 'why': []},
        ]
        original = digest._titles_match
        digest._titles_match = lambda *_args, **_kwargs: False
        try:
            kept, groups = digest.dedup_titles(items)
        finally:
            digest._titles_match = original
        self.assertEqual([i['id'] for i in kept], ['a'])
        self.assertEqual(groups[0]['via'], 'simhash')

    def test_cross_batch_simhash_drops_a_new_id_for_a_pushed_event(self) -> None:
        first = {'id': 'old-id', 'title': 'Claude 推出桌面版安装包', 'summary': '正文',
                 'source': 'A', 'publishedAt': AT.isoformat()}
        second = {'id': 'new-id', 'title': 'Claude 推出桌面版安装包（更新）', 'summary': '正文',
                  'source': 'B', 'publishedAt': AT.isoformat()}
        state = {'hash': [{'h': digest.item_simhash(first), 't': AT.isoformat(), 'id': 'old-id'}]}
        kept, hits = digest.cross_batch_hashes([second], state)
        self.assertEqual(kept, [])
        self.assertEqual(hits[0]['id'], 'new-id')
        self.assertEqual(hits[0]['same_as'], 'old-id')

    def test_known_ids_are_left_to_pick_fresh_instead_of_hash_hits(self) -> None:
        same = {'id': 'already', 'title': 'Claude 推出桌面版安装包', 'summary': '正文',
                'source': 'A', 'publishedAt': AT.isoformat()}
        state = {'already': AT.isoformat(),
                 'hash': [{'h': digest.item_simhash(same), 't': AT.isoformat(), 'id': 'already'}]}
        kept, hits = digest.cross_batch_hashes([same], state)
        self.assertEqual([i['id'] for i in kept], ['already'])   # 由 pick_fresh 按推过剔除
        self.assertEqual(hits, [])


class R2StateHashTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self._old = digest.STATE_DIR, digest.STATE_FILE
        digest.STATE_DIR = self._tmp.name
        digest.STATE_FILE = os.path.join(self._tmp.name, 'state.json')

    def tearDown(self) -> None:
        digest.STATE_DIR, digest.STATE_FILE = self._old
        self._tmp.cleanup()

    def test_hashes_round_trip_through_json(self) -> None:
        state = {'hash': [{'h': 2 ** 63 + 1, 't': digest.now().isoformat(), 'id': 'a'}]}
        digest.save_state(state)
        loaded = digest.load_state()
        self.assertEqual(loaded['hash'][0]['h'], 2 ** 63 + 1)
        self.assertEqual(loaded['hash'][0]['id'], 'a')

    def test_prune_drops_stale_and_malformed_hashes(self) -> None:
        old = (digest.now() - timedelta(days=digest.STATE_KEEP_DAYS + 1)).isoformat()
        fresh = digest.now().isoformat()
        state = {'hash': [{'h': 1, 't': old, 'id': 'old'},
                          {'h': 2, 't': fresh, 'id': 'new'},
                          {'h': 'bad', 't': fresh, 'id': 'bad'},
                          {'h': 3, 't': fresh}]}
        pruned = digest.prune_state(state)
        self.assertEqual([r['h'] for r in pruned['hash']], [2, 3])   # 缺 id 的也保留（只补空 id）
        self.assertEqual(pruned['hash'][0]['id'], 'new')
        self.assertEqual(pruned['hash'][1]['id'], '')

    def test_hashes_are_capped_at_five_hundred(self) -> None:
        stamp = digest.now().isoformat()
        state = {'hash': [{'h': i, 't': stamp, 'id': f'id{i}'} for i in range(600)]}
        self.assertEqual(len(digest.prune_state(state)['hash']), digest.SIMHASH_KEEP)

    def test_add_hashes_overwrites_the_same_value_and_appends_new_ones(self) -> None:
        stamp = digest.now().isoformat()
        same = {'id': 'a', 'title': 'Claude 推出桌面版安装包', 'summary': ''}
        value = digest.item_simhash(same)
        state = {'hash': [{'h': value, 't': '2026-01-01T00:00:00+08:00', 'id': 'stale'}]}
        digest.add_hashes(state, [same, {'id': 'b', 'title': '另一条完全不同的新闻', 'summary': ''}], stamp)
        records = {r['id']: r for r in state['hash']}
        self.assertEqual(records['a']['t'], stamp)          # 同值覆盖，时间更新
        self.assertIn('b', records)
        self.assertNotIn('stale', records)

    def test_prune_keeps_plain_ids_and_hash_together(self) -> None:
        stamp = digest.now().isoformat()
        state = {'a': stamp, 'hash': [{'h': 7, 't': stamp, 'id': 'a'}]}
        pruned = digest.prune_state(state)
        self.assertEqual(pruned['a'], stamp)
        self.assertEqual(pruned['hash'][0]['h'], 7)


if __name__ == '__main__':
    sys.exit(unittest.main(verbosity=2))
