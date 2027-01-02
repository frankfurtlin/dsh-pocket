#!/usr/bin/env python3
"""sources API 的安全校验：内网地址拒绝、非 RSS 抓取失败。"""
import importlib.util
import os
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location('pocket_log_server', os.path.join(os.path.dirname(HERE), 'log_server.py'))
server = importlib.util.module_from_spec(spec)
spec.loader.exec_module(server)


class _Response:
    def __init__(self, raw: bytes):
        self._raw = raw

    def read(self, *_args):
        return self._raw

    def __enter__(self):
        return self

    def __exit__(self, *_args):
        return False


RSS1_FEED = b'''<?xml version="1.0" encoding="UTF-8"?>
<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
         xmlns="http://purl.org/rss/1.0/"
         xmlns:dc="http://purl.org/dc/elements/1.1/">
  <item>
    <title>Clinical trial</title>
    <link>https://example.com/a</link>
    <dc:date>2027-01-02</dc:date>
  </item>
</rdf:RDF>
'''


class SourcesApiTest(unittest.TestCase):
    def test_private_and_non_http_urls_are_rejected(self):
        for url in ('http://127.0.0.1/x', 'http://10.0.0.1/x', 'http://192.168.1.1/x',
                    'ftp://example.com/x', 'not a url', ''):
            self.assertFalse(server._public_url(url), url)

    def test_bad_feed_body_is_rejected(self):
        self.assertIsNone(server._test_feed('data:text/plain,hello'))

    def test_rss1_rdf_feed_is_accepted(self):
        with mock.patch.object(server, 'urlopen', return_value=_Response(RSS1_FEED)):
            self.assertEqual(server._test_feed('https://example.com/rss1'), 1)


if __name__ == '__main__':
    unittest.main()
