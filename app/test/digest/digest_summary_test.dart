// 「消息 / 兴趣推送」的中文 AI 摘要：解析容错 + 卡片的两种排法。
//
// 主机侧（`tools/pocket/digest.py`）正在给 `items[]` 加 `aiSummary`，字段可能
// 缺失、可能是 null、`points` 可能不是数组 —— App 这边一律当「没有」，退回
// 原文摘要那条路：不崩、不留白、不摆一张空卡片。
//
// 有摘要时卡片按 标题 → tldr → 要点前三条 → 「来源 · 日期 · N 个要点」排，
// 层级只靠字号 / 颜色 / 留白（没有 emoji、没有装饰、没有渐变色块）。

import 'dart:convert';

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/digest/digest_reader_page.dart';
import 'package:dsh_app/digest/digest_tile.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

/// 主机给的那份摘要：一句话结论 + 四个要点 + 为什么重要。
const _ai = DigestAiSummary(
  tldr: '端侧推理已经能跑 7B，瓶颈从算力换成了内存带宽。',
  points: ['要点一：手机上跑 7B 已经可行', '要点二：量化是主要手段', '要点三：内存带宽仍是瓶颈', '要点四：这只是第四条'],
  why: '决定了下一版 App 要不要把模型内置进来。',
);

/// 「没有这个字段」和「字段是 null」是两回事，用这个哨兵分开测。
const _missing = Object();

Map<String, Object?> _json([Object? aiSummary = _missing]) => {
  'id': 'a',
  'title': '端侧推理的这一条',
  'summary': '原文摘要：手机上跑大模型这件事。',
  'source': 'arXiv',
  'url': 'https://example.com/pocket/a',
  'publishedAt': '2026-11-29T08:00:00Z',
  'tags': ['AI'],
  if (!identical(aiSummary, _missing)) 'aiSummary': aiSummary,
};

/// 走真的那条路：JSON 字符串 → [DigestSnapshot.parse] → 一条内容。
DigestItem _parse([Object? aiSummary = _missing]) => DigestSnapshot.parse(
  jsonEncode({
    'items': [_json(aiSummary)],
  }),
  enabled: true,
).items.single;

DigestItem _item({DigestAiSummary? aiSummary}) => DigestItem(
  id: 'a',
  title: '端侧推理的这一条',
  summary: '原文摘要：手机上跑大模型这件事。',
  source: 'arXiv',
  url: 'https://example.com/pocket/a',
  publishedAt: '2026-11-29T08:00:00Z',
  tags: const ['AI'],
  aiSummary: aiSummary,
);

Widget _app(Widget home) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildLightTheme(),
  locale: AppLocale.zhCN,
  supportedLocales: AppLocale.supported,
  localizationsDelegates: appLocalizationsDelegates,
  home: home,
);

void main() {
  final zh = lookupL10n(AppLocale.zhCN);

  group('解析', () {
    test('a full aiSummary is read field by field', () {
      final item = _parse({
        'tldr': '一句话结论',
        'points': ['要点一', '要点二', '要点三'],
        'why': '为什么重要',
        'lang': 'zh',
        'model': 'qwen3.8-flash',
        'at': '2026-11-30T08:00:00+08:00',
      });

      expect(item.hasAiSummary, isTrue);
      expect(item.aiSummary!.tldr, '一句话结论');
      expect(item.aiSummary!.points, ['要点一', '要点二', '要点三']);
      expect(item.aiSummary!.why, '为什么重要');
    });

    test('points: [] is no points, and the rest of the summary still shows', () {
      final item = _parse({'tldr': '一句话结论', 'points': <Object?>[], 'why': '为什么重要'});

      expect(item.hasAiSummary, isTrue);
      expect(item.aiSummary!.points, isEmpty);
      expect(item.aiSummary!.tldr, '一句话结论');
    });

    test('points: "x" is not an array, so there are no points', () {
      final item = _parse({'tldr': '一句话结论', 'points': 'x', 'why': '为什么重要'});

      expect(item.aiSummary!.points, isEmpty);
      expect(item.aiSummary!.tldr, '一句话结论');
    });

    test('aiSummary: null, missing, or not an object is no summary', () {
      for (final raw in <Object?>[null, _missing, 'x', 42, <Object?>[]]) {
        final item = _parse(raw);
        expect(item.hasAiSummary, isFalse, reason: 'aiSummary: $raw');
        expect(item.aiSummary, isNull);
        expect(item.summary, isNotEmpty, reason: '原文摘要还在，卡片有东西可摆');
      }
    });

    test('a summary with nothing in it is no summary', () {
      // 空数组 / 空串 / 全空白：三个字段都没有，等于主机没给。
      final item = _parse({'tldr': '', 'points': <Object?>[], 'why': '   '});
      expect(item.hasAiSummary, isFalse);
    });

    test('non-string fields and junk points are dropped, not rendered', () {
      final item = _parse({
        'tldr': 42,
        'points': ['好的要点', 7, null, '   ', '另一个好的要点'],
        'why': <String, Object?>{'text': '不是字符串'},
      });

      expect(item.aiSummary!.tldr, isEmpty);
      expect(item.aiSummary!.points, ['好的要点', '另一个好的要点']);
      expect(item.aiSummary!.why, isEmpty);
      expect(item.hasAiSummary, isTrue, reason: '还剩要点，摘要就还在');
    });

    test('a summary that only has why is kept (the reader shows it)', () {
      final item = _parse({'why': '为什么重要'});
      expect(item.hasAiSummary, isTrue);
      expect(item.aiSummary!.tldr, isEmpty);
      expect(item.aiSummary!.points, isEmpty);
      expect(item.aiSummary!.why, '为什么重要');
    });
  });

  group('卡片', () {
    testWidgets('with an aiSummary: only title and one paragraph (tldr)', (tester) async {
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: ListView(
              children: [DigestTile(item: _item(aiSummary: _ai))],
            ),
          ),
        ),
      );

      expect(find.text('端侧推理的这一条'), findsOneWidget);
      expect(find.text(_ai.tldr), findsOneWidget);
      // 列表不摆要点、why 和元信息；这些都在阅读器里。
      for (final point in _ai.points) {
        expect(find.text(point), findsNothing);
      }
      expect(find.text('· '), findsNothing);
      expect(find.textContaining(zh.digestSummaryPointCount(4)), findsNothing);
    });

    testWidgets('without an aiSummary: falls back to the original summary only', (tester) async {
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: ListView(children: [DigestTile(item: _item())]),
          ),
        ),
      );

      expect(find.text('端侧推理的这一条'), findsOneWidget);
      expect(find.text('原文摘要：手机上跑大模型这件事。'), findsOneWidget, reason: '回退到原文摘要，不留空白');
      expect(find.text('· '), findsNothing);
    });

    testWidgets('an empty aiSummary object falls back instead of showing a blank card', (tester) async {
      const empty = DigestAiSummary(tldr: '', points: <String>[], why: '');
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: ListView(
              children: [DigestTile(item: _item(aiSummary: empty))],
            ),
          ),
        ),
      );

      expect(find.text('原文摘要：手机上跑大模型这件事。'), findsOneWidget);
    });

    testWidgets('the page decides the tag, not the item tier', (tester) async {
      final withTier = DigestItem(
        id: 'a',
        title: '标题',
        summary: '摘要',
        source: 'X',
        url: 'https://example.com',
        publishedAt: '2026-12-15T08:00:00+08:00',
        tags: const [],
        tier: 'P1',
      );
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: ListView(children: [DigestTile(item: withTier)]),
          ),
        ),
      );
      expect(find.text(zh.digestTierP1), findsNothing, reason: '没传 tag 就不显示，避免每条都important');
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: ListView(
              children: [DigestTile(item: withTier, tag: 'P1')],
            ),
          ),
        ),
      );
      expect(find.text(zh.digestTierP1), findsOneWidget);
    });

    testWidgets('the card opens the reader, which still shows all points', (tester) async {
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: ListView(
              children: [DigestTile(item: _item(aiSummary: _ai))],
            ),
          ),
        ),
      );

      await tester.tap(find.byType(DigestTile));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(DigestReaderPage), findsOneWidget);
      expect(find.text(_ai.points.last), findsOneWidget);
      expect(find.text(_ai.why), findsOneWidget);
    });
  });

  group('每日简报', () {
    test('parses the issue and keeps the fields the reader needs', () {
      final summary = DigestSummary.parse({
        'schema': 1,
        'id': '20261222-18',
        'at': '2026-12-22T18:15:00+08:00',
        'items': [
          {
            ..._json({
              'tldr': '一句话',
              'points': ['要点'],
              'why': '重要',
            }),
            'feedAt': '2026-12-22T17:00:00+08:00',
            'tags': ['AI'],
            'tier': 'P1',
          },
        ],
      });

      expect(summary.id, '20261222-18');
      expect(summary.at, '2026-12-22T18:15:00+08:00');
      expect(summary.isEmpty, isFalse);
      expect(summary.items.single.title, '端侧推理的这一条');
      expect(summary.items.single.feedAt, '2026-12-22T17:00:00+08:00');
      expect(summary.items.single.tier, 'P1');
      expect(summary.items.single.aiSummary?.tldr, '一句话');
    });

    test('bad or empty issue fields are tolerated', () {
      expect(DigestSummary.parse(null).isEmpty, isTrue);
      expect(DigestSummary.parse({'id': 'x', 'at': 42, 'items': 'nope'}).isEmpty, isTrue);
      final bad = DigestSummary.parse({
        'id': 5,
        'at': null,
        'items': [null, 'x', 1],
      });
      expect(bad.id, isEmpty);
      expect(bad.items, isEmpty);
    });
  });
}
