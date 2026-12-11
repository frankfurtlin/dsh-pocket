#!/usr/bin/env python3
"""R4（配额与多样性）的回归测试（标准库 unittest，不需要网络）。

    python3 tools/pocket/tests/test_digest_r4.py

覆盖：
  配额读配置 / 坏配置逐项回退 / 0 = 不限 / 兼容旧顶层 max_items / reserved 坏类型
  单源上限（精确 source、前缀频道、arXiv 走自己的配额）
  单主题上限（只看 tags[0]，无 tags 不计）
  保留位：第一轮满足 / 挤掉排名最低的非保留位 / 0 条候选不报错 / 不挤另一个保留位
  两轮填充：第一轮严格、第二轮补位、总数不超 max_items、论文配额第二轮不放
  arXiv 相关性折扣：rank 折、score 不折、论文不再占满前 4
  去重阈值分档：上一批真实候选里的 0.33–0.40 同事件对现在合并、
                 0.43 的两篇不同论文 / 0.5 的英文同主题对 / 0.62 的跨账号社交对不合并
"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import sys
import unittest
from datetime import datetime, timedelta, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
POCKET = os.path.dirname(HERE)
DIGEST = os.path.join(POCKET, 'digest.py')
CONFIG = os.path.join(POCKET, 'interests.json')

spec = importlib.util.spec_from_file_location('pocket_digest_r4', DIGEST)
digest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(digest)

TZ = timezone(timedelta(hours=8))
AT = datetime(2026, 11, 30, 12, 0, tzinfo=TZ)

CFG = {
    'topics': [{'label': '方向甲', 'weight': 2, 'keywords': ['alpha']}],
    'source_weights': {'default': 1.0, 'official': 1.4, 'paper': 1.2,
                       'media': 1.0, 'social': 0.8},
    'source_kinds': {'arXiv': 'paper', 'IT之家': 'media', 'The Decoder': 'media',
                     '官方源': 'official', 'Claude：Blog（网页）': 'official',
                     'Claude 应用发布说明': 'official'},
    'source_kind_prefixes': {'X：': 'social', '公众号：': 'social'},
}


def item(item_id: str, source: str = '媒体甲', tags=('方向甲',), score: int = 1,
         hours_ago: float = 1.0, rank: float | None = None, title: str | None = None,
         section: str | None = None) -> dict:
    published = (AT - timedelta(hours=hours_ago)).isoformat() if hours_ago is not None else ''
    out = {'id': item_id, 'title': title or item_id, 'summary': '', 'source': source,
           'publishedAt': published, 'tags': list(tags), 'score': score}
    if rank is not None:
        out['rank'] = rank
    if section is not None:
        out['section'] = section
    return out


def quota_cfg(**quotas) -> dict:
    cfg = dict(CFG)
    cfg['quotas'] = dict(quotas)
    return cfg


def capture_stderr(fn, *args, **kwargs):
    buffer = io.StringIO()
    with contextlib.redirect_stderr(buffer):
        result = fn(*args, **kwargs)
    return result, buffer.getvalue()


def count_by(items: list[dict], key) -> dict:
    counts: dict[str, int] = {}
    for it in items:
        name = key(it)
        counts[name] = counts.get(name, 0) + 1
    return counts


class QuotaConfigTest(unittest.TestCase):
    def test_defaults_apply_when_the_config_has_no_quotas(self) -> None:
        q = digest.quotas({})
        self.assertEqual(q['news'], 10)
        self.assertEqual(q['arxiv'], 2)
        self.assertEqual(q['max_items'], 12)
        self.assertEqual(q['per_source_max'], 2)
        self.assertEqual(q['per_topic_max'], 4)
        self.assertEqual(q['reserved'], {'每日市场报告': 1, 'GitHub Trending': 1, 'Product Hunt': 1})
        self.assertEqual(q['hard_source_max'], {'GitHub Trending': 3, 'Product Hunt': 3})
        self.assertAlmostEqual(q['arxiv_relevance_discount'], 0.7)
        self.assertAlmostEqual(q['dedup_ratio_social'], 0.65)
        self.assertAlmostEqual(q['dedup_ratio_other'], 0.32)

    def test_interests_json_ships_the_r4_quotas(self) -> None:
        # 配置文件和代码默认值要一致：只改一边等于配额静默失效。
        with open(CONFIG, encoding='utf-8') as handle:
            cfg = json.load(handle)
        self.assertIn('quotas', cfg)
        q = digest.quotas(cfg)
        self.assertEqual((q['news'], q['arxiv'], q['max_items']), (10, 2, 12))
        self.assertEqual((q['per_source_max'], q['per_topic_max']), (2, 4))
        self.assertEqual(q['reserved'], {'每日市场报告': 1, 'GitHub Trending': 1, 'Product Hunt': 1})
        self.assertEqual(q['hard_source_max'], {'GitHub Trending': 3, 'Product Hunt': 3})
        self.assertAlmostEqual(q['arxiv_relevance_discount'], 0.7)
        self.assertAlmostEqual(q['dedup_ratio_social'], 0.65)
        self.assertAlmostEqual(q['dedup_ratio_other'], 0.32)

    def test_a_partly_broken_config_keeps_its_good_fields(self) -> None:
        # 逐项回退：news 写坏了不能连累 per_topic_max 也跟着失效。
        q = digest.quotas({'quotas': {'news': 'many', 'per_topic_max': 3}})
        self.assertEqual(q['news'], 10)
        self.assertEqual(q['per_topic_max'], 3)

    def test_bad_types_fall_back_instead_of_crashing(self) -> None:
        cfg = {'quotas': {'max_items': None, 'per_source_max': -4, 'news': {},
                          'arxiv_relevance_discount': 2, 'dedup_ratio_other': 0,
                          'reserved': 'oops'}}
        (q, err) = capture_stderr(digest.quotas, cfg)
        self.assertEqual(q['max_items'], 12)
        self.assertEqual(q['per_source_max'], 2)
        self.assertEqual(q['news'], 10)
        self.assertAlmostEqual(q['arxiv_relevance_discount'], 0.7)
        self.assertAlmostEqual(q['dedup_ratio_other'], 0.32)
        self.assertEqual(q['reserved'], {'每日市场报告': 1, 'GitHub Trending': 1, 'Product Hunt': 1})
        self.assertEqual(q['hard_source_max'], {'GitHub Trending': 3, 'Product Hunt': 3})
        self.assertIn('reserved', err)

    def test_zero_is_a_valid_value_meaning_unlimited(self) -> None:
        q = digest.quotas({'quotas': {'per_source_max': 0, 'per_topic_max': 0, 'news': 0}})
        self.assertEqual((q['per_source_max'], q['per_topic_max'], q['news']), (0, 0, 0))

    def test_legacy_top_level_max_items_is_only_a_fallback(self) -> None:
        self.assertEqual(digest.quotas({'max_items': 5})['max_items'], 5)
        self.assertEqual(digest.quotas({'max_items': 5, 'quotas': {'max_items': 9}})['max_items'], 9)

    def test_reserved_keeps_only_positive_entries_and_drops_notes(self) -> None:
        q = digest.quotas({'quotas': {'reserved': {'_note': '说明', '甲': 0, '乙': '2'}}})
        self.assertEqual(q['reserved'], {'乙': 2})

    def test_empty_reserved_disables_the_reservation(self) -> None:
        self.assertEqual(digest.quotas({'quotas': {'reserved': {}}})['reserved'], {})


class SourceCapTest(unittest.TestCase):
    """单源上限：per_source_max=2，第一轮就把它当硬上限。"""

    def test_same_source_is_capped_and_other_sources_fill_the_batch(self) -> None:
        ranked = [item(f'hot{i}', source='IT之家') for i in range(6)]
        ranked += [item(f'other{i}', source=f'媒体{i}') for i in range(6)]
        picked, stats = digest.select_by_quota(ranked, quota_cfg(max_items=6, per_topic_max=100))
        self.assertEqual(stats['round1'], 6)                     # 第一轮就选满，第二轮不参与
        self.assertEqual(stats['round2'], 0)
        self.assertEqual(count_by(picked, lambda it: it['source'])['IT之家'], 2)

    def test_prefix_channel_groups_all_x_accounts_as_one_source(self) -> None:
        # 「8 条里 5 条来自 X」是 5 个不同账号；按精确 source 计数永远不触发，按前缀才对。
        ranked = [item(f'x{i}', source=f'X：账号{i}') for i in range(6)]
        ranked += [item(f'other{i}', source=f'媒体{i}') for i in range(6)]
        picked, stats = digest.select_by_quota(ranked, quota_cfg(max_items=6, per_topic_max=100))
        self.assertEqual(stats['round1'], 6)
        x_count = sum(1 for it in picked if it['source'].startswith('X：'))
        self.assertEqual(x_count, 2)

    def test_arxiv_uses_its_own_quota_and_not_the_per_source_cap(self) -> None:
        # 论文配额 2 必须能装满；如果 per_source_max=2 也算在 arXiv 头上就只有 2 篇（配额本身）。
        ranked = [item(f'paper{i}', source='arXiv') for i in range(8)]
        ranked += [item(f'news{i}', source=f'媒体{i}') for i in range(8)]
        picked, stats = digest.select_by_quota(ranked, quota_cfg(max_items=6, per_topic_max=100))
        self.assertEqual(stats['round1'], 6)
        papers = sum(1 for it in picked if it['source'] == 'arXiv')
        self.assertEqual(papers, 2)


class TopicCapTest(unittest.TestCase):
    def test_primary_direction_is_capped(self) -> None:
        ranked = [item(f'a{i}', source=f'媒体{i}', tags=['方向甲']) for i in range(6)]
        ranked += [item(f'b{i}', source=f'频道{i}', tags=['方向乙']) for i in range(6)]
        ranked += [item(f'c{i}', source=f'站点{i}', tags=['方向丙']) for i in range(6)]
        picked, stats = digest.select_by_quota(ranked, quota_cfg(max_items=6, per_topic_max=2))
        self.assertEqual(stats['round1'], 6)
        counts = count_by(picked, lambda it: digest._primary_topic(it))
        self.assertEqual(counts, {'方向甲': 2, '方向乙': 2, '方向丙': 2})

    def test_only_the_first_tag_counts(self) -> None:
        # tags[0] 是方向；次方向不参与计数（否则命中 AI 工程的条目会互相挤死）。
        self.assertEqual(digest._primary_topic({'tags': ['甲', '乙']}), '甲')
        self.assertEqual(digest._primary_topic({'tags': []}), '')
        self.assertEqual(digest._primary_topic({}), '')

    def test_items_without_tags_do_not_crash_or_count(self) -> None:
        ranked = [item(f'n{i}', source=f'媒体{i}', tags=[]) for i in range(8)]
        picked, stats = digest.select_by_quota(ranked, quota_cfg(max_items=4, per_topic_max=1))
        self.assertEqual(len(picked), 4)
        self.assertEqual(stats['round1'], 4)

    def test_disable_topic_cap_with_zero(self) -> None:
        ranked = [item(f'a{i}', source=f'媒体{i}', tags=['方向甲']) for i in range(6)]
        picked, _ = digest.select_by_quota(ranked, quota_cfg(max_items=4, per_topic_max=0))
        self.assertEqual(len(picked), 4)


class ReservedTest(unittest.TestCase):
    MARKET = '每日市场报告'

    def market(self, item_id: str = 'market:1', rank: float = 1.0) -> dict:
        return item(item_id, source=self.MARKET, section='市场', rank=rank,
                    title='今日市场报告已更新')

    def test_reserved_item_is_picked_normally_when_it_wins_on_rank(self) -> None:
        ranked = [self.market(rank=99.0)]
        ranked += [item(f'n{i}', source=f'媒体{i}', rank=50.0 - i) for i in range(3)]
        cfg = quota_cfg(max_items=2, reserved={self.MARKET: 1})
        picked, stats = digest.select_by_quota(ranked, cfg)
        self.assertIn('market:1', [it['id'] for it in picked])
        self.assertEqual(stats['reserved'], [])                  # 没有触发「挤掉别人」的日志

    def test_reserved_evicts_the_lowest_ranked_non_reserved_item(self) -> None:
        low = item('low', source='媒体低', rank=1.0)
        ranked = [item('a', source='媒体甲', rank=9.0),
                  item('b', source='媒体乙', rank=8.0),
                  self.market(rank=0.5),                          # 排名最低，正常轮不到
                  low]
        cfg = quota_cfg(max_items=2, reserved={self.MARKET: 1})
        picked, stats = digest.select_by_quota(ranked, cfg)
        ids = [it['id'] for it in picked]
        self.assertEqual(len(picked), 2)
        self.assertIn('market:1', ids)
        self.assertIn('a', ids)
        self.assertNotIn('b', ids)                                # 被挤掉的是排名最低的 b
        self.assertTrue(any('换出' in note for note in stats['reserved']))

    def test_reserved_with_zero_candidates_is_a_no_op(self) -> None:
        ranked = [item(f'n{i}', source=f'媒体{i}', rank=10.0 - i) for i in range(3)]
        picked, stats = digest.select_by_quota(ranked, quota_cfg(max_items=3))
        self.assertEqual(len(picked), 3)
        self.assertTrue(any('0 条候选' in note for note in stats['reserved']))
        _, err = capture_stderr(digest._log_quota, stats, picked, CFG)
        self.assertIn('0 条候选', err)                            # 只记日志，不报错

    def test_reserved_never_evicts_another_reserved_item(self) -> None:
        # 需要 2 条市场报告，但只有 1 个名额：唯一入选的就是保留位，不能把它自己换出去。
        other = item('other-market', source=self.MARKET, section='市场', rank=98.0)
        ranked = [other, item('a', source='媒体甲', rank=9.0), self.market('market:late', rank=0.1)]
        cfg = quota_cfg(max_items=1, reserved={self.MARKET: 2})
        picked, stats = digest.select_by_quota(ranked, cfg)
        self.assertEqual([it['id'] for it in picked], ['other-market'])
        self.assertTrue(any('全是保留位' in note for note in stats['reserved']))

    def test_reserved_takes_a_free_slot_when_round_one_caps_blocked_it(self) -> None:
        # 第一轮被单主题上限挡在门外，但总数还没满：直接补进去，不挤任何人。
        ranked = [item(f'a{i}', source=f'媒体{i}', tags=['方向甲'], rank=9.0 - i) for i in range(4)]
        ranked.append(item('market:1', source=self.MARKET, tags=['方向甲'], rank=1.0))
        cfg = quota_cfg(max_items=6, per_topic_max=4, reserved={self.MARKET: 1})
        picked, stats = digest.select_by_quota(ranked, cfg)
        self.assertEqual(len(picked), 5)
        self.assertIn('market:1', [it['id'] for it in picked])
        self.assertTrue(any('补入空位' in note for note in stats['reserved']))


class TwoRoundTest(unittest.TestCase):
    def test_round_one_respects_caps_then_round_two_fills(self) -> None:
        ranked = [item(f'x{i}', source='X：账号0') for i in range(6)]
        ranked += [item(f'm{i}', source=f'媒体{i}') for i in range(6)]
        cfg = quota_cfg(max_items=12, per_topic_max=100)
        picked, stats = digest.select_by_quota(ranked, cfg)
        self.assertEqual(stats['round1'], 8)       # X 频道 2 + 6 个媒体 = 8
        self.assertEqual(stats['round2'], 4)       # 剩下 4 条 X 频道条目补位
        self.assertEqual(stats['total'], 12)

    def test_two_rounds_never_exceed_max_items(self) -> None:
        ranked = [item(f'n{i}', source=f'媒体{i}') for i in range(30)]
        picked, stats = digest.select_by_quota(ranked, quota_cfg(max_items=7, per_topic_max=100))
        self.assertEqual(len(picked), 7)
        self.assertLessEqual(stats['round1'] + stats['round2'], 7)

    def test_second_round_does_not_expand_the_arxiv_quota(self) -> None:
        # 回归：放开了论文配额的话，arXiv 富余的那几天会从 2 篇涨到 10 篇（实测过）。
        ranked = [item(f'paper{i}', source='arXiv') for i in range(10)]
        ranked += [item(f'news{i}', source=f'媒体{i}') for i in range(10)]
        picked, stats = digest.select_by_quota(ranked, quota_cfg(max_items=12, per_topic_max=100))
        self.assertEqual(sum(1 for it in picked if it['source'] == 'arXiv'), 2)
        self.assertEqual(len(picked), 12)

    def test_news_absorbs_the_slots_arxiv_left_empty(self) -> None:
        # arXiv 一条都没有时不该只剩 10 条新闻。
        ranked = [item(f'news{i}', source=f'媒体{i}') for i in range(20)]
        picked, stats = digest.select_by_quota(ranked, quota_cfg(max_items=12, per_topic_max=100))
        self.assertEqual(stats['round1'], 10)
        self.assertEqual(stats['round2'], 2)
        self.assertEqual(len(picked), 12)

    def test_log_reports_both_rounds(self) -> None:
        ranked = [item(f'news{i}', source=f'媒体{i}') for i in range(20)]
        picked, stats = digest.select_by_quota(ranked, quota_cfg(max_items=12, per_topic_max=100))
        _, err = capture_stderr(digest._log_quota, stats, picked, CFG)
        self.assertIn('第一轮 10 条', err)
        self.assertIn('第二轮 +2 条', err)
        self.assertIn('共 12 条', err)
        self.assertIn('源分布', err)
        self.assertIn('方向分布', err)


class ArxivDiscountTest(unittest.TestCase):
    def paper(self, item_id: str, score: int, days_ago: float = 7.0) -> dict:
        return item(item_id, source='arXiv', score=score, hours_ago=days_ago * 24)

    def news(self, item_id: str, score: int, source: str = '官方源', hours_ago: float = 1.0) -> dict:
        return item(item_id, source=source, score=score, hours_ago=hours_ago)

    def test_rank_discounts_relevance_but_score_stays_original(self) -> None:
        papers = [self.paper('p', 20)]
        cfg = quota_cfg(arxiv_relevance_discount=0.85)
        digest.rank_items(papers, cfg, AT)
        # 单条批次里相关性归一成 1.0，折扣乘在归一后的相关性项上 → 0.85；
        # 单条 arXiv 的源权重是本批最大、新鲜度按天为 0，所以 rank = 0.55×0.85 + 0.20。
        self.assertEqual(papers[0]['score'], 20)                 # 原始相关性不被改写
        self.assertAlmostEqual(papers[0]['rankParts']['relevance'], 0.85)
        self.assertAlmostEqual(papers[0]['rank'], round(0.55 * 0.85 + 0.20, 4))

    def test_discount_of_one_keeps_the_top_relevance_at_one(self) -> None:
        papers = [self.paper('p', 20)]
        digest.rank_items(papers, quota_cfg(arxiv_relevance_discount=1.0), AT)
        self.assertAlmostEqual(papers[0]['rankParts']['relevance'], 1.0)
        self.assertAlmostEqual(papers[0]['rank'], round(0.55 + 0.20, 4))

    def test_news_can_break_into_the_top_four_of_a_paper_heavy_batch(self) -> None:
        batch = [self.paper('p1', 21), self.paper('p2', 19), self.paper('p3', 17),
                 self.paper('p4', 17), self.news('n1', 11)]
        digest.rank_items(batch, quota_cfg(arxiv_relevance_discount=0.85), AT)
        order = [it['id'] for it in sorted(batch, key=digest._sort_key)]
        self.assertIn('n1', order[:4])
        self.assertEqual(order[0], 'n1')                        # 最新 + 官方源在归一化后胜出
        self.assertEqual(order[1], 'p1')                        # 论文里相关性最高的仍是 p1

    def test_without_the_discount_the_papers_get_the_full_relevance_share(self) -> None:
        batch = [self.paper('p1', 21), self.paper('p2', 19), self.paper('p3', 17),
                 self.paper('p4', 17), self.news('n1', 11)]
        digest.rank_items(batch, quota_cfg(arxiv_relevance_discount=1.0), AT)
        paper = next(it for it in batch if it['id'] == 'p1')
        self.assertAlmostEqual(paper['rankParts']['relevance'], 1.0)
        self.assertLess(paper['rankParts']['source'], 1.0)      # paper 源权重 1.2 < 官方 1.4
        order = [it['id'] for it in sorted(batch, key=digest._sort_key)]
        self.assertEqual(order[0], 'n1')                        # 新鲜度仍占 0.25 权重


class DedupTierTest(unittest.TestCase):
    """用上一批真实候选里的标题对回放阈值分档（比例在测试里现算，不写死结论）。"""

    def make(self, item_id: str, title: str, source: str, rank: float) -> dict:
        return {'id': item_id, 'title': title, 'summary': '', 'source': source,
                'publishedAt': AT.isoformat(), 'tags': ['方向甲'], 'score': 1,
                'rank': rank, 'why': [], 'section': '媒体', 'sourceWeight': 1.0}

    def ratio(self, a: dict, b: dict) -> float:
        tokens_a, _ = digest._title_tokens(a['title'], a.get('source') or '')
        tokens_b, _ = digest._title_tokens(b['title'], b.get('source') or '')
        return len(tokens_a & tokens_b) / min(len(tokens_a), len(tokens_b))

    def merged(self, a: dict, b: dict, cfg: dict | None = None) -> bool:
        kept, _ = digest.dedup_titles([a, b], cfg if cfg is not None else CFG)
        return len(kept) == 1

    # ── 该合并的同事件对 ────────────────────────────────────────────────
    def test_chinese_cross_source_minimax_pair_merges(self) -> None:
        a = self.make('it', 'MiniMax 披露内部模型逆向评估：编写 200 万行 Rust 复刻复杂闭源软件主要功能',
                      'IT之家', 3.0)
        b = self.make('wx', 'MiniMax 评估内部模型逆向能力：200 万行 Rust 克隆知名二进制分析软件',
                      '公众号：MiniMax（稀宇科技）', 1.0)
        self.assertAlmostEqual(self.ratio(a, b), 0.40, delta=0.03)
        self.assertTrue(self.merged(a, b))
        kept, groups = digest.dedup_titles([a, b], CFG)
        self.assertEqual(kept[0]['id'], 'it')                    # 保留 rank 高的
        self.assertEqual(kept[0]['alsoIn'], ['wx'])

    def test_chinese_same_event_from_two_outlets_merges(self) -> None:
        a = self.make('decoder', 'Anthropic 否认 Claude 蓄意破坏 AI 开发相关编码任务的指控',
                      'The Decoder', 3.0)
        b = self.make('tc', 'Anthropic 否认 Claude 被训练来蓄意破坏用户工作', 'TechCrunch：AI（RSS）', 1.0)
        self.assertAlmostEqual(self.ratio(a, b), 0.33, delta=0.03)
        self.assertTrue(self.merged(a, b))

    def test_same_account_two_phrasings_of_one_event_merge(self) -> None:
        a = self.make('ian1', 'Latent Space 工具支持在手机上缩放探索 1 亿张图像的潜空间组织',
                      'X：Ian Johnson（Latent Space 联创）', 3.0)
        b = self.make('ian2', 'Ian Johnson 发布可按 latent space 结构浏览 1 亿张图像的手机端页面',
                      'X：Ian Johnson（Latent Space 联创）', 1.0)
        self.assertAlmostEqual(self.ratio(a, b), 0.33, delta=0.03)
        self.assertTrue(self.merged(a, b))

    def test_chinese_official_pair_that_the_old_threshold_missed_now_merges(self) -> None:
        a = self.make('blog', 'Claude 推出 Install as app：artifacts 可安装为 Mac 和 Windows 桌面应用',
                      'Claude：Blog（网页）', 3.0)
        b = self.make('notes', 'Claude 月度回顾转正，artifact 可装为桌面应用，连接器文件传输开启 beta',
                      'Claude 应用发布说明', 1.0)
        self.assertAlmostEqual(self.ratio(a, b), 0.38, delta=0.03)
        self.assertTrue(self.merged(a, b))

    # ── 不该合并的「同主题不同帖 / 不同论文」────────────────────────────
    def test_cross_account_social_posts_about_one_topic_stay_apart(self) -> None:
        # 上一批实测 0.62 的那对：两个账号都在谈「智能体循环」，但不是同一事件。
        a = self.make('mp', 'xAI 员工用智能体循环开发软件的实践观察', 'X：Matt Palmer（SpaceXSI）', 3.0)
        b = self.make('ps', '用智能体循环优化 Next.js 博客', 'X：Philipp Schmid（Google DeepMind）', 1.0)
        self.assertAlmostEqual(self.ratio(a, b), 0.62, delta=0.03)
        self.assertFalse(self.merged(a, b))

    def test_two_different_papers_sharing_coding_agent_words_stay_apart(self) -> None:
        a = self.make('p1', 'How Good Are Coding Agents at Automatic Algorithm Design?', 'arXiv', 3.0)
        b = self.make('p2', 'How Much Do Coding Agents Over-Edit, and Why? An Empirical Study',
                      'arXiv', 1.0)
        self.assertAlmostEqual(self.ratio(a, b), 0.43, delta=0.03)
        self.assertFalse(self.merged(a, b))

    def test_english_same_topic_pair_stays_apart(self) -> None:
        a = self.make('ea', 'Anthropic launches Claude agent tool use runtime for teams', 'A', 3.0)
        b = self.make('eb', 'Google ships Gemini agent tool use runtime and a new pricing page today',
                      'B', 1.0)
        self.assertAlmostEqual(self.ratio(a, b), 0.50, delta=0.03)
        self.assertFalse(self.merged(a, b))

    def test_cross_account_social_posts_on_superintelligence_stay_apart(self) -> None:
        a = self.make('indigo', 'SALP Letter 5 十大观点：RSI 与 2027 超级智能',
                      'X：indigo (@indigox)', 3.0)
        b = self.make('musk', 'Elon Musk 称超级智能 AI 将消除任何公司的软件优势',
                      'X：Elon Musk (@elonmusk, xAI)', 1.0)
        self.assertAlmostEqual(self.ratio(a, b), 0.43, delta=0.03)
        self.assertFalse(self.merged(a, b))

    # ── 阈值本身 ────────────────────────────────────────────────────────
    def test_threshold_bucket_per_pair_type(self) -> None:
        q = digest.quotas(CFG)
        social = q['dedup_ratio_social']
        other = q['dedup_ratio_other']
        mark = self.make('m', '标题', 'X：甲', 1.0)
        self.assertEqual(digest.dedup_threshold(mark, self.make('n', '标题', 'X：乙', 1.0), CFG), social)
        self.assertEqual(digest.dedup_threshold(mark, self.make('n', '标题', 'X：甲', 1.0), CFG), other)
        paper = self.make('p', 'Paper', 'arXiv', 1.0)
        self.assertEqual(digest.dedup_threshold(paper, self.make('q', 'Paper', 'arXiv', 1.0), CFG), social)
        en = self.make('e', 'English title here', '媒体甲', 1.0)
        self.assertEqual(digest.dedup_threshold(en, self.make('f', 'English title here', '媒体乙', 1.0), CFG),
                         social)
        zh = self.make('z', '中文标题', 'IT之家', 1.0)
        self.assertEqual(digest.dedup_threshold(zh, self.make('y', '中文标题', 'The Decoder', 1.0), CFG),
                         other)

    def test_the_thresholds_come_from_config(self) -> None:
        # 把严档调低到 0.55，0.62 的跨账号社交对就会被并回去（配置确实在生效）。
        a = self.make('mp', 'xAI 员工用智能体循环开发软件的实践观察', 'X：Matt Palmer（SpaceXSI）', 3.0)
        b = self.make('ps', '用智能体循环优化 Next.js 博客', 'X：Philipp Schmid（Google DeepMind）', 1.0)
        self.assertFalse(self.merged(a, b))
        loose = quota_cfg(dedup_ratio_social=0.55, dedup_ratio_other=0.32)
        self.assertTrue(self.merged(a, b, loose))
        # 把宽档调到 0.85，0.40 的中文同事件对也不再合并。
        c = self.make('it', 'MiniMax 披露内部模型逆向评估：编写 200 万行 Rust 复刻复杂闭源软件主要功能',
                      'IT之家', 3.0)
        d = self.make('wx', 'MiniMax 评估内部模型逆向能力：200 万行 Rust 克隆知名二进制分析软件',
                      '公众号：MiniMax（稀宇科技）', 1.0)
        self.assertTrue(self.merged(c, d))
        strict = quota_cfg(dedup_ratio_social=0.65, dedup_ratio_other=0.85)
        self.assertFalse(self.merged(c, d, strict))


if __name__ == '__main__':
    sys.exit(unittest.main(verbosity=2))
