#!/usr/bin/env python3
"""sources API 的安全校验：内网地址拒绝、非 RSS 抓取失败。"""
import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location('pocket_log_server', os.path.join(os.path.dirname(HERE), 'log_server.py'))
server = importlib.util.module_from_spec(spec)
spec.loader.exec_module(server)


class SourcesApiTest(unittest.TestCase):
    def test_private_and_non_http_urls_are_rejected(self):
        for url in ('http://127.0.0.1/x', 'http://10.0.0.1/x', 'http://192.168.1.1/x',
                    'ftp://example.com/x', 'not a url', ''):
            self.assertFalse(server._public_url(url), url)

    def test_bad_feed_body_is_rejected(self):
        self.assertIsNone(server._test_feed('data:text/plain,hello'))


if __name__ == '__main__':
    unittest.main()
