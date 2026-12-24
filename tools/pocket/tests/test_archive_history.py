#!/usr/bin/env python3
"""历史归档与回填脚本的离线测试（不连 COS、不调模型）。

    python3 tools/pocket/tests/test_archive_history.py
"""

from __future__ import annotations

import importlib.util
import json
import os
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
POCKET = os.path.dirname(HERE)


def load_module(name: str, filename: str):
    spec = importlib.util.spec_from_file_location(name, os.path.join(POCKET, filename))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


archive = load_module('pocket_archive_history', 'archive_history.py')
backfill = load_module('pocket_backfill_summary', 'backfill_summary.py')
digest = load_module('pocket_digest_for_backfill', 'digest.py')


class LocalFilesTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.base = self._tmp.name
        self.addCleanup(self._tmp.cleanup)

    def test_digest_and_history_batches_are_listed(self) -> None:
        os.makedirs(os.path.join(self.base, 'history'))
        for name in ('digest.json', 'history/index.json', 'history/20261210-0618.json', 'history/notes.txt'):
            path = os.path.join(self.base, 'history' if name.startswith('history') else '', os.path.basename(name))
            with open(path, 'w', encoding='utf-8') as handle:
                handle.write('{}')
        names = [rel for _, rel in archive.local_files(self.base)]
        self.assertEqual(names, ['digest.json', 'history/20261210-0618.json', 'history/index.json'])

    def test_an_empty_root_lists_nothing(self) -> None:
        self.assertEqual(archive.local_files(self.base), [])

    def test_a_corrupt_state_file_reads_as_empty(self) -> None:
        path = os.path.join(self.base, 'cos-archive.json')
        with open(path, 'w', encoding='utf-8') as handle:
            handle.write('{not json')
        previous = archive.STATE_FILE
        archive.STATE_FILE = path
        try:
            self.assertEqual(archive.load_state(), {})
        finally:
            archive.STATE_FILE = previous


class BackfillTest(unittest.TestCase):
    def test_batch_id_matches_the_writer(self) -> None:
        # write_history: YYYY-MM-DDTHH:MM → YYYYMMDD-HHMM
        self.assertEqual(backfill.batch_id_of('2026-12-10T06:18:20.551745+08:00'), '20261210-0618')
        self.assertEqual(backfill.batch_id_of('2026-12-10T06:18'), '20261210-0618')

    def test_refresh_link_targets_only_x_and_zhihu_links(self) -> None:
        self.assertTrue(backfill.is_link_item({'url': 'https://x.com/a/status/1'}, digest))
        self.assertTrue(backfill.is_link_item({'url': 'https://www.zhihu.com/question/2'}, digest))
        self.assertTrue(backfill.is_link_item({'url': 'https://daily.zhihu.com/story/3'}, digest))
        self.assertFalse(backfill.is_link_item({'url': 'https://example.com/post'}, digest))


class LanguageFixTest(unittest.TestCase):
    def test_an_english_summary_needs_a_rewrite_and_a_chinese_one_does_not(self) -> None:
        english = {'aiSummary': {'tldr': 'OpenAI releases GPT-6 with faster inference today.',
                                 'points': ['The model is faster than the previous one.'],
                                 'why': 'It matters because coding agents get cheaper.'}}
        self.assertTrue(backfill.needs_chinese_fix(english, digest))
        chinese = {'aiSummary': {'tldr': 'Claude Opus 4.5 发布，SWE-bench 得分 80.9%。',
                                 'points': ['Claude Opus 4.5 在 SWE-bench 上比上一代高 4.2 个百分点。'],
                                 'why': '编码 agent 的分数决定一次能托付多长的任务。'},
                   'aiDetail': {'sections': [{'h': '核心数据', 'p': '得分 80.9%，价格每百万 token 5 美元。'}]}}
        self.assertFalse(backfill.needs_chinese_fix(chinese, digest))

if __name__ == '__main__':
    sys.exit(unittest.main(verbosity=2))
