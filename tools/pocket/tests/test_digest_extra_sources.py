#!/usr/bin/env python3
"""第八批（2026-12-12）的回归测试：新内容源 + 内容驱动的推送节奏。

    python3 tools/pocket/tests/test_digest_extra_sources.py

覆盖：
  GitHub Trending 解析：仓库名/链接/今日 star/描述，页面结构坏掉时少推不报错
  RSS/Atom 解析：Product Hunt（Atom）与 Hacker News（RSS 2.0）都能出条目，
                RFC 822 的 pubDate 归一成 ISO（否则新鲜度恒 0）
  推送节奏：高分立即发 / 攒够 3 条发 / 距上次 ≥4h 发 / 其余 hold
  pending：旧的没发条目与本轮合并、同 id 以本轮为准、按 rank 截断
"""

from __future__ import annotations

import importlib.util
import os
import unittest
from unittest import mock
from datetime import datetime, timedelta, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
DIGEST = os.path.join(os.path.dirname(HERE), 'digest.py')
spec = importlib.util.spec_from_file_location('pocket_digest_extra', DIGEST)
digest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(digest)

CFG = digest.load_config()
TZ = timezone(timedelta(hours=8))
AT = datetime(2026, 12, 12, 12, 0, tzinfo=TZ)

GH_PAGE = '''
<article class="Box-row">
  <div class="float-right d-flex"><a href="/sponsors/someone">Sponsor</a></div>
  <h2 class="h3 lh-condensed"><a href="/acme/agent-kit">acme / agent-kit</a></h2>
  <p class="col-9 color-fg-muted my-1 tmp-pr-4">
    A tiny agent toolkit for coding agents and MCP tools.
  </p>
  <span class="d-inline-block ml-0 mr-3"> 1,234 stars today</span>
</article>
'''

PH_FEED = b'''<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry>
    <id>tag:producthunt,2026:Post/1</id>
    <published>2026-12-11T23:10:11-08:00</published>
    <link rel="alternate" type="text/html" href="https://www.producthunt.com/products/agent-desk"/>
    <title>Agent Desk</title>
    <content type="html">&lt;p&gt;Private AI agent workspace&lt;/p&gt;</content>
  </entry>
</feed>
'''

HN_FEED = b'''<?xml version="1.0"?>
<rss version="2.0"><channel>
  <item>
    <title>Show HN: an open source agent runner</title>
    <link>https://news.ycombinator.com/item?id=1</link>
    <pubDate>Fri, 12 Dec 2026 01:02:03 +0000</pubDate>
    <description>&lt;p&gt;A CLI that runs coding agents&lt;/p&gt;</description>
  </item>
</channel></rss>
'''


class ExtraSourcesTest(unittest.TestCase):
    def test_github_trending_parses_repo_and_stars(self):
        items = digest._parse_github_trending(GH_PAGE, CFG, AT)
        self.assertEqual(len(items), 1)
        item = items[0]
        self.assertEqual(item['title'], 'acme/agent-kit')
        self.assertEqual(item['url'], 'https://github.com/acme/agent-kit')
        self.assertEqual(item['source'], 'GitHub Trending')
        self.assertIn('今日 +1,234 stars', item['summary'])
        self.assertIn('DSH / agent 基建', item['tags'])

    def test_github_trending_survives_broken_markup(self):
        self.assertEqual(digest._parse_github_trending('<html>nope</html>', CFG, AT), [])

    def test_atom_feed_published_normalised_to_iso(self):
        items = digest._parse_feed(PH_FEED, 'Product Hunt', 'producthunt', CFG, AT)
        self.assertEqual(len(items), 1)
        item = items[0]
        self.assertEqual(item['title'], 'Agent Desk')
        self.assertEqual(item['url'], 'https://www.producthunt.com/products/agent-desk')
        self.assertTrue(item['publishedAt'].startswith('2026-12-11T23:10:11-08:00'))
        self.assertIsNotNone(digest.age_hours(item, AT))

    def test_rss_feed_published_normalised_to_iso(self):
        items = digest._parse_feed(HN_FEED, 'Hacker News', 'hn', CFG, AT)
        self.assertEqual(len(items), 1)
        item = items[0]
        self.assertEqual(item['source'], 'Hacker News')
        self.assertEqual(item['publishedAt'], '2026-12-12T01:02:03+00:00')
        self.assertIsNotNone(digest.age_hours(item, AT))

    def test_decision_high_score_publishes_at_once(self):
        ok, why = digest.publish_decision([{'score': 9.0}], {}, AT)
        self.assertTrue(ok, why)

    def test_decision_three_items_publish(self):
        ok, why = digest.publish_decision([{'score': 1.0}] * 3, {}, AT)
        self.assertTrue(ok, why)

    def test_decision_single_item_holds_inside_gap(self):
        state = {'last_publish': (AT - timedelta(hours=1)).isoformat()}
        ok, why = digest.publish_decision([{'score': 1.0}], state, AT)
        self.assertFalse(ok, why)
        self.assertIn('再等一等', why)

    def test_decision_single_item_publishes_after_gap(self):
        state = {'last_publish': (AT - timedelta(hours=5)).isoformat()}
        ok, why = digest.publish_decision([{'score': 1.0}], state, AT)
        self.assertTrue(ok, why)

    def test_merge_pending_prefers_fresh_and_caps(self):
        old = [{'id': 'a', 'rank': 0.1}, {'id': 'b', 'rank': 0.2}]
        fresh = [{'id': 'b', 'rank': 0.9}, {'id': 'c', 'rank': 0.5}]
        merged = digest.merge_pending(old, fresh, 2)
        self.assertEqual([it['id'] for it in merged], ['b', 'c'])
        self.assertEqual(merged[0]['rank'], 0.9)

    def test_config_feed_gets_a_base_score_and_default_topic(self):
        raw = b'''<?xml version="1.0"?><rss version="2.0"><channel>
          <item><title>Quarterly product update</title>
          <link>https://example.com/post</link>
          <pubDate>Fri, 12 Dec 2026 01:02:03 +0000</pubDate>
          <description>Nothing keyword-worthy here.</description></item>
        </channel></rss>'''
        cfg = dict(CFG)
        cfg['feeds'] = [{'name': 'Example Feed', 'url': 'https://example.com/feed', 'base': 6, 'topic': '产品与新发布'}]
        with mock.patch.object(digest, 'fetch', return_value=raw):
            items = digest.from_config_feeds(cfg)
        self.assertEqual(len(items), 1)
        self.assertGreaterEqual(items[0]['score'], 6)
        self.assertEqual(items[0]['tags'], ['产品与新发布'])
        self.assertEqual(items[0]['source'], 'Example Feed')

    def test_slim_item_drops_private_fields(self):
        item = {'id': 'x', '_text': 'secret', 'title': 't'}
        self.assertNotIn('_text', digest.slim_item(item))

    def test_ambient_sources_do_not_trigger_the_breaking_rule(self):
        # 榜单类源分数天然高，不能因此每小时发一次。
        state = {'last_publish': (AT - timedelta(hours=1)).isoformat()}
        items = [{'source': 'GitHub Trending', 'score': 51.0}]
        ok, why = digest.publish_decision(items, state, AT)
        self.assertFalse(ok, why)
        items = [{'source': 'Hacker News', 'score': 44.0}]
        ok, why = digest.publish_decision(items, state, AT)
        self.assertFalse(ok, why)

    def test_hard_source_cap_applies_to_the_second_round_too(self):
        ranked = [{'id': f'ph{i}', 'title': f'ph{i}', 'source': 'Product Hunt',
                   'rank': 10.0 - i, 'score': 5.0, 'tags': []} for i in range(6)]
        ranked += [{'id': f'm{i}', 'title': f'm{i}', 'source': f'媒体{i}',
                    'rank': 5.0 - i / 10, 'score': 4.0, 'tags': []} for i in range(8)]
        cfg = {'quotas': {'max_items': 12, 'news': 12, 'arxiv': 0,
                          'per_source_max': 2, 'per_topic_max': 100,
                          'hard_source_max': {'Product Hunt': 3}}}
        picked, _ = digest.select_by_quota(ranked, cfg)
        self.assertEqual(sum(1 for it in picked if it['source'] == 'Product Hunt'), 3)


if __name__ == '__main__':
    unittest.main()
