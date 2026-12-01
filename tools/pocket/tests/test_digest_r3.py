#!/usr/bin/env python3
"""R3（归一化排序 + 负向词 + IDF）的回归测试（标准库 unittest，不需要网络）。

    python3 tools/pocket/tests/test_digest_r3.py

覆盖：
  归一化加权：三项各除本批最大值、分母为 0 记 0、rankParts 0..1 且与 rank 对得上
  权重配置：坏值逐项回退、非 dict 回退、全 0 回退；arXiv 折扣不被归一化抵消
  负向词：全局 + topic 级叠加、同一词标题/正文只算一次、扣分下限 0、扣到 0 被剔除
负向词倍数：从配置读、默认 2.5、单次命中扣 2.5、多次命中线性累计、发布配置与代码同源
  IDF：样本 < 20 退回 1.0、高频词 idf 低 / 低频词 idf 高、df 按标题条数、
       中文 2-gram 不走 IDF（配置里的中文整词才走）、重算后低频词得分更高
  history 语料：最近 N 批、坏文件跳过、index.json 不算一批
"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import math
import os
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
DIGEST = os.path.join(os.path.dirname(HERE), 'digest.py')

spec = importlib.util.spec_from_file_location('pocket_digest_r3', DIGEST)
digest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(digest)

TZ = timezone(timedelta(hours=8))
AT = datetime(2026, 11, 30, 12, 0, tzinfo=TZ)

CFG = {
    'topics': [
        {'id': 't1', 'label': '方向甲', 'weight': 2,
         'keywords': ['alpha', 'model'], 'negative_keywords': ['funding']},
        {'id': 't2', 'label': '方向乙', 'weight': 1, 'keywords': ['模型']},
    ],
    'source_weights': {'default': 1.0, 'official': 1.4, 'paper': 1.2,
                       'media': 1.0, 'social': 0.8},
    'source_kinds': {'arXiv': 'paper', '官方源': 'official'},
    'source_kind_prefixes': {'X：': 'social'},
    'rank_weights': {'relevance': 0.55, 'source': 0.20, 'freshness': 0.25},
    'negative_keywords': ['hiring'],
    'negative_penalty': 0.15,
}


def item(item_id: str, title: str = 'alpha', body: str = '', source: str = '媒体',
         hours_ago: float | None = 1.0, score: float = 1.0) -> dict:
    published = '' if hours_ago is None else (AT - timedelta(hours=hours_ago)).isoformat()
    return {'id': item_id, 'title': title, 'summary': body, 'source': source,
            'publishedAt': published, 'tags': [], 'score': score}


def capture_stderr(fn, *args, **kwargs):
    buffer = io.StringIO()
    with contextlib.redirect_stderr(buffer):
        result = fn(*args, **kwargs)
    return result, buffer.getvalue()


class NormalizationTest(unittest.TestCase):
    def setUp(self) -> None:
        digest._QUOTA_WARNED.clear()

    def test_rank_parts_are_normalized_by_batch_max_and_weighted(self) -> None:
        items = [item('a', source='官方源', hours_ago=1, score=9),
                 item('b', source='媒体', hours_ago=10, score=3)]
        digest.rank_items(items, CFG, AT)
        a, b = items
        # 相关性 9/9、源权重 1.4/1.4、新鲜度 3/3 → 三项满分，rank = 0.55+0.20+0.25。
        self.assertEqual(a['rankParts'],
                         {'relevance': 1.0, 'source': 1.0, 'freshness': 1.0})
        self.assertAlmostEqual(a['rank'], 1.0)
        # b：相关性 3/9，源权重 1.0/1.4，新鲜度 0（最旧）。
        self.assertAlmostEqual(b['rankParts']['relevance'], round(3 / 9, 4))
        self.assertAlmostEqual(b['rankParts']['source'], round(1 / 1.4, 4))
        self.assertAlmostEqual(b['rankParts']['freshness'], 0.0)
        expected = round(0.55 * b['rankParts']['relevance']
                         + 0.20 * b['rankParts']['source'], 4)
        self.assertAlmostEqual(b['rank'], expected)

    def test_zero_maxima_do_not_divide_by_zero(self) -> None:
        items = [item('a', title='nothing', score=0, hours_ago=None),
                 item('b', title='nothing', score=0, hours_ago=None)]
        digest.rank_items(items, CFG, AT)                    # 0 分 + 没时间：两个分母都是 0
        for entry in items:
            self.assertEqual(entry['rankParts']['relevance'], 0.0)
            self.assertEqual(entry['rankParts']['freshness'], 0.0)
        # 源权重分母还在（都是 1.0），所以只剩 source 项的 0.20。
        self.assertAlmostEqual(items[0]['rank'], 0.20)

    def test_zero_source_weight_maximum_does_not_divide_by_zero(self) -> None:
        cfg = dict(CFG)
        cfg['source_weights'] = {'default': 0.0, 'official': 0.0, 'paper': 0.0,
                                 'media': 0.0, 'social': 0.0}
        items = [item('a', score=5, hours_ago=1)]
        digest.rank_items(items, cfg, AT)
        self.assertEqual(items[0]['rankParts']['source'], 0.0)
        self.assertAlmostEqual(items[0]['rank'], 0.55 + 0.25)   # rel 满分 + fresh 满分

    def test_bad_rank_weights_fall_back_per_key(self) -> None:
        defaults = dict(digest.DEFAULT_RANK_WEIGHTS)
        got = digest.rank_weights({'rank_weights': {'relevance': 'oops', 'source': -3,
                                                    'freshness': 0.5}})
        self.assertEqual(got, {'relevance': 0.55, 'source': 0.20, 'freshness': 0.5})
        self.assertEqual(digest.rank_weights({}), defaults)
        self.assertEqual(digest.rank_weights({'rank_weights': []}), defaults)
        self.assertEqual(digest.rank_weights({'rank_weights': {'relevance': 0.0,
                                                               'source': 0.0,
                                                               'freshness': 0.0}}), defaults)
        nan = digest.rank_weights({'rank_weights': {'relevance': float('nan')}})
        self.assertEqual(nan, defaults)

    def test_arxiv_discount_survives_normalization(self) -> None:
        batch = [item('paper', source='arXiv', hours_ago=24 * 7, score=20),
                 item('news', source='媒体', hours_ago=1, score=5)]
        digest.rank_items(batch, CFG, AT)
        paper, news = batch
        # 20/20 归一到 1.0 后再乘 0.85；如果先打折再归一，这里会变成 1.0，折扣就没了。
        self.assertAlmostEqual(paper['rankParts']['relevance'], 0.85)
        self.assertAlmostEqual(news['rankParts']['relevance'], round(5 / 20, 4))
        self.assertEqual(paper['score'], 20)                 # score 仍是原始相关性

    def test_private_scoring_text_is_dropped(self) -> None:
        entry = item('x', title='alpha', score=0)
        entry['_text'] = 'alpha hiring'
        digest.rescore_items([entry], CFG, [])
        self.assertNotIn('_text', entry)

    def test_rank_parts_present_and_consistent_for_rank(self) -> None:
        items = [item('a', source='官方源', hours_ago=1, score=7),
                 item('b', source='X：某人', hours_ago=4, score=5),
                 item('c', source='媒体', hours_ago=20, score=2)]
        weights = digest.rank_weights(CFG)
        digest.rank_items(items, CFG, AT)
        for entry in items:
            parts = entry['rankParts']
            self.assertEqual(set(parts), {'relevance', 'source', 'freshness'})
            for value in parts.values():
                self.assertGreaterEqual(value, 0.0)
                self.assertLessEqual(value, 1.0)
            self.assertAlmostEqual(
                entry['rank'],
                round(weights['relevance'] * parts['relevance']
                      + weights['source'] * parts['source']
                      + weights['freshness'] * parts['freshness'], 4))


class NegativeTest(unittest.TestCase):
    def setUp(self) -> None:
        digest._QUOTA_WARNED.clear()

    def test_global_and_topic_negatives_stack(self) -> None:
        # 正向：title 命中 alpha 两次 → 方向权重 2 × min(2,3) = 4。
        # 负向：全局 hiring 1 个 + 方向甲 funding 1 个 → 4 - 0.15×2 = 3.7。
        entry = item('x', title='alpha hiring funding', score=0)
        stats = digest.rescore_items([entry], CFG, [])
        self.assertAlmostEqual(entry['score'], 3.7)
        self.assertEqual(stats['negative'][0]['hits'], 2)
        self.assertEqual(stats['negative'][0]['words'], ['hiring', 'funding'])
        self.assertAlmostEqual(stats['negative'][0]['before'], 4.0)

    def test_same_negative_word_in_title_and_body_counts_once(self) -> None:
        entry = item('x', title='alpha hiring', body='hiring again', score=0)
        stats = digest.rescore_items([entry], CFG, [])
        self.assertEqual(stats['negative'][0]['hits'], 1)
        # 4 - 0.15 = 3.85，score 只保留 1 位小数 → 3.9（扣分是按全精度算完再舍入的）。
        self.assertAlmostEqual(entry['score'], 3.9)

    def test_negative_score_floor_is_zero(self) -> None:
        words = [f'neg{i}' for i in range(30)]
        cfg = dict(CFG)
        cfg['negative_keywords'] = words
        cfg['topics'] = [{'id': 't1', 'label': '方向甲', 'weight': 2,
                          'keywords': ['alpha'], 'negative_keywords': []}]
        entry = item('x', title='alpha ' + ' '.join(words), score=0)
        stats = digest.rescore_items([entry], cfg, [])
        self.assertEqual(entry['score'], 0.0)                # 4 - 30×0.15 = -0.5 → 0
        self.assertEqual(stats['negative'][0]['hits'], 30)
        kept, dropped = digest.drop_irrelevant([entry])
        self.assertEqual(kept, [])
        self.assertEqual([it['id'] for it in dropped], ['x'])

    def test_negatives_only_apply_to_the_topic_that_matched(self) -> None:
        # 方向乙（关键词「模型」）没命中，它的负向词不该扣；方向乙眼下没有负向词，
        # 这里用「方向甲没命中时 topic 负向词不生效」来锁语义。
        cfg = dict(CFG)
        cfg['topics'] = [{'id': 't1', 'label': '方向甲', 'weight': 2,
                          'keywords': ['alpha'], 'negative_keywords': ['funding']}]
        entry = item('x', title='model funding', score=0)
        digest.rescore_items([entry], cfg, [])
        self.assertEqual(entry['score'], 0.0)                # 连正向都没命中 → 0

        hit = item('y', title='模型 funding', score=0)
        cfg['topics'].append({'id': 't2', 'label': '方向乙', 'weight': 1,
                              'keywords': ['模型'], 'negative_keywords': []})
        digest.rescore_items([hit], cfg, [])
        self.assertAlmostEqual(hit['score'], 2.0)            # 命中方向乙，没负向词

    def test_market_report_is_not_rescored(self) -> None:
        market = {'id': 'market:20261130.html', 'title': '今日市场报告已更新',
                  'summary': 'hiring 广告', 'source': '每日市场报告',
                  'tags': ['A 股与资源品'], 'score': 2}
        digest.rescore_items([market], CFG, ['hiring 广告'])
        self.assertEqual(market['score'], 2)                 # 自家管线指向器保持常量分
        self.assertEqual(market['tags'], ['A 股与资源品'])

    def test_negative_items_lose_to_clean_items_and_miss_the_top_list(self) -> None:
        clean = [item('c1', title='alpha', hours_ago=1, score=0),
                 item('c2', title='alpha', hours_ago=2, score=0)]
        dirty = [item('b1', title='alpha hiring', hours_ago=5, score=0),
                 item('b2', title='alpha funding', hours_ago=6, score=0),
                 item('b3', title='alpha hiring funding', hours_ago=7, score=0)]
        items = clean + dirty
        digest.rescore_items(items, CFG, [])
        digest.rank_items(items, CFG, AT)
        order = [it['id'] for it in sorted(items, key=digest._sort_key)]
        self.assertEqual(order[:2], ['c1', 'c2'])
        picked, _ = digest.select_by_quota(
            sorted(items, key=digest._sort_key),
            {'topics': CFG['topics'], 'quotas': {'max_items': 2, 'per_source_max': 0,
                                                 'per_topic_max': 0}})
        self.assertEqual([it['id'] for it in picked], ['c1', 'c2'])


class IdfTest(unittest.TestCase):
    TITLES = (['model in title %d' % i for i in range(30)]
              + ['mmlu benchmark'] + ['other %d' % i for i in range(9)])

    def test_sample_below_twenty_falls_back_to_one(self) -> None:
        small = self.TITLES[:19]
        self.assertEqual(digest.idf_weight('model', small), 1.0)
        self.assertEqual(set(digest.keyword_idf_map(CFG, small).values()), {1.0})

    def test_frequent_word_gets_lower_idf_than_rare_word(self) -> None:
        frequent = digest.idf_weight('model', self.TITLES)
        rare = digest.idf_weight('mmlu', self.TITLES)
        self.assertAlmostEqual(frequent, round(math.log(40 / 30), 4))
        self.assertAlmostEqual(rare, round(math.log(40 / 1), 4))
        self.assertLess(frequent, 1.0)
        self.assertGreater(rare, frequent)

    def test_df_counts_titles_not_occurrences(self) -> None:
        titles = ['model model model', 'other']
        self.assertEqual(digest.keyword_df(CFG, titles)['model'], 1)

    def test_chinese_bigram_does_not_get_idf(self) -> None:
        titles = (['发布 模型 %d' % i for i in range(30)] + ['其他 %d' % i for i in range(10)])
        # 机器切出来的 2-gram：哪怕 df 再高，也不走 IDF。
        self.assertTrue(digest._has_cjk('发布'))
        self.assertEqual(digest.idf_weight('发布', titles), 1.0)
        # 配置里人工写的中文整词（whole_word=True）才走 IDF。
        self.assertAlmostEqual(digest.idf_weight('模型', titles, whole_word=True),
                               round(math.log(40 / 30), 4))
        cfg = {'topics': [{'label': 'T', 'weight': 1, 'keywords': ['模型', 'model']}]}
        idf = digest.keyword_idf_map(cfg, titles)
        self.assertLess(idf['模型'], 1.0)
        self.assertIn('model', idf)                          # 英文词照算（这里 df=0 → log N）
        self.assertAlmostEqual(idf['model'], round(math.log(40), 4))

    def test_unknown_term_is_not_weighted(self) -> None:
        self.assertEqual(digest.idf_weight('zzz', self.TITLES, eligible={'model'}), 1.0)

    def test_rescore_moves_weight_toward_the_rare_keyword(self) -> None:
        cfg = {'topics': [{'label': 'T', 'weight': 2, 'keywords': ['model', 'mmlu']}],
               'source_weights': {'default': 1.0},
               'rank_weights': {'relevance': 0.55, 'source': 0.20, 'freshness': 0.25},
               'negative_keywords': [], 'negative_penalty': 0.15}
        corpus = (['model common %d' % i for i in range(30)]
                  + ['mmlu rare'] + ['other %d' % i for i in range(9)])
        items = [item('common', title='model', score=0),
                 item('rare', title='mmlu', score=0)]
        digest.rescore_items(items, cfg, corpus)
        self.assertGreater(items[1]['score'], items[0]['score'])
        self.assertAlmostEqual(items[0]['score'], 1.2)       # 4 × log(42/31) ≈ 1.21
        self.assertAlmostEqual(items[1]['score'], 12.2)      # 4 × log(42/2) ≈ 12.18


class HistoryCorpusTest(unittest.TestCase):
    def test_history_titles_reads_newest_batches_and_skips_index(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            def write(name: str, payload) -> None:
                with open(os.path.join(tmp, name), 'w', encoding='utf-8') as handle:
                    json.dump(payload, handle, ensure_ascii=False)

            write('20261130-1200.json', {'items': [{'title': 'newer'}]})
            write('20261130-0600.json', {'items': [{'title': 'older'}]})
            write('20261129-1800.json', {'items': [{'title': 'oldest'}]})
            with open(os.path.join(tmp, '20261130-1400.json'), 'w', encoding='utf-8') as handle:
                handle.write('{broken')                      # 坏文件跳过
            write('index.json', {'batches': [{'id': '20261130-1200'}]})
            with mock.patch.object(digest, 'history_dir', return_value=tmp):
                self.assertEqual(digest.history_titles(limit=2), ['newer', 'older'])
                self.assertEqual(len(digest.history_titles(limit=30)), 3)

    def test_missing_history_directory_returns_empty(self) -> None:
        with mock.patch.object(digest, 'history_dir', return_value=''):
            self.assertEqual(digest.history_titles(), [])


class NegativePenaltyValueTest(unittest.TestCase):
    """negative_penalty 的取值与累计口径（2026-12-01 从 0.15 调到 2.5）。

    这条参数是「配置驱动」的：interests.json 写 2.5，代码 DEFAULT_NEGATIVE_PENALTY
    也是 2.5（配置读坏时回退用）。所以测试要同时锁住「从配置读」和「单次扣多少」。
    """

    # 正向 12 分（alpha 在标题里命中 → 2 次 → 封顶 3 时按 2/2 计 → 方向权重 6 × 2），
    # 负向：全局 hiring + 方向甲 funding + 全局 广告，单次 -2.5，多命中线性累计。
    WEIGHT = 6

    def setUp(self) -> None:
        digest._QUOTA_WARNED.clear()

    def _cfg(self, penalty: float = 2.5) -> dict:
        return {
            'topics': [{'id': 't1', 'label': '方向甲', 'weight': self.WEIGHT,
                        'keywords': ['alpha'], 'negative_keywords': ['funding']}],
            'source_weights': {'default': 1.0},
            'rank_weights': {'relevance': 0.55, 'source': 0.20, 'freshness': 0.25},
            'negative_keywords': ['hiring', '广告'],
            'negative_penalty': penalty,
        }

    def test_penalty_reads_from_config(self) -> None:
        self.assertEqual(digest.negative_penalty({'negative_penalty': 2.5}), 2.5)
        self.assertEqual(digest.negative_penalty({'negative_penalty': 3}), 3.0)
        self.assertEqual(digest.negative_penalty({'negative_penalty': 0}), 0.0)
        # 缺项 / 坏值回退代码默认值（也跟着调到 2.5，不能留 0.15 的老值）。
        self.assertEqual(digest.negative_penalty({}), digest.DEFAULT_NEGATIVE_PENALTY)
        self.assertEqual(digest.DEFAULT_NEGATIVE_PENALTY, 2.5)
        for bad in ('oops', -1, None, True, []):
            self.assertEqual(digest.negative_penalty({'negative_penalty': bad}), 2.5)

    def test_shipped_config_matches_code_default(self) -> None:
        """发布配置与代码默认值同源：只改一处会让「配置读不到」时悄悄退回弱惩罚。"""
        cfg = digest.load_config()
        self.assertEqual(cfg['negative_penalty'], 2.5)
        self.assertEqual(digest.negative_penalty(cfg), 2.5)

    def test_rescore_reports_the_configured_multiplier(self) -> None:
        stats = digest.rescore_items([item('x', title='alpha hiring', score=0)],
                                     self._cfg(), [])
        self.assertEqual(stats['penalty'], 2.5)

    def test_single_hit_deducts_two_point_five(self) -> None:
        entry = item('x', title='alpha hiring', score=0)
        stats = digest.rescore_items([entry], self._cfg(), [])
        self.assertAlmostEqual(stats['negative'][0]['before'], 12.0)
        self.assertAlmostEqual(entry['score'], 9.5)          # 12 - 2.5
        self.assertEqual(stats['negative'][0]['words'], ['hiring'])
        # 同一个条目在旧倍数 0.15 下只扣 0.15 —— 这次调参要解决的正是这个差距。
        old = item('y', title='alpha hiring', score=0)
        digest.rescore_items([old], self._cfg(penalty=0.15), [])
        self.assertAlmostEqual(old['score'], 11.8)           # 12 - 0.15 = 11.85 → 舍入到 11.8

    def test_multiple_hits_accumulate_linearly(self) -> None:
        two = item('two', title='alpha hiring funding', score=0)       # 1 全局 + 1 topic
        three = item('three', title='alpha hiring 广告 funding', score=0)  # 2 全局 + 1 topic
        stats = digest.rescore_items([two, three], self._cfg(), [])
        self.assertAlmostEqual(two['score'], 7.0)            # 12 - 2.5×2
        self.assertAlmostEqual(three['score'], 4.5)          # 12 - 2.5×3
        by_id = {entry['id']: entry for entry in stats['negative']}
        self.assertEqual(by_id['two']['hits'], 2)
        self.assertEqual(by_id['three']['hits'], 3)
        self.assertEqual(by_id['three']['words'],
                         ['hiring', '广告', 'funding'])

    def test_score_floor_is_zero_and_zeroed_items_are_dropped(self) -> None:
        # 6 个不同负向词 × 2.5 = 15 > 12 → 扣到 -3，下限 0；扣到 0 的条目等同
        # 不相关，排序前剔除（同词重复在一次打分里只算一次，所以这里用 6 个不同的词）。
        words = ['hiring', '广告', '促销', '抽奖', '报名']
        cfg = self._cfg()
        cfg['negative_keywords'] = words
        entry = item('floor', title='alpha ' + ' '.join(words) + ' funding', score=0)
        stats = digest.rescore_items([entry], cfg, [])
        self.assertEqual(stats['negative'][0]['hits'], 6)
        self.assertEqual(stats['negative'][0]['words'], words + ['funding'])
        self.assertEqual(entry['score'], 0.0)
        kept, dropped = digest.drop_irrelevant([entry])
        self.assertEqual(kept, [])
        self.assertEqual([it['id'] for it in dropped], ['floor'])

    def test_dropped_item_does_not_join_the_ranked_list(self) -> None:
        words = ['hiring', '广告', '促销', '抽奖', '报名']
        cfg = self._cfg()
        cfg['negative_keywords'] = words
        clean = item('clean', title='alpha', score=0)
        dirty = item('dirty', title='alpha ' + ' '.join(words) + ' funding', score=0)
        items = [clean, dirty]
        digest.rescore_items(items, cfg, [])
        kept, dropped = digest.drop_irrelevant(items)
        self.assertEqual([it['id'] for it in kept], ['clean'])
        self.assertEqual([it['id'] for it in dropped], ['dirty'])
        digest.rank_items(kept, cfg, AT)
        self.assertEqual([it['id'] for it in sorted(kept, key=digest._sort_key)],
                         ['clean'])


if __name__ == '__main__':
    sys.exit(unittest.main(verbosity=2))
