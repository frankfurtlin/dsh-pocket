#!/usr/bin/env python3
"""兴趣推送新消息源（2027-01-02）：RSS 1.0 解析、新 feeds/方向/源分档。"""

import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location(
    'pocket_digest_new_sources', os.path.join(os.path.dirname(HERE), 'digest.py'))
digest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(digest)

NEW_FEEDS = {
    '柳叶刀（The Lancet）': '医学与健康',
    'IEEE Spectrum：机器人': '机器人与具身智能',
    '量子位：机器人': '机器人与具身智能',
    '量子位：具身智能': '机器人与具身智能',
    '雪球：今日话题': 'A 股与资源品',
    '雪球：热帖': 'A 股与资源品',
    '东方财富：策略研报': 'A 股与资源品',
    '东方财富：券商晨报': 'A 股与资源品',
    '东方财富：黄金白银': '黄金白银',
    '东方财富：工业金属': '工业金属',
    '同花顺：7×24 快讯': 'A 股与资源品',
    '财联社：电报': 'A 股与资源品',
}

RSS1_FIXTURE = b'''<?xml version="1.0" encoding="UTF-8"?>
<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
         xmlns="http://purl.org/rss/1.0/"
         xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel rdf:about="https://www.thelancet.com/journals/lancet/issue/current">
    <title>The Lancet</title>
    <link>https://www.thelancet.com/journals/lancet/issue/current</link>
  </channel>
  <item rdf:about="https://www.thelancet.com/journals/lancet/article/PIIS0140-6736(26)00001-1">
    <title>[Article] Clinical trial of a cancer vaccine</title>
    <link>https://www.thelancet.com/journals/lancet/article/PIIS0140-6736(26)00001-1/fulltext</link>
    <description>Patients with cancer received the vaccine in a clinical trial.</description>
    <dc:date>2027-01-02</dc:date>
  </item>
</rdf:RDF>
'''

RSS2_HTML_TITLE = '''<?xml version="1.0"?>
<rss version="2.0"><channel>
  <item>
    <title><![CDATA[<b>黄金</b>、白银大涨]]></title>
    <link>https://example.com/gold</link>
    <pubDate>Sat, 02 Jan 2027 01:02:03 GMT</pubDate>
    <description>现货黄金白银上涨。</description>
  </item>
</channel></rss>
'''.encode('utf-8')


class NewSourcesTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cfg = digest.load_config()

    def test_rss1_rdf_feed_is_parsed(self):
        items = digest._parse_feed(RSS1_FIXTURE, '柳叶刀（The Lancet）',
                                   'feed:柳叶刀（The Lancet）', self.cfg)
        self.assertEqual(len(items), 1)
        item = items[0]
        self.assertEqual(item['source'], '柳叶刀（The Lancet）')
        self.assertIn('Clinical trial of a cancer vaccine', item['title'])
        self.assertTrue(item['url'].startswith('https://www.thelancet.com/'))
        self.assertEqual(item['publishedAt'], '2027-01-02T00:00:00+00:00')
        self.assertEqual(item['tags'][0], '医学与健康')

    def test_rss2_title_html_is_stripped(self):
        items = digest._parse_feed(RSS2_HTML_TITLE, '东方财富：黄金白银',
                                   'feed:东方财富：黄金白银', self.cfg)
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0]['title'], '黄金、白银大涨')
        self.assertEqual(items[0]['tags'][0], '黄金白银')

    def test_new_feeds_topics_and_kinds_are_configured(self):
        feeds = {f['name']: f for f in self.cfg['feeds']}
        labels = {t['label'] for t in self.cfg['topics']}
        for name, topic in NEW_FEEDS.items():
            self.assertIn(name, feeds, name)
            self.assertEqual(feeds[name]['topic'], topic, name)
            self.assertIn(topic, labels, name)
            self.assertIn(name, self.cfg['source_kinds'], name)
            self.assertTrue(feeds[name]['url'].isascii(), f'{name} URL 需要百分号编码')
        self.assertEqual(digest.source_kind('柳叶刀（The Lancet）', self.cfg), 'journal')
        self.assertEqual(digest.source_kind('东方财富：策略研报', self.cfg), 'research')
        self.assertEqual(digest.source_kind('雪球：热帖', self.cfg), 'social')
        self.assertAlmostEqual(digest.source_weight('柳叶刀（The Lancet）', self.cfg), 1.3)
        self.assertAlmostEqual(digest.source_weight('东方财富：策略研报', self.cfg), 1.1)
        self.assertAlmostEqual(digest.source_weight('雪球：热帖', self.cfg), 0.8)
        self.assertEqual(digest.section_for({'source': '柳叶刀（The Lancet）'}, self.cfg), '论文')
        self.assertEqual(digest.section_for({'source': '东方财富：策略研报'}, self.cfg), '市场')

    def test_new_topics_match_their_content(self):
        cases = [
            ('现货黄金白银大涨，白银涨超5%', '黄金白银'),
            ('铜价上涨带动电解铝走强，有色金属板块拉升', '工业金属'),
            ('人形机器人具身智能进展：机械臂与灵巧手', '机器人与具身智能'),
            ('柳叶刀发表癌症疫苗临床试验结果', '医学与健康'),
        ]
        for text, label in cases:
            score, tags = digest.score(text, self.cfg, title=text)
            self.assertGreater(score, 0, text)
            self.assertEqual(tags[0], label, text)
        # 单字「锡」会把「无锡」误判成工业金属，关键词表里不再收它。
        _, tags = digest.score('无锡发布新政', self.cfg, title='无锡发布新政')
        self.assertNotIn('工业金属', tags)

    def test_xueqiu_titles_summarize_with_short_fallback_and_keep_summary(self):
        feeds = {f['name']: f for f in self.cfg['feeds']}
        self.assertEqual(feeds['雪球：今日话题']['title_max'], 30)
        self.assertEqual(feeds['雪球：热帖']['title_max'], 30)
        self.assertIs(feeds['雪球：今日话题']['title_summary'], True)
        self.assertIs(feeds['雪球：热帖']['title_summary'], True)
        self.assertEqual(digest.title_summary_sources(self.cfg),
                         {'雪球：今日话题', '雪球：热帖'})

        title = ('我上个月说过27年开始，铝的做空逻辑，会被一一证伪。先看中东，再看印尼，'
                 '最后看国内。云南的十万吨产能没激起火花，那就看看今年国内实际产能。')
        raw = f'''<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel><item>
  <title>{title}</title>
  <link>https://xueqiu.com/1/2</link>
  <pubDate>Sat, 02 Jan 2027 01:02:03 GMT</pubDate>
  <description>来源：雪球App，作者：测试。{title} 完整的正文摘要，包含铝和产能的详细分析。</description>
</item></channel></rss>'''.encode('utf-8')

        items = digest._parse_feed(raw, '雪球：今日话题', 'feed:雪球：今日话题', self.cfg,
                                   title_max=30)
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0]['title'],
                         '我上个月说过27年开始，铝的做空逻辑，会被一一证伪。')
        self.assertLessEqual(len(items[0]['title']), 30)
        self.assertIn('完整的正文摘要', items[0]['summary'])
        self.assertIn('先看中东', items[0]['_text'], '正文仍在摘要/打分文本里，不因标题缩短丢失')

    def test_shorten_title_prefers_sentence_then_clause_then_hard_cut(self):
        self.assertEqual(digest.shorten_title('2026总结与2027展望', 30), '2026总结与2027展望')
        self.assertEqual(
            digest.shorten_title('第一句话很重要。第二句话被截掉，还有第三句话。', 12),
            '第一句话很重要。',
        )
        clause = digest.shorten_title('$中远海控(SH601919)$不太理解伊方战略，去年上半年我就一直强调，不要相信任何屁话。', 30)
        self.assertLessEqual(len(clause), 30)
        self.assertTrue(clause.endswith('…'))
        self.assertIn('不太理解伊方战略', clause)
        hard = digest.shorten_title('一' * 80, 30)
        self.assertEqual(len(hard), 30)
        self.assertTrue(hard.endswith('…'))
        self.assertEqual(digest.shorten_title('一' * 80, 0), '一' * 80)

    def test_new_default_feeds_survive_source_overrides(self):
        cfg = digest.apply_source_overrides(digest.load_config(), {
            'disabled': ['雪球：热帖'],
            'feeds': [],
        })
        names = [f['name'] for f in cfg['feeds']]
        self.assertNotIn('雪球：热帖', names)
        self.assertIn('雪球：今日话题', names)
        self.assertIn('柳叶刀（The Lancet）', names)
        self.assertEqual(cfg['source_kinds']['柳叶刀（The Lancet）'], 'journal')
        self.assertEqual(cfg['source_kinds']['东方财富：策略研报'], 'research')


if __name__ == '__main__':
    unittest.main()
