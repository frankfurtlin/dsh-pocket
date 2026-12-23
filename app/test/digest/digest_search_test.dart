// 搜索页：输入关键词后走服务端 search 分页接口，结果也只显示标题 + 摘要。

import 'dart:convert';

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/digest/digest_read_state.dart';
import 'package:dsh_app/digest/digest_search_page.dart';
import 'package:dsh_app/digest/digest_tile.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _dir = 'https://feed.example/pocket/secret/';

Map<String, Object?> _item(String id, String title) => {
  'id': id,
  'title': title,
  'summary': '原文摘要 $title',
  'source': 'X',
  'url': 'https://example.com/$id',
  'publishedAt': '2026-12-17T08:00:00+08:00',
  'tags': const ['AI'],
  'feedAt': '2026-12-17T22:22:00+08:00',
  'aiSummary': {
    'tldr': 'AI 摘要 $title',
    'points': ['要点一', '要点二', '要点三'],
    'why': '为什么',
  },
};

Widget _app() => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildLightTheme(),
  locale: AppLocale.zhCN,
  supportedLocales: AppLocale.supported,
  localizationsDelegates: appLocalizationsDelegates,
  home: const DigestSearchPage(),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final wasNative = DigestApi.native;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DigestApi.native = false;
    DigestApi.feedUrl = '${_dir}digest.json';
    DigestApi.forgetCached();
  });

  tearDown(() {
    DigestApi.native = wasNative;
    DigestApi.jsonFetcher = null;
    DigestApi.forgetCached();
  });

  testWidgets('typing searches the server and renders title + summary per result', (tester) async {
    DigestApi.jsonFetcher = (url) async {
      if (!url.contains('/search')) throw StateError('unexpected $url');
      final query = Uri.parse(url).queryParameters['q'];
      expect(query, 'OpenAI');
      return jsonEncode({
        'ok': true,
        'items': [_item('a', 'OpenAI 发布新模型')],
        'hasMore': false,
        'nextOffset': null,
      });
    };
    await tester.pumpWidget(_app());
    await tester.enterText(find.byKey(const ValueKey('digest-search-field')), 'OpenAI');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(find.text('OpenAI 发布新模型'), findsOneWidget);
    expect(find.text('AI 摘要 OpenAI 发布新模型'), findsOneWidget);
    expect(find.text('要点一'), findsNothing);
    expect(find.byType(DigestTile), findsOneWidget);
  });

  testWidgets('empty query shows the hint instead of firing a request', (tester) async {
    DigestApi.jsonFetcher = (url) async => throw StateError('should not search: $url');
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    expect(find.text(lookupL10n(AppLocale.zhCN).digestSearchEmpty), findsOneWidget);
  });

  testWidgets('a result older than the read watermark keeps no unread dot', (tester) async {
    SharedPreferences.setMockInitialValues({DigestReadStore.throughKey: DateTime.utc(2026, 12, 18).toIso8601String()});
    DigestApi.jsonFetcher = (url) async {
      if (!url.contains('/search')) throw StateError('unexpected $url');
      return jsonEncode({
        'ok': true,
        'items': [_item('a', '很久以前的文章')],
        'hasMore': false,
        'nextOffset': null,
      });
    };
    await tester.pumpWidget(_app());
    await tester.enterText(find.byKey(const ValueKey('digest-search-field')), '旧文');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(find.text('很久以前的文章'), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-unread-a')), findsNothing);
  });

  testWidgets('a current brief result stays unread even under the legacy watermark', (tester) async {
    final through = DateTime.utc(2026, 12, 18);
    SharedPreferences.setMockInitialValues({
      DigestReadStore.throughKey: through.toIso8601String(),
    });
    DigestApi.rememberSummary(
      DigestSummary(
        id: '20261217-18',
        at: '2026-12-17T18:15:00+08:00',
        items: [DigestItem.fromJson(_item('a', '当前简报这条'))!],
      ),
    );
    DigestApi.jsonFetcher = (url) async {
      if (!url.contains('/search')) throw StateError('unexpected $url');
      return jsonEncode({
        'ok': true,
        'items': [_item('a', '当前简报这条')],
        'hasMore': false,
        'nextOffset': null,
      });
    };
    await tester.pumpWidget(_app());
    await tester.enterText(find.byKey(const ValueKey('digest-search-field')), '当前');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('digest-unread-a')), findsOneWidget, reason: '旧水位线不能替当前简报做已读');
  });

  testWidgets('a done current brief result stays read in search', (tester) async {
    SharedPreferences.setMockInitialValues({
      DigestReadStore.throughKey: DateTime.utc(2026, 12, 18).toIso8601String(),
      DigestReadStore.doneKey: '20261217-18',
    });
    DigestApi.rememberSummary(
      DigestSummary(
        id: '20261217-18',
        at: '2026-12-17T18:15:00+08:00',
        items: [DigestItem.fromJson(_item('a', '当前简报这条'))!],
      ),
    );
    DigestApi.jsonFetcher = (url) async {
      if (!url.contains('/search')) throw StateError('unexpected $url');
      return jsonEncode({
        'ok': true,
        'items': [_item('a', '当前简报这条')],
        'hasMore': false,
        'nextOffset': null,
      });
    };
    await tester.pumpWidget(_app());
    await tester.enterText(find.byKey(const ValueKey('digest-search-field')), '当前');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('digest-unread-a')), findsNothing);
  });
}
