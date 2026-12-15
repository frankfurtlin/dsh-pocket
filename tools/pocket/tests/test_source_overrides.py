#!/usr/bin/env python3
"""sources.json 覆盖：内置源关闭、自定义 feeds、预留位随源关闭而撤掉。"""
import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location('digest_overrides', os.path.join(os.path.dirname(HERE), 'digest.py'))
digest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(digest)


class OverrideTest(unittest.TestCase):
    def test_disabled_builtins_and_custom_feed(self):
        cfg = digest.load_config()
        out = digest.apply_source_overrides(cfg, {
            'disabled': ['AI HOT', 'GitHub Trending', '市场报告'],
            'feeds': [{'name': 'My Feed', 'url': 'https://example.com/rss', 'topic': 'AI 工程'}],
        })
        self.assertEqual(set(out['disabled_builtins']), {'AI HOT', 'GitHub Trending', '市场报告'})
        self.assertNotIn('GitHub Trending', out['quotas']['reserved'])
        self.assertNotIn('每日市场报告', out['quotas']['reserved'])
        self.assertIn('My Feed', [f['name'] for f in out['feeds']])
        self.assertEqual(out['source_kinds']['My Feed'], 'media')

    def test_disabling_a_default_feed_removes_it(self):
        cfg = digest.load_config()
        name = next(f['name'] for f in cfg['feeds'] if f.get('name'))
        out = digest.apply_source_overrides(cfg, {'disabled': [name], 'feeds': []})
        self.assertNotIn(name, [f['name'] for f in out['feeds']])


if __name__ == '__main__':
    unittest.main()
