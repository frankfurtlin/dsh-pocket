#!/usr/bin/env python3
"""AI 中文摘要（summary-v1）的回归测试（标准库 unittest，不联网、不调模型）。

    python3 tools/pocket/tests/test_digest_summary.py

覆盖：
  配置：默认值、逐项覆盖、坏值回退、enabled=false 整块关掉
  缓存键：title / 原文 / prompt_version 任一变化都换 key
  校验：3-5 条要点、空字段、坏类型；超 5 条截断
  生成：aiSummary 字段齐全（tldr/points/why/lang/model/at）、成功计数
  缓存：二次运行 0 次模型调用、prompt_version 变更后重新调用、7 天过期
  失败隔离：单条失败只缺该条 aiSummary，其它条目照常、统计 failed=1
  dry-run：完全不调用模型，只打印「将生成 n 条摘要，dry-run 跳过」
  通道：401 时刷新一次 cookie 再重试、连续 401 报错、错误信息不含 token
"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
DIGEST = os.path.join(os.path.dirname(HERE), 'digest.py')

spec = importlib.util.spec_from_file_location('pocket_digest_summary', DIGEST)
digest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(digest)

TZ = timezone(timedelta(hours=8))

SUMMARY = {
    'tldr': '字节发布 Seed Audio 1.5，单次生成时长提升至 6 分钟。',
    'points': [
        '单次生成时长从约 2 分钟提升到 6 分钟，支持更长的连续音频输出。',
        '新增视频模态参考，支持 30 多个语种的视频翻配。',
        '官方评测纯人声分轨可用率超过 96%，时间戳任务可用率超过 85%。',
    ],
    'why': '分轨与时间戳控制让生成音频能直接进入剪辑流水线。',
}

CFG = {'summary': {'enabled': True, 'prompt_version': 'summary-v1', 'max_items': 12, 'model': 'qwen4-max'}}


def item(item_id: str, title: str = '标题', body: str = '正文内容') -> dict:
    return {'id': item_id, 'title': title, 'summary': body, 'source': '媒体'}


class FakeChannel:
    """按正文查表返回摘要；没配的正文视为通道失败。"""

    def __init__(self, results: dict[str, dict] | None = None,
                 failing: set[str] | None = None, model: str = 'qwen4-max'):
        self.results = results or {}
        self.failing = failing or set()
        self.model = model
        self.calls: list[tuple[str, dict]] = []

    def call(self, method: str, args: dict):
        self.calls.append((method, args))
        if method == 'limits':
            return {'available': True, 'model': self.model, 'summary': {'promptVersion': 'summary-v1'}}
        text = args['texts'][0]
        if text in self.failing:
            raise digest.SummaryError('summarize 失败：pocket-translate/model-failed boom')
        return [self.results.get(text)]

    def summarize_calls(self) -> int:
        return sum(1 for method, _ in self.calls if method == 'summarize')


def capture_stderr(fn, *args, **kwargs):
    buffer = io.StringIO()
    with contextlib.redirect_stderr(buffer):
        result = fn(*args, **kwargs)
    return result, buffer.getvalue()


class SummaryTestCase(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.patches = [
            mock.patch.object(digest, 'STATE_DIR', self.tmp.name),
            mock.patch.object(digest, 'SUMMARY_CACHE_FILE', os.path.join(self.tmp.name, 'summary.json')),
        ]
        for patcher in self.patches:
            patcher.start()
            self.addCleanup(patcher.stop)


class ConfigTest(SummaryTestCase):
    def test_defaults_and_overrides(self) -> None:
        self.assertEqual(digest.summary_config({}), {
            'enabled': True, 'prompt_version': 'summary-v2', 'max_items': 12, 'model': 'qwen4-max',
        })
        custom = digest.summary_config({'summary': {
            'enabled': False, 'prompt_version': 'summary-v3', 'max_items': 3, 'model': 'glm-5.3'}})
        self.assertEqual(custom, {'enabled': False, 'prompt_version': 'summary-v3', 'max_items': 3, 'model': 'glm-5.3'})

    def test_bad_values_fall_back_per_field(self) -> None:
        config = digest.summary_config({'summary': {
            'enabled': 'yes', 'prompt_version': '   ', 'max_items': 'x', 'model': 7}})
        self.assertEqual(config, {
            'enabled': True, 'prompt_version': 'summary-v2', 'max_items': 12, 'model': 'qwen4-max',
        })
        self.assertEqual(digest.summary_config({'summary': 'nope'})['max_items'], 12)
        self.assertEqual(digest.summary_config({'summary': {'max_items': 0}})['max_items'], 0)

    def test_interests_json_ships_the_documented_block(self) -> None:
        with open(os.path.join(os.path.dirname(HERE), 'interests.json'), encoding='utf-8') as handle:
            config = json.load(handle)
        block = config.get('summary')
        self.assertIsInstance(block, dict)
        self.assertIs(block.get('enabled'), True)
        self.assertEqual(block.get('prompt_version'), 'summary-v2')
        self.assertEqual(block.get('max_items'), 12)
        self.assertEqual(block.get('model'), 'qwen4-max')


class CacheKeyTest(SummaryTestCase):
    def test_key_covers_title_text_and_version(self) -> None:
        base = digest.summary_cache_key('标题', '正文', 'summary-v1')
        self.assertEqual(base, digest.summary_cache_key('标题', '正文', 'summary-v1'))
        self.assertEqual(len(base), 64)
        self.assertNotEqual(base, digest.summary_cache_key('标题2', '正文', 'summary-v1'))
        self.assertNotEqual(base, digest.summary_cache_key('标题', '正文2', 'summary-v1'))
        self.assertNotEqual(base, digest.summary_cache_key('标题', '正文', 'summary-v2'))


class ValidateTest(SummaryTestCase):
    def test_accepts_and_trims(self) -> None:
        summary = digest.validate_summary({
            'tldr': ' 结论 ', 'points': ['  要点一足够长  ', '', '要点二', '要点三', '要点四', '要点五', '要点六'],
            'why': ' 理由 ',
        })
        self.assertEqual(summary['tldr'], '结论')
        self.assertEqual(len(summary['points']), 5, 'extra points are trimmed')
        self.assertEqual(summary['points'][0], '要点一足够长')

    def test_rejects_unusable(self) -> None:
        for bad in (None, 'x', {}, {'tldr': '', 'points': ['a', 'b', 'c'], 'why': 'w'},
                    {'tldr': 't', 'points': ['a', 'b'], 'why': 'w'},
                    {'tldr': 't', 'points': ['a', 'b', 'c']},
                    {'tldr': 't', 'points': 'abc', 'why': 'w'}):
            self.assertIsNone(digest.validate_summary(bad), bad)


class GenerateTest(SummaryTestCase):
    def test_happy_path_writes_every_schema_field(self) -> None:
        items = [item('a', body='正文甲'), item('b', body='正文乙'), item('c', body='正文丙')]
        channel = FakeChannel({entry['summary']: SUMMARY for entry in items})
        stats, err = capture_stderr(digest.generate_summaries, items, CFG, channel)
        self.assertEqual(stats['generated'], 3)
        self.assertEqual(stats['failed'], 0)
        self.assertEqual(channel.summarize_calls(), 3)
        for entry in items:
            summary = entry['aiSummary']
            self.assertEqual(summary['tldr'], SUMMARY['tldr'])
            self.assertEqual(summary['points'], SUMMARY['points'])
            self.assertEqual(summary['why'], SUMMARY['why'])
            self.assertEqual(summary['lang'], 'zh')
            self.assertEqual(summary['model'], 'qwen4-max')
            datetime.fromisoformat(summary['at'])          # 合法 ISO 时间
        self.assertIn('生成 3 条 / 命中缓存 0 条 / 失败 0 条', err)
        with open(os.path.join(self.tmp.name, 'summary.json'), encoding='utf-8') as handle:
            cache = json.load(handle)
        self.assertEqual(len(cache['entries']), 3)
        self.assertEqual(os.stat(os.path.join(self.tmp.name, 'summary.json')).st_mode & 0o777, 0o600)

    def test_second_run_hits_cache_and_calls_no_model(self) -> None:
        items = [item('a', body='正文甲'), item('b', body='正文乙')]
        channel = FakeChannel({entry['summary']: SUMMARY for entry in items})
        digest.generate_summaries(items, CFG, channel)
        self.assertEqual(channel.summarize_calls(), 2)

        again = [item('a', body='正文甲'), item('b', body='正文乙')]
        second = FakeChannel({})
        stats, err = capture_stderr(digest.generate_summaries, again, CFG, second)
        self.assertEqual(second.summarize_calls(), 0, '命中缓存时一次模型都不调')
        self.assertEqual(stats['cached'], 2)
        self.assertEqual(stats['generated'], 0)
        self.assertIn('命中缓存 2 条', err)
        for entry in again:
            self.assertEqual(entry['aiSummary']['tldr'], SUMMARY['tldr'])

    def test_prompt_version_change_invalidates_the_cache(self) -> None:
        items = [item('a', body='正文甲')]
        first = FakeChannel({'正文甲': SUMMARY})
        digest.generate_summaries(items, CFG, first)
        self.assertEqual(first.summarize_calls(), 1)

        changed = {'summary': dict(CFG['summary'], prompt_version='summary-v2')}
        second = FakeChannel({'正文甲': SUMMARY})
        stats = digest.generate_summaries([item('a', body='正文甲')], changed, second)
        self.assertEqual(second.summarize_calls(), 1, '版本变了必须重新生成')
        self.assertEqual(stats['cached'], 0)

    def test_one_failure_is_isolated(self) -> None:
        items = [item('ok-1', body='正文甲'), item('bad', body='正文坏'), item('ok-2', body='正文乙')]
        channel = FakeChannel({'正文甲': SUMMARY, '正文乙': SUMMARY}, failing={'正文坏'})
        stats, err = capture_stderr(digest.generate_summaries, items, CFG, channel)
        self.assertEqual(stats['generated'], 2)
        self.assertEqual(stats['failed'], 1)
        self.assertNotIn('aiSummary', items[1])
        self.assertIn('aiSummary', items[0])
        self.assertIn('aiSummary', items[2])
        self.assertIn('生成失败 id=bad', err)
        self.assertIn('失败 1 条', err)

    def test_unusable_answer_is_a_failure_not_a_partial_item(self) -> None:
        items = [item('a', body='正文甲')]
        channel = FakeChannel({'正文甲': {'tldr': '只有一句话'}})
        stats, err = capture_stderr(digest.generate_summaries, items, CFG, channel)
        self.assertEqual(stats['failed'], 1)
        self.assertNotIn('aiSummary', items[0])
        self.assertIn('返回值不是可用摘要', err)

    def test_dry_run_never_calls_the_model(self) -> None:
        items = [item('a'), item('b'), item('c')]
        channel = FakeChannel({})
        stats, err = capture_stderr(digest.generate_summaries, items, CFG, channel, True)
        self.assertEqual(channel.calls, [])
        self.assertEqual(stats['generated'], 0)
        self.assertIn('将生成 3 条摘要，dry-run 跳过', err)
        for entry in items:
            self.assertNotIn('aiSummary', entry)

    def test_disabled_generates_nothing(self) -> None:
        items = [item('a')]
        channel = FakeChannel({})
        stats, err = capture_stderr(digest.generate_summaries, items, {'summary': {'enabled': False}}, channel)
        self.assertEqual(channel.calls, [])
        self.assertFalse(stats['enabled'])
        self.assertIn('未启用', err)
        self.assertNotIn('aiSummary', items[0])

    def test_max_items_only_summarises_the_first_n(self) -> None:
        items = [item(str(index), body=f'正文{index}') for index in range(4)]
        channel = FakeChannel({f'正文{index}': SUMMARY for index in range(4)})
        cfg = {'summary': dict(CFG['summary'], max_items=2)}
        stats = digest.generate_summaries(items, cfg, channel)
        self.assertEqual(stats['generated'], 2)
        self.assertIn('aiSummary', items[0])
        self.assertIn('aiSummary', items[1])
        self.assertNotIn('aiSummary', items[2])

    def test_empty_body_is_skipped_without_a_call(self) -> None:
        items = [item('a', body='  '), item('b', body='正文乙')]
        channel = FakeChannel({'正文乙': SUMMARY})
        stats = digest.generate_summaries(items, CFG, channel)
        self.assertEqual(stats['skipped'], 1)
        self.assertEqual(stats['generated'], 1)
        self.assertEqual(channel.summarize_calls(), 1)

    def test_unavailable_host_skips_the_whole_batch(self) -> None:
        class Unavailable(FakeChannel):
            def call(self, method, args):
                self.calls.append((method, args))
                if method == 'limits':
                    return {'available': False, 'reason': 'llm-service-missing'}
                return [SUMMARY]

        items = [item('a', body='正文甲')]
        channel = Unavailable({})
        stats, err = capture_stderr(digest.generate_summaries, items, CFG, channel)
        self.assertEqual(channel.summarize_calls(), 0)
        self.assertEqual(stats['failed'], 1)
        self.assertIn('本轮跳过摘要', err)

    def test_expired_cache_entries_are_dropped(self) -> None:
        stale = (digest.now() - timedelta(days=digest.SUMMARY_TTL_DAYS + 1)).isoformat()
        fresh = digest.now().isoformat()
        entries = {
            'old': {'at': stale, 'summary': SUMMARY},
            'new': {'at': fresh, 'summary': SUMMARY},
            'broken': {'at': fresh, 'summary': {'tldr': ''}},
        }
        kept = digest.prune_summary_cache(entries)
        self.assertNotIn('old', kept)
        self.assertNotIn('broken', kept)
        self.assertIn('new', kept)


class ChannelTest(SummaryTestCase):
    def test_401_refreshes_the_cookie_once_and_retries(self) -> None:
        channel = digest.SummaryChannel()
        attempts = []

        def fake_refresh() -> None:
            channel.refreshes += 1
            channel._cookie = 'session=fake'

        def fake_post(method: str, args: dict):
            attempts.append(method)
            if len(attempts) == 1:
                raise digest._Unauthorized()
            return [SUMMARY]

        channel._refresh_cookie = fake_refresh
        channel._post = fake_post
        self.assertEqual(channel.call('summarize', {}), [SUMMARY])
        self.assertEqual(channel.refreshes, 2, '首次取 cookie + 401 后刷新一次')
        self.assertEqual(attempts, ['summarize', 'summarize'])

    def test_persistent_401_fails_without_leaking_the_token(self) -> None:
        channel = digest.SummaryChannel(token='super-secret-token-value')
        channel._cookie = 'session=fake'

        def always_unauthorized(method: str, args: dict):
            raise digest._Unauthorized()

        channel._refresh_cookie = lambda: setattr(channel, '_cookie', 'session=fake')
        channel._post = always_unauthorized
        with self.assertRaises(digest.SummaryError) as caught:
            channel.call('summarize', {})
        self.assertNotIn('super-secret-token-value', str(caught.exception))

    def test_connect_rejection_does_not_leak_the_token(self) -> None:
        channel = digest.SummaryChannel(token='super-secret-token-value')

        import urllib.error
        opener = mock.Mock()
        opener.open.side_effect = urllib.error.HTTPError(
            'http://127.0.0.1:3080/connect', 401, 'Unauthorized', {}, None)
        with mock.patch('urllib.request.build_opener', return_value=opener):
            with self.assertRaises(digest.SummaryError) as caught:
                channel._refresh_cookie()
        self.assertNotIn('super-secret-token-value', str(caught.exception))
        self.assertIn('HTTP 401', str(caught.exception))

    def test_launch_token_regex_reads_the_newest_line(self) -> None:
        journal = (
            'Nov 30 20:00:00 host dsh[1]: dsh web: http://127.0.0.1:3080/?token=older-token\n'
            'Nov 30 21:44:57 host dsh[2]: dsh web: http://127.0.0.1:3080/?token=newer-token\n'
        )
        channel = digest.SummaryChannel()
        done = mock.Mock(stdout=journal)
        with mock.patch('subprocess.run', return_value=done):
            self.assertEqual(channel._launch_token(), 'newer-token')


if __name__ == '__main__':
    unittest.main()
