#!/usr/bin/env python3
"""消息链接下钻回归：X 帖子（串推/引用）与知乎热榜/知乎日报不再只剩一个 URL。"""

from __future__ import annotations

import importlib.util
import json
import os
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
DIGEST = os.path.join(os.path.dirname(HERE), 'digest.py')

spec = importlib.util.spec_from_file_location('pocket_digest_links', DIGEST)
digest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(digest)


class LinkResolutionTest(unittest.TestCase):
    def setUp(self) -> None:
        digest._X_CACHE.clear()
        digest._ZHIHU_HOT_CACHE = None

    def test_x_status_expands_thread_quote_and_media(self) -> None:
        calls: list[str] = []

        def fake_fetch(url: str, timeout: int = 15) -> bytes | None:
            calls.append(url)
            if url.endswith('/status/2'):
                return json.dumps({'code': 200, 'tweet': {
                    'id': '2', 'text': '串推开头：为什么这次评测值得看。',
                    'author': {'name': 'Arena.ai', 'screen_name': 'arena'},
                    'created_at': 'Tue Dec 22 03:00:00 +0000 2026',
                }}).encode()
            if url.endswith('/status/3'):
                return json.dumps({'code': 200, 'tweet': {
                    'id': '3', 'text': '第二条：Kimi K3.2 Flash 得分 1245。',
                    'author': {'name': 'Arena.ai', 'screen_name': 'arena'},
                    'created_at': 'Tue Dec 22 05:05:32 +0000 2026',
                    'replying_to_status': '2',
                    'likes': 1959, 'retweets': 138, 'replies': 93,
                    'media': {'all': [{'type': 'photo', 'altText': '榜单截图'}]},
                    'quote': {'id': '4', 'url': 'https://x.com/arena/status/4',
                              'text': 'https://x.com/arena/status/4'},
                }}).encode()
            if url.endswith('/status/4'):
                return json.dumps({'code': 200, 'tweet': {
                    'id': '4', 'text': '引用帖补充：新模型在 WebDev 榜领先 +70 分。',
                    'author': {'name': 'Arena.ai', 'screen_name': 'arena'},
                    'created_at': 'Tue Dec 22 04:00:00 +0000 2026',
                }}).encode()
            return None

        with mock.patch.object(digest, 'fetch', side_effect=fake_fetch):
            text = digest.fetch_article('https://x.com/arena/status/3', timeout=1)
        self.assertIsNotNone(text)
        assert text is not None
        self.assertIn('串推开头', text)
        self.assertIn('Kimi K3.2 Flash 得分 1245', text)
        self.assertIn('引用帖补充：新模型在 WebDev 榜领先 +70 分', text)
        self.assertIn('榜单截图', text)
        self.assertIn('赞 1959', text)
        self.assertLess(text.index('串推开头'), text.index('第二条：'))
        self.assertLess(text.index('第二条：'), text.index('引用帖补充'))
        self.assertTrue(any('api.fxtwitter.com/status/2' in url for url in calls))

    def test_x_status_uses_vx_twitter_fallback(self) -> None:
        def fake_fetch(url: str, timeout: int = 15) -> bytes | None:
            if 'fxtwitter' in url:
                return None
            return json.dumps({
                'text': 'fallback 正文', 'user_name': 'Author', 'user_screen_name': 'author',
                'likes': 7,
            }).encode()

        with mock.patch.object(digest, 'fetch', side_effect=fake_fetch):
            text = digest.fetch_article('https://x.com/author/status/9', timeout=1)
        self.assertIsNotNone(text)
        assert text is not None
        self.assertIn('fallback 正文', text)
        self.assertIn('@author', text)

    def test_x_failure_degrades_without_generic_html_fetch(self) -> None:
        with mock.patch.object(digest, 'fetch', return_value=None) as fetch:
            self.assertIsNone(digest.fetch_article('https://x.com/author/status/10', timeout=1))
        self.assertEqual(fetch.call_count, 2, '只试 fxtwitter + vxtwitter，不抓 x.com 壳页')

    def test_zhihu_question_uses_hot_api_excerpt_and_answer_count(self) -> None:
        hot = {'data': [{
            'detail_text': '1234 万热度',
            'target': {
                'title': '美国众议院通过芯片出口管制法案，影响几何？',
                'excerpt': '法案以 331 票赞成通过，要求限制先进芯片和制造设备出口。',
                'answer_count': 42,
                'url': 'https://www.zhihu.com/question/2118582122642401017',
            },
        }]}

        with mock.patch.object(digest, 'fetch', return_value=json.dumps(hot).encode()):
            text = digest.fetch_article('https://www.zhihu.com/question/2118582122642401017', timeout=1)
        self.assertIsNotNone(text)
        assert text is not None
        self.assertIn('美国众议院通过芯片出口管制法案', text)
        self.assertIn('331 票赞成通过', text)
        self.assertIn('42 个回答', text)
        self.assertIn('1234 万热度', text)

    def test_zhihu_question_not_in_hot_list_returns_none(self) -> None:
        with mock.patch.object(digest, 'fetch', return_value=json.dumps({'data': []}).encode()):
            self.assertIsNone(digest.fetch_article('https://www.zhihu.com/question/1', timeout=1))

    def test_zhihu_daily_fetches_story_body(self) -> None:
        story = {
            'title': '为什么人与人长相不同，动物却都长得一样？',
            'body': '<div><p>这是一段知乎日报正文，第一句介绍动物面孔差异。</p>'
                    '<p>第二段给出演化生物学解释，并引用研究数据。</p></div>',
        }
        with mock.patch.object(digest, 'fetch', return_value=json.dumps(story).encode()):
            text = digest.fetch_article('https://daily.zhihu.com/story/9794878', timeout=1)
        self.assertIsNotNone(text)
        assert text is not None
        self.assertIn('知乎日报：为什么人与人长相不同', text)
        self.assertIn('这是一段知乎日报正文', text)
        self.assertIn('演化生物学解释', text)
        self.assertNotIn('<p>', text)


if __name__ == '__main__':
    unittest.main()
