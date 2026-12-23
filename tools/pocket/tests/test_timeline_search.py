#!/usr/bin/env python3
"""消息时间线 / 搜索：只按游标读需要的批次、不重复、能翻完；搜索覆盖摘要字段。"""
import importlib.util
import json
import os
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location('pocket_log_server', os.path.join(os.path.dirname(HERE), 'log_server.py'))
server = importlib.util.module_from_spec(spec)
spec.loader.exec_module(server)


class TimelineSearchTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = os.path.join(self.tmp.name, 'abc')
        history = os.path.join(self.root, 'history')
        os.makedirs(history)
        at3, at2, at1 = '2026-12-17T22:00:00+08:00', '2026-12-17T21:00:00+08:00', '2026-12-17T20:00:00+08:00'
        item = lambda i, title, text='': {
            'id': i, 'title': title, 'summary': text, 'source': 'X', 'url': f'https://example.com/{i}',
            'publishedAt': at1, 'tags': ['AI'], 'tier': 'P2', 'rank': 0.5, 'score': 10,
            'aiSummary': {'tldr': f'中文摘要 {i}', 'points': [f'要点 {i}'], 'why': '为什么'},
        }
        self._write(os.path.join(self.root, 'digest.json'), {'generatedAt': at3, 'items': [
            item('c1', '最新一条 alpha'), item('c2', '最新二条'),
        ]})
        index = {'batches': [
            {'id': 'b3', 'at': at3},
            {'id': 'b2', 'at': at2},
            {'id': 'b1', 'at': at1},
        ]}
        self._write(os.path.join(history, 'index.json'), index)
        # b3 是当前批次的同一份，应跳过
        self._write(os.path.join(history, 'b3.json'), {'items': [item('c1', '重复')]})
        self._write(os.path.join(history, 'b2.json'), {'items': [item('b2', '较早 alpha'), item('b2b', '较早二')]})
        self._write(os.path.join(history, 'b1.json'), {'items': [item('b1', '最老 beta')]})
        self.old_root = server.PUBLISH_ROOT
        server.PUBLISH_ROOT = self.tmp.name

    def tearDown(self):
        server.PUBLISH_ROOT = self.old_root
        self.tmp.cleanup()

    @staticmethod
    def _write(path, payload):
        with open(path, 'w', encoding='utf-8') as handle:
            json.dump(payload, handle, ensure_ascii=False)

    def test_pages_cover_all_items_once(self):
        seen = []
        cursor = None
        pages = 0
        while True:
            page = server._timeline_payload('abc', cursor, 2)
            pages += 1
            self.assertIsNotNone(page)
            seen.extend(item['id'] for item in page['items'])
            cursor = page['nextCursor']
            if not page['hasMore']:
                break
            self.assertIsNotNone(cursor)
            self.assertLess(pages, 10)
        self.assertEqual(seen, ['c1', 'c2', 'b2', 'b2b', 'b1'])
        self.assertEqual(len(seen), len(set(seen)))
        page = server._timeline_payload('abc', None, 2)
        self.assertEqual(page['items'][0]['feedAt'], '2026-12-17T22:00:00+08:00')

    def test_timeline_filters_one_calendar_day(self):
        history = os.path.join(self.root, 'history')
        index_path = os.path.join(history, 'index.json')
        with open(index_path, encoding='utf-8') as handle:
            index = json.load(handle)
        index['batches'].append({'id': 'b0', 'at': '2026-12-16T23:30:00+08:00'})
        self._write(index_path, index)
        self._write(os.path.join(history, 'b0.json'), {'items': [{'id': 'b0', 'title': '昨天'}]})

        page = server._timeline_payload('abc', None, 10, '2026-12-17')
        self.assertEqual([item['id'] for item in page['items']], ['c1', 'c2', 'b2', 'b2b', 'b1'])
        page = server._timeline_payload('abc', None, 10, '2026-12-16')
        self.assertEqual([item['id'] for item in page['items']], ['b0'])
        empty = server._timeline_payload('abc', None, 10, '2026-12-18')
        self.assertEqual(empty['items'], [])
        self.assertFalse(empty['hasMore'])
        with self.assertRaises(ValueError):
            server._timeline_payload('abc', None, 10, 'not-a-day')

    def test_filtered_timeline_paginates_with_its_own_cursor(self):
        history = os.path.join(self.root, 'history')
        index_path = os.path.join(history, 'index.json')
        with open(index_path, encoding='utf-8') as handle:
            index = json.load(handle)
        index['batches'].append({'id': 'b0', 'at': '2026-12-16T23:30:00+08:00'})
        self._write(index_path, index)
        self._write(os.path.join(history, 'b0.json'), {'items': [{'id': 'b0'}]})

        seen, cursor, pages = [], None, 0
        while True:
            page = server._timeline_payload('abc', cursor, 2, '2026-12-17')
            pages += 1
            seen.extend(item['id'] for item in page['items'])
            cursor = page['nextCursor']
            if not page['hasMore']:
                break
            self.assertIsNotNone(cursor)
            self.assertLess(pages, 10)
        self.assertEqual(seen, ['c1', 'c2', 'b2', 'b2b', 'b1'])
        self.assertNotIn('b0', seen)

    def test_search_uses_ai_summary_and_paginates(self):
        first = server._search_payload('abc', '中文摘要', 0, 1)
        self.assertTrue(first['hasMore'])
        self.assertEqual(len(first['items']), 1)
        second = server._search_payload('abc', '中文摘要', 1, 10)
        self.assertFalse(second['hasMore'])
        ids = [first['items'][0]['id']] + [item['id'] for item in second['items']]
        self.assertEqual(len(ids), len(set(ids)))
        self.assertGreaterEqual(len(ids), 3)
        alpha = server._search_payload('abc', 'alpha', 0, 10)
        self.assertEqual([item['id'] for item in alpha['items']], ['c1', 'b2'])
        self.assertEqual(server._search_payload('abc', '  ', 0, 10)['items'], [])

    def test_unknown_secret_and_bad_cursor(self):
        self.assertIsNone(server._timeline_payload('nope', None, 2))
        with self.assertRaises(ValueError):
            server._timeline_payload('abc', 'not-a-cursor', 2)


if __name__ == '__main__':
    unittest.main()
