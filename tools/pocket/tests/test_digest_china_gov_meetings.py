#!/usr/bin/env python3
"""中国高层会议来源（2026-12-30）的回归测试：解析、时间窗、深链、权重与全收。

    python3 tools/pocket/tests/test_digest_china_gov_meetings.py

覆盖：
  页面内联 `const MEETINGS = [...]` 解析 → 每场会议一条候选；只取最近
  gov_meetings_window_days 天的会议（全量台账 149 场，不截窗口会一次推爆）；
  url 带 #m=<id> 直达该场会议的档案；结构坏了 / 缺字段只少推不报错；
  source 配到 policy 档（1.8，高于 GitHub Trending 的 1.6）且进 always_include，
  同一页面 URL 的其他会议不会因 URL 去重（片段被 canonical_url 去掉）被合并掉。
"""

from __future__ import annotations

import importlib.util
import os
import unittest
from datetime import datetime, timedelta, timezone
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
DIGEST = os.path.join(os.path.dirname(HERE), 'digest.py')
spec = importlib.util.spec_from_file_location('pocket_digest_china_gov_meetings', DIGEST)
digest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(digest)

CFG = digest.load_config()
TZ = timezone(timedelta(hours=8))
AT = datetime(2026, 12, 30, 12, 0, tzinfo=TZ)
SOURCE = '中国高层会议'

PAGE = '''<!doctype html>
<script>
const META = { asOf: '2026-12-30' };
const MEETINGS = [
 {"id":"m20261224_mof","date":"2026-12-24","endDate":"2026-12-25","title":"2026年全国财政工作会议（部署2027年“更加积极有效”财政政策）","mech":"ministry","nature":"routine","said":"蓝佛安作工作报告，部署明年的财政政策。","shift":"正式落地2027年“更加积极有效”财政政策操作框架。"},
 {"id":"m20261101","date":"2026-11-01","title":"旧会议（窗口外）","said":"很早之前的会议。"}
];
const CHAINS = [];
</script>'''


class ChinaGovMeetingsTest(unittest.TestCase):
    def test_recent_meeting_becomes_item(self):
        items = digest._parse_china_gov_meetings(PAGE, CFG, AT)
        self.assertEqual(len(items), 1)
        item = items[0]
        self.assertEqual(item['id'], 'govmeet:m20261224_mof')
        self.assertEqual(item['source'], SOURCE)
        self.assertEqual(item['title'], '2026年全国财政工作会议（部署2027年“更加积极有效”财政政策）')
        self.assertEqual(item['url'],
                         'https://johnjohnjohnjohn.com/tools/china-gov-meetings/raw#m=m20261224_mof')
        self.assertEqual(item['publishedAt'], '2026-12-25T00:00:00+08:00')
        self.assertTrue(item['summary'].startswith('变化：'))
        self.assertIn('蓝佛安', item['summary'])
        self.assertIn('更加积极有效', item['summary'])
        self.assertGreater(item['score'], 0)
        self.assertTrue(item['tags'])

    def test_window_drops_old_meetings_and_is_configurable(self):
        self.assertEqual(digest._parse_china_gov_meetings(PAGE, CFG, AT), digest._parse_china_gov_meetings(PAGE, CFG, AT)[:1])
        self.assertEqual(digest._parse_china_gov_meetings(PAGE, CFG, AT + timedelta(days=10)), [])
        tight = dict(CFG)
        tight['gov_meetings_window_days'] = 1
        self.assertEqual(digest._parse_china_gov_meetings(PAGE, tight, AT), [])

    def test_missing_or_broken_page_is_empty(self):
        self.assertEqual(digest._parse_china_gov_meetings('<html>no data</html>', CFG, AT), [])
        self.assertEqual(digest._parse_china_gov_meetings('const MEETINGS = [{"id":"m1"', CFG, AT), [])

    def test_meeting_without_id_or_title_is_skipped(self):
        page = ('<script>const MEETINGS = ['
                '{"id":"","date":"2026-12-25","title":"没有 id","said":"x"},'
                '{"id":"m1","date":"2026-12-25","title":"","said":"x"},'
                '{"id":"m2","title":"没有日期","said":"x"}]</script>')
        self.assertEqual(digest._parse_china_gov_meetings(page, CFG, AT), [])

    def test_summary_without_shift_still_works(self):
        page = ('<script>const MEETINGS = [{"id":"m1","date":"2026-12-25",'
                '"title":"一场会议","said":"会议研究了若干事项。"}]</script>')
        items = digest._parse_china_gov_meetings(page, CFG, AT)
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0]['summary'], '会议研究了若干事项。')
        self.assertEqual(items[0]['publishedAt'], '2026-12-25T00:00:00+08:00')

    def test_duplicate_records_in_the_page_produce_one_item(self):
        page = ('<script>const MEETINGS = ['
                '{"id":"m1","date":"2026-12-25","mech":"politburo","title":"中共中央政治局会议（分析经济形势）","said":"甲"},'
                '{"id":"m1","date":"2026-12-25","mech":"politburo","title":"中共中央政治局会议（分析经济形势）","said":"甲"},'
                '{"id":"m2","date":"2026-12-25","mech":"politburo","title":"中共中央政治局会议（定调）","said":"乙"}'
                ']</script>')
        items = digest._parse_china_gov_meetings(page, CFG, AT)
        self.assertEqual([it['id'] for it in items], ['govmeet:m1'])

    def test_window_never_exceeds_the_state_dedupe_horizon(self):
        cfg = dict(CFG)
        cfg['gov_meetings_window_days'] = 30
        page = ('<script>const MEETINGS = ['
                '{"id":"old","date":"2026-12-15","title":"20 天前的会议","said":"x"},'
                '{"id":"new","date":"2026-12-19","title":"11 天前的会议","said":"y"}]</script>')
        items = digest._parse_china_gov_meetings(page, cfg, AT)
        # STATE_KEEP_DAYS=15 → 窗口最多 14 天；超了状态过期后同一场会会被再推一次
        self.assertEqual([it['id'] for it in items], ['govmeet:new'])

    def test_published_meeting_is_not_picked_again(self):
        items = digest._parse_china_gov_meetings(PAGE, CFG, AT)
        first = digest.pick_fresh(items, {}, CFG)
        self.assertEqual({it['id'] for it in first}, {'govmeet:m20261224_mof'})
        state = {it['id']: AT.isoformat() for it in first}
        self.assertEqual(digest.pick_fresh(items, state, CFG), [])

    def test_expired_state_cannot_revive_an_old_meeting(self):
        later = AT + timedelta(days=16)
        self.assertEqual(digest._parse_china_gov_meetings(PAGE, CFG, later), [])
        state = {'govmeet:m20261224_mof': AT.isoformat()}
        with mock.patch.object(digest, 'now', return_value=later):
            pruned = digest.prune_state(state)
        self.assertNotIn('govmeet:m20261224_mof', pruned)


    def test_from_page_fetches_the_raw_page(self):
        fetch = mock.Mock(return_value=PAGE.encode('utf-8'))
        with mock.patch.object(digest, 'fetch', fetch), \
                mock.patch.object(digest, 'now', return_value=AT):
            items = digest.from_china_gov_meetings(CFG)
        self.assertEqual(len(items), 1)
        self.assertEqual(fetch.call_args[0][0], digest.CHINA_GOV_MEETINGS_URL)

    def test_source_has_highest_weight_and_is_always_included(self):
        self.assertEqual(digest.source_kind(SOURCE, CFG), 'policy')
        self.assertGreater(digest.source_weight(SOURCE, CFG),
                           digest.source_weight('GitHub Trending', CFG))
        self.assertIn(SOURCE, digest.always_include_sources(CFG))

    def test_disabling_removes_source_from_always_include(self):
        out = digest.apply_source_overrides(digest.load_config(),
                                            {'disabled': [SOURCE], 'feeds': []})
        self.assertNotIn(SOURCE, out['quotas']['always_include'])

    def test_hash_deep_links_are_not_collapsed_by_url_dedupe(self):
        item = {'id': 'govmeet:m20261224_mof', 'source': SOURCE,
                'url': 'https://johnjohnjohnjohn.com/tools/china-gov-meetings/raw#m=m20261224_mof'}
        history = [{'id': 'other', 'source': '某媒体', 'title': '旧',
                    'url': 'https://johnjohnjohnjohn.com/tools/china-gov-meetings/raw'}]
        kept, hits = digest.filter_seen_urls([item], history, CFG, state={})
        self.assertEqual(kept, [item])
        self.assertEqual(hits, [])
        kept, drops = digest.dedup_selected_urls([
            dict(item, rank=0.9),
            dict(item, id='govmeet:m20261225', rank=0.8),
        ], CFG)
        self.assertEqual(len(kept), 2)
        self.assertEqual(drops, [])

    def test_zero_relevance_meeting_is_kept(self):
        item = {'id': 'govmeet:m20261224_mof', 'source': SOURCE, 'score': 0.0}
        kept, dropped = digest.drop_irrelevant([item], CFG)
        self.assertEqual(kept, [item])
        self.assertEqual(dropped, [])


if __name__ == '__main__':
    unittest.main()
