#!/usr/bin/env python3
"""全文提炼与延伸阅读（detail-v1 / summary-v2）的回归测试（标准库，不联网、不调模型）。

    python3 tools/pocket/tests/test_digest_detail.py

覆盖：
  抓取：去 script/style/nav/header/footer/aside、按块聚合、字数上限、http→https、失败静默 None
  配置：detail 块默认值、逐项覆盖、坏值回退、interests.json 里确实有这一段
  分段解析：h ≤ 8 字、p 120-300 字、3-6 段、总字数 700-1500、Markdown/emoji 清洗
  basis：抓到正文 = fullText；抓不到降级 = summary，只基于摘要写 3 段
  缓存：键含正文 sha256 + summary-v2，正文不变命中、正文变化重生成
  失败隔离：单条 detail 不合格只缺该条 aiDetail，aiSummary 与其它条目照常
  日志：[detail] 抓取 ok/fail n/m · 生成 n · 缓存 m · 失败 k · 耗时 x s
  延伸阅读：同 id 排除、档位 ≥ 原文、实体四类（带版本模型名/数据集/人名/公司名）、
        泛词与裸族名不算实体、≥1 具体实体或 ≥2 实体才算命中、单公司名不算、
        reason 由命中实体生成、排序（具体实体↓命中↓档位↑时间↓）、上限 3、宁缺毋滥
"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import re
import tempfile
import unittest
import urllib.error
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
DIGEST = os.path.join(os.path.dirname(HERE), 'digest.py')

spec = importlib.util.spec_from_file_location('pocket_digest_detail', DIGEST)
digest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(digest)

FILLER = '官方在 2026 年 11 月 30 日公布 Claude Opus 4.5，SWE-bench Verified 得分 80.9%，价格每百万 token 5 美元。'

CFG = {
    'summary': {'enabled': True, 'prompt_version': 'summary-v2', 'max_items': 12, 'model': 'qwen4-max'},
    'detail': {'enabled': True, 'max_chars': 20000, 'fetch_timeout': 6,
               'sections_min': 3, 'sections_max': 6, 'related_max': 3},
}

SUMMARY = {
    'tldr': 'Anthropic 发布 Claude Opus 4.5，SWE-bench Verified 得分 80.9%。',
    'points': [
        'Claude Opus 4.5 在 SWE-bench Verified 上得分 80.9%，比上一代高 4.2 个百分点。',
        '价格降到输入每百万 token 5 美元、输出每百万 token 25 美元。',
        '同日在 Claude Code 与 API 上线，支持 64 张图片输入。',
    ],
    'why': '编码 agent 的基准分数直接决定一次能托付多长的任务。',
}


def para(chars: int) -> str:
    """造一段恰好 chars 字、带数字与专名的中文正文。"""
    text = FILLER
    while len(text) < chars:
        text += FILLER
    return text[:chars]


def detail_raw(*lengths: int, basis: str = 'fullText') -> dict:
    headings = ['背景', '核心内容', '关键数据', '影响', '限制', '总结', '补充']
    return {'basis': basis,
            'sections': [{'h': headings[i], 'p': para(length)} for i, length in enumerate(lengths)]}


def item(item_id: str, title: str, summary: str = '摘要正文', source: str = 'arXiv',
         url: str = 'https://example.com/a', published: str = '2026-11-30T00:00:00+08:00') -> dict:
    return {'id': item_id, 'title': title, 'summary': summary, 'source': source,
            'url': url, 'publishedAt': published}


class FakeChannel:
    """按正文查表返回 {summary..., detail...}；配 Exception 的正文视为通道失败。"""

    def __init__(self, results: dict[str, dict] | None = None, model: str = 'qwen4-max'):
        self.results = results or {}
        self.model = model
        self.calls: list[tuple[str, dict]] = []

    def call(self, method: str, args: dict):
        self.calls.append((method, args))
        if method == 'limits':
            return {'available': True, 'model': self.model}
        value = self.results.get(args['texts'][0])
        if isinstance(value, Exception):
            raise value
        return [value]

    def summarize_calls(self) -> int:
        return sum(1 for method, _ in self.calls if method == 'summarize')


class FakeResponse:
    """urllib.request.urlopen 的最小替身。"""

    def __init__(self, body: str, status: int = 200,
                 headers: dict | None = None):
        self._body = body.encode('utf-8')
        self.status = status
        self.headers = headers or {'Content-Type': 'text/html; charset=utf-8'}

    def read(self, size: int | None = None) -> bytes:
        return self._body if size is None else self._body[:size]

    def __enter__(self) -> 'FakeResponse':
        return self

    def __exit__(self, *exc) -> bool:
        return False


def capture_stderr(fn, *args, **kwargs):
    buffer = io.StringIO()
    with contextlib.redirect_stderr(buffer):
        result = fn(*args, **kwargs)
    return result, buffer.getvalue()


# ── 抓取 ─────────────────────────────────────────────────────────────────────
class FetchTest(unittest.TestCase):
    HTML = """<html><head><title>t</title><style>.x{color:red}</style></head><body>
      <nav>首页 产品 价格 登录</nav>
      <header>站点页眉 订阅</header>
      <article>
        <h1>Anthropic 发布 Claude Opus 4.5</h1>
        <p>官方称 Claude Opus 4.5 在 SWE-bench Verified 上得分 80.9%，比上一代 Claude Opus 4.1 提升 4.2 个百分点，上下文窗口 200000 token，最大输出 64000 token。</p>
        <div>价格降到输入每百万 token 5 美元、输出每百万 token 25 美元，缓存命中的输入按 0.5 美元计费。<script>alert(1)</script></div>
        <p>Claude Opus 4.5 已在 Claude Code 与 API 上线，支持 64 张图片输入；官方同时给出 12 个 agent 场景的对比数据。</p>
      </article>
      <aside>相关推荐 广告位</aside>
      <footer>版权所有 2026 联系邮箱</footer></body></html>"""

    def big_html(self, count: int) -> str:
        """count 段互不相同的正文（解析器会去重重复块，重复的凑不出字数）。"""
        paragraphs = ''.join(
            f'<p>第 {index} 段：Claude Opus 4.5 在 SWE-bench Verified 上得分 80.9%，'
            f'输入每百万 token 5 美元，第 {index} 次实测的上下文窗口为 200000 token。</p>'
            for index in range(count))
        return f'<html><body><article><h1>标题</h1>{paragraphs}</article></body></html>'


    def test_parser_drops_chrome_and_keeps_body(self) -> None:
        with mock.patch.object(digest.urllib.request, 'urlopen', lambda *a, **k: FakeResponse(self.HTML)):
            text = digest.fetch_article('https://example.com/post')
        self.assertIsNotNone(text)
        for noise in ('首页 产品', '站点页眉', '相关推荐', '版权所有', 'alert(1)', 'color:red'):
            self.assertNotIn(noise, text)
        self.assertIn('SWE-bench Verified 上得分 80.9%', text)
        self.assertIn('5 美元', text)
        self.assertIn('64 张图片', text)
        self.assertGreaterEqual(len(text.splitlines()), 3, '按块聚合成多行')

    def test_fetch_caps_chars_and_upgrades_https(self) -> None:
        seen: list[str] = []

        def opener(request, timeout=None):
            seen.append(request.full_url)
            return FakeResponse(self.big_html(60))

        with mock.patch.object(digest.urllib.request, 'urlopen', opener):
            text = digest.fetch_article('http://example.com/post', max_chars=500)
        self.assertTrue(seen and seen[0].startswith('https://'), 'http:// 一律升级成 https://')
        self.assertLessEqual(len(text), 500)

    def test_http_error_and_shell_page_return_none(self) -> None:
        def forbidden(request, timeout=None):
            raise urllib.error.HTTPError(request.full_url, 403, 'Forbidden', {}, None)

        with mock.patch.object(digest.urllib.request, 'urlopen', forbidden):
            self.assertIsNone(digest.fetch_article('https://x.com/a/status/1'))
        with mock.patch.object(digest.urllib.request, 'urlopen', lambda *a, **k: FakeResponse('<p>短</p>')):
            self.assertIsNone(digest.fetch_article('https://example.com/junk'), '不足 200 字算抓取失败')

    def test_non_http_input_is_rejected_without_a_request(self) -> None:
        with mock.patch.object(digest.urllib.request, 'urlopen', side_effect=AssertionError('不该联网')):
            self.assertIsNone(digest.fetch_article('magnet:?xt=1'))
            self.assertIsNone(digest.fetch_article(''))
            self.assertIsNone(digest.fetch_article(None))


# ── 配置 ─────────────────────────────────────────────────────────────────────
class DetailConfigTest(unittest.TestCase):
    def test_defaults_and_overrides(self) -> None:
        self.assertEqual(digest.detail_config({}), {
            'enabled': True, 'max_chars': 20000, 'fetch_timeout': 6,
            'sections_min': 3, 'sections_max': 6, 'related_max': 3,
        })
        custom = digest.detail_config({'detail': {
            'enabled': False, 'max_chars': 8000, 'fetch_timeout': 3,
            'sections_min': 2, 'sections_max': 4, 'related_max': 0}})
        self.assertEqual(custom, {'enabled': False, 'max_chars': 8000, 'fetch_timeout': 3,
                                  'sections_min': 2, 'sections_max': 4, 'related_max': 0})

    def test_bad_values_fall_back_per_field(self) -> None:
        config = digest.detail_config({'detail': {
            'enabled': 'yes', 'max_chars': 'x', 'fetch_timeout': 0, 'sections_min': -1,
            'sections_max': None, 'related_max': 'nope'}})
        self.assertEqual(config, digest.DETAIL_DEFAULTS)
        self.assertEqual(digest.detail_config({'detail': 'nope'}), digest.DETAIL_DEFAULTS)

    def test_interests_json_ships_the_documented_block(self) -> None:
        with open(os.path.join(os.path.dirname(HERE), 'interests.json'), encoding='utf-8') as handle:
            config = json.load(handle)
        block = config.get('detail')
        self.assertIsInstance(block, dict)
        for key, value in digest.DETAIL_DEFAULTS.items():
            self.assertEqual(block.get(key), value, f'detail.{key}')


# ── 分段解析 ─────────────────────────────────────────────────────────────────
class ValidateDetailTest(unittest.TestCase):
    def test_accepts_three_sections_and_counts_chars(self) -> None:
        detail = digest.validate_detail(detail_raw(250, 240, 260), CFG, basis='fullText')
        self.assertIsNotNone(detail)
        self.assertEqual(detail['basis'], 'fullText')
        self.assertEqual(len(detail['sections']), 3)
        self.assertEqual(detail['chars'], sum(len(section['p']) for section in detail['sections']))
        self.assertTrue(700 <= detail['chars'] <= 1500)

    def test_section_count_bounds(self) -> None:
        self.assertIsNone(digest.validate_detail(detail_raw(250, 250), CFG), '2 段不合格')
        self.assertIsNone(digest.validate_detail(detail_raw(*([200] * 7)), CFG), '7 段超出上限')
        six = digest.validate_detail(detail_raw(*([200] * 6)), CFG)
        self.assertIsNotNone(six)
        self.assertEqual(len(six['sections']), 6)

    def test_paragraph_char_range(self) -> None:
        short = detail_raw(250, 250, 250)
        short['sections'][1]['p'] = para(119)
        self.assertIsNone(digest.validate_detail(short, CFG), 'p 少于 120 字整段丢掉')
        long = detail_raw(320, 250, 250)
        detail = digest.validate_detail(long, CFG)
        self.assertIsNotNone(detail)
        for section in detail['sections']:
            self.assertLessEqual(len(section['p']), digest.DETAIL_SECTION_MAX)
        self.assertGreaterEqual(len(detail['sections'][0]['p']), digest.DETAIL_SECTION_MIN)

    def test_total_char_range_and_tail_trim(self) -> None:
        self.assertIsNone(digest.validate_detail(detail_raw(200, 200, 200), CFG), '600 < 700')
        six = detail_raw(*([300] * 6))
        detail = digest.validate_detail(six, CFG)
        self.assertIsNotNone(detail, '1800 字按尾部丢段降到上限内')
        self.assertTrue(700 <= detail['chars'] <= 1500)

    def test_heading_and_markdown_emoji_cleaning(self) -> None:
        raw = detail_raw(250, 250, 250)
        raw['sections'][0]['h'] = '**背景与发布方**'      # 会被截到 8 字
        raw['sections'][0]['p'] = '🎉 ' + para(250)
        detail = digest.validate_detail(raw, CFG)
        self.assertIsNotNone(detail)
        self.assertLessEqual(len(detail['sections'][0]['h']), digest.DETAIL_HEADING_MAX)
        self.assertNotIn('**', detail['sections'][0]['h'])
        self.assertNotIn('🎉', detail['sections'][0]['p'])

    def test_basis_label_comes_from_caller(self) -> None:
        self.assertEqual(digest.validate_detail(detail_raw(250, 250, 250), CFG, basis='summary')['basis'],
                         'summary')
        self.assertEqual(digest.validate_detail(detail_raw(250, 250, 250, basis='summary'), CFG,
                                                basis='fullText')['basis'], 'fullText')
        self.assertEqual(digest.validate_detail(detail_raw(250, 250, 250, basis='bogus'), CFG)['basis'],
                         'summary', '模型乱填的 basis 不认，按 summary 处理')


# ── 生成：basis / 缓存 / 日志 / 失败隔离 ──────────────────────────────────────
class GenerateDetailTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        for patcher in (
            mock.patch.object(digest, 'STATE_DIR', self.tmp.name),
            mock.patch.object(digest, 'SUMMARY_CACHE_FILE', os.path.join(self.tmp.name, 'summary.json')),
            mock.patch.object(digest, 'fetch_article', lambda *a, **k: None),
        ):
            patcher.start()
            self.addCleanup(patcher.stop)

    def channel_for(self, text: str = '正文甲') -> FakeChannel:
        return FakeChannel({text: dict(SUMMARY, detail=detail_raw(250, 250, 250))})

    def test_full_text_basis_when_body_fetched(self) -> None:
        entry = item('a', '标题甲', '正文甲', source='Claude：Blog（网页）')
        channel = self.channel_for('正文甲')
        with mock.patch.object(digest, 'fetch_article', lambda *a, **k: '原文正文' * 100):
            stats = digest.generate_summaries([entry], CFG, channel)
        self.assertEqual(stats['detail_generated'], 1)
        self.assertEqual(stats['fetch_ok'], 1)
        self.assertEqual(entry['aiDetail']['basis'], 'fullText')
        self.assertTrue(700 <= entry['aiDetail']['chars'] <= 1500)
        self.assertEqual(entry['aiSummary']['tldr'], SUMMARY['tldr'])
        self.assertEqual(channel.calls[-1][1]['articles'][0]['text'][:4], '原文正文')

    def test_fetch_failure_degrades_to_summary_basis(self) -> None:
        entry = item('b', '标题乙', '正文乙', url='https://x.com/someone/status/1')
        channel = FakeChannel({'正文乙': dict(SUMMARY, detail=detail_raw(250, 250, 250, basis='summary'))})
        stats, err = capture_stderr(digest.generate_summaries, [entry], CFG, channel)
        self.assertEqual(stats['fetch_ok'], 0)
        self.assertEqual(stats['fetch_total'], 1)
        self.assertEqual(entry['aiDetail']['basis'], 'summary')
        self.assertNotIn('articles', channel.calls[-1][1], '没有正文就不该传 articles')
        self.assertIn('[detail] 抓取 ok/fail 0/1', err)

    def test_cache_key_contains_body_hash(self) -> None:
        first = item('c', '标题丙', '正文丙')
        channel = self.channel_for('正文丙')
        with mock.patch.object(digest, 'fetch_article', lambda *a, **k: 'AAAA' * 60):
            digest.generate_summaries([first], CFG, channel)
        self.assertEqual(channel.summarize_calls(), 1)

        again = item('c', '标题丙', '正文丙')
        empty = FakeChannel({})
        with mock.patch.object(digest, 'fetch_article', lambda *a, **k: 'AAAA' * 60):
            stats = digest.generate_summaries([again], CFG, empty)
        self.assertEqual(empty.summarize_calls(), 0, '正文没变必须命中缓存')
        self.assertEqual(stats['cached'], 1)
        self.assertEqual(stats['detail_cached'], 1)
        self.assertEqual(again['aiDetail'], first['aiDetail'])

        changed = item('c', '标题丙', '正文丙')
        fresh = self.channel_for('正文丙')
        self.assertIsNotNone(fresh)
        with mock.patch.object(digest, 'fetch_article', lambda *a, **k: 'BBBB' * 60):
            stats = digest.generate_summaries([changed], CFG, fresh)
        self.assertEqual(fresh.summarize_calls(), 1, '正文变了必须重新提炼')
        self.assertEqual(stats['cached'], 0)

    def test_body_hash_is_part_of_the_key(self) -> None:
        base = digest.summary_cache_key('标题', '正文', 'summary-v2')
        self.assertEqual(base, digest.summary_cache_key('标题', '正文', 'summary-v2', ''))
        self.assertNotEqual(base, digest.summary_cache_key('标题', '正文', 'summary-v2', '原文甲'))
        self.assertNotEqual(digest.summary_cache_key('标题', '正文', 'summary-v2', '原文甲'),
                            digest.summary_cache_key('标题', '正文', 'summary-v2', '原文乙'))
        self.assertNotEqual(base, digest.summary_cache_key('标题', '正文', 'summary-v1'))

    def test_one_bad_detail_only_drops_that_item(self) -> None:
        entries = [item('ok', '标题甲', '正文甲'), item('bad', '标题乙', '正文乙')]
        channel = FakeChannel({
            '正文甲': dict(SUMMARY, detail=detail_raw(250, 250, 250)),
            '正文乙': dict(SUMMARY, detail=detail_raw(100, 100, 100)),   # 字数不够
        })
        stats, err = capture_stderr(digest.generate_summaries, entries, CFG, channel)
        self.assertEqual(stats['generated'], 2, '摘要是好的，两条都保留')
        self.assertEqual(stats['detail_generated'], 1)
        self.assertEqual(stats['detail_failed'], 1)
        self.assertIn('aiDetail', entries[0])
        self.assertNotIn('aiDetail', entries[1])
        self.assertIn('aiSummary', entries[1])
        self.assertIn('提炼不合格 id=bad', err)

    def test_detail_log_line_format(self) -> None:
        entry = item('a', '标题甲', '正文甲')
        channel = self.channel_for('正文甲')
        with mock.patch.object(digest, 'fetch_article', lambda *a, **k: '原文' * 120):
            _, err = capture_stderr(digest.generate_summaries, [entry], CFG, channel)
        self.assertRegex(err, r'\[detail\] 抓取 ok/fail 1/1 · 生成 1 · 缓存 0 · 失败 0 · 耗时 \d+\.\d s')

    def test_detail_disabled_keeps_v1_behaviour(self) -> None:
        entry = item('a', '标题甲', '正文甲')
        channel = self.channel_for('正文甲')
        cfg = {'summary': CFG['summary'], 'detail': {'enabled': False}}
        with mock.patch.object(digest, 'fetch_article', side_effect=AssertionError('不该抓原文')):
            stats = digest.generate_summaries([entry], CFG if False else cfg, channel)
        self.assertEqual(stats['fetch_total'], 0)
        self.assertIn('aiSummary', entry)
        self.assertNotIn('aiDetail', entry)

    def test_dry_run_fetches_nothing(self) -> None:
        entry = item('a', '标题甲', '正文甲')
        with mock.patch.object(digest, 'fetch_article', side_effect=AssertionError('dry-run 不该抓原文')):
            stats, err = capture_stderr(digest.generate_summaries, [entry], CFG, None, True)
        self.assertEqual(stats['generated'], 0)
        self.assertIn('dry-run', err)


class OldPluginFallbackTest(unittest.TestCase):
    """主机插件还是 v1（不认 articles）时，降级成摘要档重发，不整批失败。"""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        for patcher in (
            mock.patch.object(digest, 'STATE_DIR', self.tmp.name),
            mock.patch.object(digest, 'SUMMARY_CACHE_FILE', os.path.join(self.tmp.name, 'summary.json')),
            mock.patch.object(digest, 'fetch_article', lambda *a, **k: '原文正文' * 80),
        ):
            patcher.start()
            self.addCleanup(patcher.stop)

    def test_unknown_articles_field_degrades_to_summary_only(self) -> None:
        plain = {key: SUMMARY[key] for key in ('tldr', 'points', 'why')}

        class OldChannel:
            def __init__(self) -> None:
                self.calls: list[tuple[str, dict]] = []

            def call(self, method: str, args: dict):
                self.calls.append((method, args))
                if method == 'limits':
                    return {'available': True, 'model': 'qwen4-max'}
                if 'articles' in args:
                    raise digest.SummaryError(
                        'summarize 失败：INVALID_REQUEST unknown request field(s): "articles"')
                return [plain]

        channel = OldChannel()
        entry = item('a', '标题甲', '正文甲')
        stats, err = capture_stderr(digest.generate_summaries, [entry], CFG, channel)
        self.assertEqual(stats['generated'], 1, '降级后摘要照常生成')
        self.assertEqual(stats['failed'], 0)
        self.assertEqual(stats['detail_failed'], 1, '老插件没有 detail，只缺这一项')
        self.assertIn('aiSummary', entry)
        self.assertNotIn('aiDetail', entry)
        self.assertNotIn('articles', channel.calls[-1][1])
        self.assertIn('不支持 articles', err)


# ── 延伸阅读 ─────────────────────────────────────────────────────────────────
KIND_CFG = {
    'source_kinds': {'官方': 'official', '论文': 'paper', '媒体': 'media', '社媒': 'social'},
    'source_kind_prefixes': {},
    'source_weights': {'default': 1.0, 'official': 1.4, 'paper': 1.2, 'media': 1.0, 'social': 0.8},
    'detail': {'enabled': True, 'related_max': 3},
}


class RelatedTest(unittest.TestCase):
    def test_tier_not_lower_than_the_anchor(self) -> None:
        anchor = item('a', 'Claude Code 2.0 发布，SWE-bench Verified 得分 80.9%', source='官方',
                      url='https://o.example/a')
        pool = [
            anchor,
            item('social', '社媒聊 Claude Code 2.0', source='社媒', url='https://s.example/1'),
            item('media', '媒体报道 Claude Code 2.0', source='媒体', url='https://m.example/1'),
            item('paper', 'SWE-bench Verified 上的新评测方法', source='论文',
                 url='https://p.example/1'),
            item('official', 'Claude Code 2.0 官方文档更新', source='官方', url='https://o.example/b'),
            item('unrelated', '完全不相关的一条', source='官方', url='https://o.example/c'),
        ]
        related = digest.build_related(anchor, pool, KIND_CFG)
        titles = [entry['title'] for entry in related]
        self.assertEqual(len(related), 2, '只有 official/paper 够档且实体有交集')
        self.assertNotIn('社媒聊 Claude Code 2.0', titles)
        self.assertNotIn('媒体报道 Claude Code 2.0', titles)
        self.assertNotIn('完全不相关的一条', titles)
        for entry in related:
            self.assertTrue(entry['reason'], '每条都要有 reason')
            self.assertEqual(set(entry), {'title', 'url', 'source', 'publishedAt', 'reason'})

    def test_entity_overlap_is_required(self) -> None:
        anchor = item('a', 'Anthropic 发布 Claude Opus 4.5', source='官方', url='https://o.example/a')
        pool = [item('x', 'OpenAI 发布 GPT-5.1', source='官方', url='https://o.example/x')]
        self.assertEqual(digest.build_related(anchor, pool, KIND_CFG), [])

    def test_sort_by_specific_entities_then_tier_then_date(self) -> None:
        anchor = item('a', 'Claude Opus 4.5 与 SWE-bench 更新', source='社媒',
                      url='https://s.example/a')
        pool = [
            item('one', 'Claude Opus 4.5 版本说明', source='官方', url='https://o.example/1',
                 published='2026-11-30T00:00:00+08:00'),
            item('two', 'Claude Opus 4.5 在 SWE-bench 上的成绩', source='媒体',
                 url='https://m.example/1', published='2026-11-29T00:00:00+08:00'),
        ]
        related = digest.build_related(anchor, pool, KIND_CFG)
        self.assertEqual([entry['url'] for entry in related],
                         ['https://m.example/1', 'https://o.example/1'],
                         '命中 2 个具体实体的排在只命中 1 个的前面，哪怕档位更低')

    def test_limit_and_empty_result(self) -> None:
        anchor = item('a', 'Claude Opus 4.5 发布', source='社媒', url='https://s.example/a')
        pool = [item(f'p{i}', f'Claude Opus 4.5 相关第 {i} 条', source='媒体',
                     url=f'https://m.example/{i}')
                for i in range(5)]
        self.assertEqual(len(digest.build_related(anchor, pool, KIND_CFG)), 3)
        self.assertEqual(digest.build_related(anchor, [], KIND_CFG), [])
        self.assertEqual(digest.build_related(item('b', '没有任何实体', source='社媒'), pool, KIND_CFG), [])

    def test_attach_related_omits_the_field_when_empty(self) -> None:
        items = [item('a', 'Claude 发布新版', source='社媒', url='https://s.example/a')]
        stats = digest.attach_related(items, KIND_CFG, pool=[])
        self.assertEqual(stats['written'], 0)
        self.assertNotIn('related', items[0])

    def test_related_max_zero_disables_it(self) -> None:
        anchor = item('a', 'Claude 发布新版', source='社媒', url='https://s.example/a')
        pool = [item('p', 'Claude 另一条', source='媒体', url='https://m.example/p')]
        cfg = dict(KIND_CFG, detail={'enabled': True, 'related_max': 0})
        self.assertEqual(digest.build_related(anchor, pool, cfg), [])
        items = [anchor]
        digest.attach_related(items, cfg, pool=pool)
        self.assertNotIn('related', items[0])

    def test_attach_related_writes_expected_shape(self) -> None:
        items = [item('a', 'Claude Opus 4.5 发布', source='社媒', url='https://s.example/a')]
        pool = [item('p', 'Claude Opus 4.5 的另一条', source='媒体', url='https://m.example/p',
                     published='2026-11-30T08:00:00+08:00')]
        stats, err = capture_stderr(digest.attach_related, items, KIND_CFG, pool)
        self.assertEqual(stats['written'], 1)
        related = items[0]['related']
        self.assertEqual(len(related), 1)
        self.assertEqual(related[0]['source'], '媒体')
        self.assertEqual(related[0]['publishedAt'], '2026-11-30T08:00:00+08:00')
        self.assertEqual(related[0]['reason'], '同为 Claude Opus 4.5 的报道')
        self.assertIn('[related] 写入 1 条', err)

    # ── 实体规则（2026-12-01 收紧）────────────────────────────────────────────
    def test_generic_words_are_never_entities(self) -> None:
        """research / blog / ai / model / agent / update / release 这类泛词不算实体。"""
        for word in ('research', 'blog', 'ai', 'model', 'agent', 'update', 'release'):
            self.assertIn(word, digest._ENTITY_STOP)
        text = 'Google research blog: AI model update, agent release research'
        entities = digest.extract_entities(text)
        self.assertEqual([entity.label for entity in entities.values()], ['Google'],
                         '整句只有 Google 一个实体，泛词一个都不许进')
        anchor = item('a', 'Google research blog 谈 AI model update', source='社媒',
                      url='https://s.example/a')
        pool = [item('p', 'Google research blog：AI agent model release', source='媒体',
                     url='https://m.example/p')]
        self.assertEqual(digest.build_related(anchor, pool, KIND_CFG), [],
                         '泛词命中不能凑出一条 related')

    def test_stop_list_does_not_swallow_real_entities(self) -> None:
        """stop 词表是兜底不是收口：真实体一个都不许被它挡掉。"""
        for rows in (digest._COMPANY_ROWS, digest._DATASET_ROWS, digest._PERSON_ROWS):
            for _key, _kind, aliases in rows:
                for alias in aliases:
                    self.assertNotIn(alias.lower(), digest._ENTITY_STOP, alias)

    def test_single_company_name_is_not_enough(self) -> None:
        anchor = item('a', 'Google 发布新的编程工具', source='社媒', url='https://s.example/a')
        pool = [item('p', 'Google 云业务季度财报', source='官方', url='https://o.example/p')]
        self.assertEqual([entity.label for entity in
                          digest.extract_entities('Google 云业务季度财报').values()],
                         ['Google'], '这条确实只共享了一个公司名')
        self.assertEqual(digest.build_related(anchor, pool, KIND_CFG), [],
                         '只共享一个公司名不算同题')

    def test_two_shared_entities_clear_the_threshold(self) -> None:
        anchor = item('a', 'Google 与 Anthropic 同日表态', source='社媒', url='https://s.example/a')
        pool = [item('p', 'Google 与 Anthropic 的联合声明', source='官方',
                     url='https://o.example/p')]
        related = digest.build_related(anchor, pool, KIND_CFG)
        self.assertEqual(len(related), 1)
        self.assertEqual(related[0]['reason'], '同一赛道：Anthropic、Google')

    def test_versioned_model_name_hits_but_other_version_does_not(self) -> None:
        anchor = item('a', 'Gemini 4 求解 Hadwiger 覆盖猜想', source='社媒',
                      url='https://s.example/a')
        pool = [
            item('same', 'Antigravity 详解 Gemini 4 的新能力', source='官方',
                 url='https://o.example/same'),
            item('other', 'Gemini 3.8 Flash 的上下文漂移实测', source='官方',
                 url='https://o.example/other'),
        ]
        related = digest.build_related(anchor, pool, KIND_CFG)
        self.assertEqual([entry['url'] for entry in related], ['https://o.example/same'],
                         '同版本算同题，别的版本（Gemini 3.8）连裸族名也不给')
        self.assertEqual(related[0]['reason'], '同为 Gemini 4 的报道')

    def test_bare_model_family_alone_is_not_enough(self) -> None:
        anchor = item('a', 'Claude 的安全策略', source='社媒', url='https://s.example/a')
        pool = [item('p', '如何用 Claude 写周报', source='媒体', url='https://m.example/p')]
        entities = digest.extract_entities('如何用 Claude 写周报')
        self.assertEqual([entity.label for entity in entities.values()], ['Claude'])
        self.assertFalse(next(iter(entities.values())).specific, '裸族名不是具体实体')
        self.assertEqual(digest.build_related(anchor, pool, KIND_CFG), [],
                         '裸模型族名是泛词，不能单独撑起 related')

    def test_dataset_hit_counts(self) -> None:
        anchor = item('a', '新方法登顶 SWE-bench Verified', source='社媒',
                      url='https://s.example/a')
        pool = [item('p', 'SWE-bench Verified 上的刷分技巧', source='媒体',
                     url='https://m.example/p')]
        related = digest.build_related(anchor, pool, KIND_CFG)
        self.assertEqual(len(related), 1)
        self.assertEqual(related[0]['reason'], '同一数据集 SWE-bench')

    def test_reason_is_generated_from_the_hit_entity(self) -> None:
        cases = [
            ('Sora 2 发布', 'Sora 2 的实际生成效果', '同为 Sora 2 的报道'),
            ('MMLU 榜单更新', 'MMLU-Pro 上的新成绩', '同一数据集 MMLU'),
            ('Amodei 谈安全', 'Dario Amodei 的五项原则', '同一作者 Amodei 的另一篇'),
        ]
        for anchor_title, candidate_title, expected in cases:
            anchor = item('a', anchor_title, source='社媒', url='https://s.example/a')
            pool = [item('p', candidate_title, source='媒体', url='https://m.example/p')]
            related = digest.build_related(anchor, pool, KIND_CFG)
            self.assertEqual(len(related), 1, anchor_title)
            self.assertEqual(related[0]['reason'], expected)

    def test_does_not_pad_with_weak_or_unrelated_candidates(self) -> None:
        """候选只有 1 条合格就写 1 条，剩下的泛词命中一律不凑数。"""
        anchor = item('a', 'Google Gemini 4 求解 3D Hadwiger 覆盖猜想', source='社媒',
                      url='https://s.example/a')
        pool = [
            item('good', 'Google Antigravity 详解 Gemini 4', source='官方',
                 url='https://o.example/good'),
            item('weak', 'Google 云业务季度更新', source='官方', url='https://o.example/weak'),
            item('drift', '上下文漂移如何影响你的 AI Agent', source='官方',
                 url='https://o.example/drift'),
            item('research', 'Calif 发布 Knox DualDAR 漏洞链研究', source='官方',
                 url='https://o.example/research'),
        ]
        related = digest.build_related(anchor, pool, KIND_CFG)
        self.assertEqual([entry['url'] for entry in related], ['https://o.example/good'])
        self.assertEqual(len(related), 1, '宁缺毋滥：不拿泛词候选硬凑到 3 条')

    def test_history_items_reads_newest_first_and_skips_junk(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            with open(os.path.join(tmp, '20261201-0800.json'), 'w', encoding='utf-8') as handle:
                json.dump({'items': [item('h1', 'Claude 历史条目')]}, handle)
            with open(os.path.join(tmp, '20261130-0800.json'), 'w', encoding='utf-8') as handle:
                json.dump({'items': [item('h2', 'Claude 更早的条目')]}, handle)
            with open(os.path.join(tmp, '20261129-0800.json'), 'w', encoding='utf-8') as handle:
                handle.write('{not json')
            with mock.patch.object(digest, 'history_dir', lambda: tmp):
                entries = digest.history_items(limit=2)
        self.assertEqual([entry['id'] for entry in entries], ['h1', 'h2'])


# ── schema ───────────────────────────────────────────────────────────────────
class SchemaTest(unittest.TestCase):
    def test_ai_detail_shape_matches_the_app_contract(self) -> None:
        detail = digest.validate_detail(detail_raw(250, 250, 250), CFG, basis='fullText')
        self.assertEqual(set(detail), {'sections', 'chars', 'basis'})
        for section in detail['sections']:
            self.assertEqual(set(section), {'h', 'p'})
            self.assertLessEqual(len(section['h']), 8)
            self.assertTrue(120 <= len(section['p']) <= 300)
        self.assertIn(detail['basis'], ('fullText', 'summary'))


if __name__ == '__main__':
    unittest.main()
