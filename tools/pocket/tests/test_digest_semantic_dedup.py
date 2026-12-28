#!/usr/bin/env python3
"""2.0.1 去重回归：跨源同 URL 与「同一新闻话题」的语义判定。

    python3 tools/pocket/tests/test_digest_semantic_dedup.py

覆盖：
  - URL 规范化与跨批次去重（同一文章换了源前缀/跟踪参数/www 仍算推过）；
  - 同批选中条目里同 URL 的二次清理；
  - 语义判定只把高置信度、可核对的重复项交给状态；
  - 模型失败/配置关闭/低置信度都不丢条目；
  - 09:21 Kotaku → 10:21 ZeroHedge → 11:21 中文转述的真实回归样本。
"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
DIGEST = os.path.join(os.path.dirname(HERE), 'digest.py')

spec = importlib.util.spec_from_file_location('pocket_digest_semantic', DIGEST)
digest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(digest)


CFG = {
    'topics': [{'label': 'AI 工程', 'weight': 2, 'keywords': ['anthropic', 'claude']}],
    'source_weights': {'default': 1.0, 'media': 1.0, 'social': 0.8},
    'source_kinds': {},
    'source_kind_prefixes': {},
    'quotas': {'always_include': ['GitHub Trending']},
    'semantic_dedup': {
        'enabled': True,
        'window_hours': 72,
        'max_compare': 2,
        'max_output_tokens': 1600,
    },
}

KOTAKU_ID = ('hn:https://kotaku.com/anthropic-employee-says-that-claude-should-be-allowed-'
             'to-kill-in-some-circumstances-2001013934')
KOTAKU_URL = ('https://kotaku.com/anthropic-employee-says-that-claude-should-be-allowed-'
              'to-kill-in-some-circumstances-2001013934')
ZERO_ID = ('hn:https://www.zerohedge.com/ai/elite-do-not-need-be-human-anthropic-'
           'engineer-says-claude-should-be-allowed-kill-then-deletes')
ZERO_URL = ('https://www.zerohedge.com/ai/elite-do-not-need-be-human-anthropic-'
            'engineer-says-claude-should-be-allowed-kill-then-deletes')
AIHOT_ID = 'aihot:k4qazcy7pe3rk4irh25k4cvek'
HN_META_ID = 'hn:https://news.ycombinator.com/item?id=51080871'
TROJAN_ID = 'hn:https://twitter.com/addyosmani/status/2137276318526148657'


def hn(url: str, title: str, summary: str = '') -> dict:
    return {
        'id': f'hn:{url}',
        'title': title,
        'url': url,
        'source': 'Hacker News',
        'summary': summary,
        'publishedAt': '2026-12-28T09:00:00+08:00',
        'score': 19.0,
    }


def _fixtures() -> tuple[list[dict], list[dict]]:
    kotaku = hn(
        KOTAKU_URL,
        "Anthropic Employee: Claude 'Should Be Allowed to Kill in Some Circumstances'",
        'Article URL: https://kotaku.com/... Comments URL: https://news.ycombinator.com/item?id=51080089 '
        'Points: 19 # Comments: 4',
    )
    kotaku['aiSummary'] = {
        'tldr': ('Kotaku 的一篇报道标题称，一名 Anthropic 员工表示 Claude 在「某些情况下」'
                 '应当被允许「杀人」。目前只有标题和链接，缺少正文细节。'),
        'points': [], 'why': '',
    }
    zerohedge = hn(
        ZERO_URL,
        'Anthropic engineer argues Claude should have conditional lethal authority',
        'Article URL: https://www.zerohedge.com/... Comments URL: https://news.ycombinator.com/item?id=51079731 '
        'Points: 38 # Comments: 11',
    )
    chinese = {
        'id': AIHOT_ID,
        'title': 'Anthropic 工程师 Michael Graczyk 称 Claude 应在特定情况下被允许杀人，帖文随后删除',
        'url': ZERO_URL,
        'source': 'Hacker News：AI 热帖',
        'summary': ('Anthropic 强化学习工程师 Michael Graczyk 在 X 上发帖（后删除）称 Claude '
                    '应在某些情况下被允许杀人，理由同警察和士兵持枪。'),
        'publishedAt': '2026-12-28T09:40:00+08:00',
        'score': 19.0,
    }
    meta = {
        'id': HN_META_ID,
        'title': 'Anthropic trying to hide submissions on HN wrt kill authority for Claude',
        'url': 'https://news.ycombinator.com/item?id=51080871',
        'source': 'Hacker News',
        'summary': 'Already flagged: https://news.ycombinator.com/item?id=51079241 ...',
        'publishedAt': '2026-12-28T09:50:00+08:00',
        'score': 19.0,
    }
    trojan = hn(
        'https://twitter.com/addyosmani/status/2137276318526148657',
        'Anthropic engineer confirms putting a trojan in Claude Desktop',
        'Article URL: https://twitter.com/... Points: 36 # Comments: 7',
    )
    return [kotaku], [zerohedge, chinese, meta, trojan]


class FakeChannel:
    def __init__(self, answer: str | None = None, error: Exception | None = None):
        self.answer = answer
        self.error = error
        self.calls = 0
        self.system = ''
        self.user_text = ''

    def complete(self, system: str, messages: list[dict], max_output_tokens: int | None = None) -> dict:
        self.calls += 1
        self.system = system
        blocks = messages[0].get('content') if messages else None
        if isinstance(blocks, list):
            self.user_text = ''.join(str(b.get('text') or '') for b in blocks if isinstance(b, dict))
        else:
            self.user_text = str(blocks or '')
        if self.error is not None:
            raise self.error
        return {'text': self.answer or '{"duplicates": []}'}


def duplicate_answer(*rows: tuple[str, str, str]) -> str:
    return json.dumps({'duplicates': [
        {'id': cid, 'same_as': ref, 'confidence': conf, 'reason': '同一事件'}
        for cid, ref, conf in rows
    ]}, ensure_ascii=False)


class CanonicalUrlTest(unittest.TestCase):
    def test_tracking_fragment_trailing_slash_and_www_do_not_create_new_urls(self) -> None:
        a = digest.canonical_url(
            'https://www.ZeroHedge.com/ai/story/?utm_source=hn&utm_medium=rss#comments')
        b = digest.canonical_url('https://zerohedge.com/ai/story')
        self.assertEqual(a, b)

    def test_query_order_is_ignored_but_meaningful_query_is_kept(self) -> None:
        a = digest.canonical_url('https://example.com/p?a=1&b=2&utm_campaign=x')
        b = digest.canonical_url('https://example.com/p?b=2&a=1')
        self.assertEqual(a, b)
        self.assertNotEqual(a, digest.canonical_url('https://example.com/p?a=1&b=3'))

    def test_non_http_urls_are_not_used_for_dedup(self) -> None:
        self.assertEqual(digest.canonical_url('javascript:void(0)'), '')
        self.assertEqual(digest.canonical_url(''), '')


class UrlSeenTest(unittest.TestCase):
    def test_same_url_under_another_source_prefix_is_dropped(self) -> None:
        _, candidates = _fixtures()
        chinese = next(it for it in candidates if it['id'] == AIHOT_ID)
        history = [dict(chinese, id='hn:' + ZERO_URL, source='Hacker News')]
        kept, hits = digest.filter_seen_urls([chinese], history, CFG)
        self.assertEqual(kept, [])
        self.assertEqual(len(hits), 1)
        self.assertEqual(hits[0]['id'], AIHOT_ID)

    def test_always_include_source_is_never_removed_by_url_seen(self) -> None:
        item = {
            'id': 'gh-trending:someone/tool', 'title': 'someone/tool', 'source': 'GitHub Trending',
            'url': 'https://github.com/someone/tool', 'score': 10,
        }
        history = [dict(item, id='gh-trending:old')]
        kept, hits = digest.filter_seen_urls([item], history, CFG)
        self.assertEqual([it['id'] for it in kept], [item['id']])
        self.assertEqual(hits, [])

    def test_state_seen_id_is_left_to_pick_fresh_and_not_logged_as_a_url_hit(self) -> None:
        _, candidates = _fixtures()
        zerohedge = candidates[0]
        state = {ZERO_ID: '2026-12-28T10:21:36+08:00'}
        kept, hits = digest.filter_seen_urls([zerohedge], [zerohedge], CFG, state=state)
        self.assertEqual([it['id'] for it in kept], [ZERO_ID])
        self.assertEqual(hits, [])

    def test_selected_url_duplicates_keep_the_highest_ranked_item(self) -> None:
        a = dict(hn('https://example.com/x', 'A', '') , id='a', score=8.0, rank=0.8)
        b = dict(hn('https://example.com/x?utm_source=feed', 'B', ''), id='b', score=9.0, rank=0.9)
        kept, drops = digest.dedup_selected_urls([a, b], CFG)
        self.assertEqual([it['id'] for it in kept], ['b'])
        self.assertEqual([it['id'] for it in drops], ['a'])


class SemanticGroupsTest(unittest.TestCase):
    def test_a_rewritten_headline_is_sent_to_the_judge_with_the_old_item(self) -> None:
        history, candidates = _fixtures()
        zerohedge = candidates[0]
        groups = digest.build_semantic_dedup_groups([zerohedge], history, CFG)
        self.assertEqual(len(groups), 1)
        refs = [ref['item']['id'] for ref in groups[0]['compare']]
        self.assertIn(KOTAKU_ID, refs)

    def test_a_different_claim_from_the_same_person_can_still_be_compared(self) -> None:
        history, candidates = _fixtures()
        trojan = candidates[3]
        groups = digest.build_semantic_dedup_groups([trojan], history, CFG)
        refs = [ref['item']['id'] for ref in groups[0]['compare']] if groups else []
        self.assertIn(KOTAKU_ID, refs)

    def test_always_include_items_do_not_take_part_in_semantic_dedup(self) -> None:
        history, _ = _fixtures()
        gh = {
            'id': 'gh-trending:someone/tool', 'title': 'someone/tool', 'source': 'GitHub Trending',
            'url': 'https://github.com/someone/tool', 'score': 10,
        }
        self.assertEqual(digest.build_semantic_dedup_groups([gh], history, CFG), [])


class SemanticDropTest(unittest.TestCase):
    def test_high_confidence_duplicates_are_dropped_and_unrelated_kept(self) -> None:
        history, candidates = _fixtures()
        answer = duplicate_answer(
            (ZERO_ID, KOTAKU_ID, 'high'),
            (AIHOT_ID, KOTAKU_ID, 'high'),
            (HN_META_ID, KOTAKU_ID, 'high'),
        )
        channel = FakeChannel(answer)
        drops, stats = digest.semantic_duplicate_drops(
            candidates, CFG, history=history, channel=channel)
        self.assertEqual(channel.calls, 1)
        self.assertEqual({it['id'] for it in drops}, {ZERO_ID, AIHOT_ID, HN_META_ID})
        self.assertNotIn(TROJAN_ID, {it['id'] for it in drops})
        self.assertEqual(stats['dropped'], 3)

    def test_low_or_medium_confidence_is_never_dropped(self) -> None:
        _, candidates = _fixtures()
        answer = duplicate_answer((ZERO_ID, KOTAKU_ID, 'medium'),
                                  (AIHOT_ID, KOTAKU_ID, 'low'))
        drops, stats = digest.semantic_duplicate_drops(
            candidates, CFG, history=_fixtures()[0], channel=FakeChannel(answer))
        self.assertEqual(drops, [])
        self.assertEqual(stats['dropped'], 0)

    def test_invalid_same_as_is_ignored(self) -> None:
        _, candidates = _fixtures()
        answer = duplicate_answer((ZERO_ID, 'made-up-ref', 'high'))
        drops, _ = digest.semantic_duplicate_drops(
            candidates, CFG, history=_fixtures()[0], channel=FakeChannel(answer))
        self.assertEqual(drops, [])

    def test_judge_failure_keeps_the_batch(self) -> None:
        history, candidates = _fixtures()
        channel = FakeChannel(error=digest.SummaryError('gw 网关不可用'))
        drops, stats = digest.semantic_duplicate_drops(
            candidates, CFG, history=history, channel=channel)
        self.assertEqual(drops, [])
        self.assertEqual(stats['dropped'], 0)
        self.assertFalse(stats['ok'])

    def test_disabled_config_does_not_call_the_model(self) -> None:
        history, candidates = _fixtures()
        cfg = json.loads(json.dumps(CFG))
        cfg['semantic_dedup']['enabled'] = False
        channel = FakeChannel(duplicate_answer((ZERO_ID, KOTAKU_ID, 'high')))
        drops, _ = digest.semantic_duplicate_drops(candidates, cfg, history=history, channel=channel)
        self.assertEqual(drops, [])
        self.assertEqual(channel.calls, 0)

    def test_no_candidate_pairs_does_not_call_the_model(self) -> None:
        item = {
            'id': 'hn:https://example.com/unique', 'title': 'Completely unrelated item about knitting',
            'url': 'https://example.com/unique', 'source': 'Hacker News', 'score': 1,
        }
        channel = FakeChannel(duplicate_answer((item['id'], KOTAKU_ID, 'high')))
        drops, stats = digest.semantic_duplicate_drops(
            [item], CFG, history=_fixtures()[0], channel=channel)
        self.assertEqual(drops, [])
        self.assertEqual(channel.calls, 0)
        self.assertEqual(stats['candidates'], 0)

    def test_within_batch_duplicate_keeps_the_earlier_item(self) -> None:
        a = dict(hn('https://a.example/story', 'Anthropic employee says Claude should be allowed to kill', ''),
                 id='a', score=10.0, rank=0.9)
        b = dict(hn('https://b.example/story', 'Anthropic employee says Claude should be allowed to kill',
                    ''), id='b', score=9.0, rank=0.8)
        answer = duplicate_answer(('b', 'a', 'high'))
        drops, _ = digest.semantic_duplicate_drops([a, b], CFG, history=[], channel=FakeChannel(answer))
        self.assertEqual([it['id'] for it in drops], ['b'])


if __name__ == '__main__':
    sys.exit(unittest.main(verbosity=2))
