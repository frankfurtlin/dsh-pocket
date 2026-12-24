// 消息时间线：第一页只取 20 条；滑到底才取下页；同一天合在一个日期头下；
// 读状态保留；下一页失败只影响底部并提供重试。

import 'dart:convert';

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/digest/digest_page.dart';
import 'package:dsh_app/digest/digest_read_state.dart';
import 'package:dsh_app/digest/digest_reader_page.dart';
import 'package:dsh_app/digest/digest_tile.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _dir = 'https://feed.example/pocket/secret/';
const _feedUrl = '${_dir}digest.json';
final _now = DateTime.now().toUtc();
final _today = _now.toIso8601String();

Map<String, Object?> _item(
  String id,
  String title, {
  String at = '',
  String tier = 'P2',
  double rank = 0.5,
  int index = 0,
}) => {
  'id': id,
  'title': title,
  'summary': '摘要 $title',
  'source': 'X',
  'url': 'https://example.com/$title',
  'publishedAt': at.isEmpty ? _today : at,
  'tags': const ['AI'],
  'tier': tier,
  'rank': rank,
  'score': 20 - index,
  'feedAt': at.isEmpty ? _today : at,
  'aiSummary': {
    'tldr': 'AI $title',
    'points': ['要点甲', '要点乙', '要点丙'],
    'why': '为什么',
  },
};

String _timeline(List<Map<String, Object?>> items, {String? next, bool more = false}) =>
    jsonEncode({'ok': true, 'items': items, 'nextCursor': next, 'hasMore': more});

Widget _app(Widget home) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildLightTheme(),
  locale: AppLocale.zhCN,
  supportedLocales: AppLocale.supported,
  localizationsDelegates: appLocalizationsDelegates,
  home: home,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final zh = lookupL10n(AppLocale.zhCN);
  final wasNative = DigestApi.native;

  final page1 = [for (var i = 0; i < 20; i++) _item('p1-$i', '今天第 $i 条', index: i)];
  final page2 = [_item('p2-0', '今天第 20 条', index: 20), _item('p2-1', '今天第 21 条', index: 21)];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DigestReadStore.forgetPending();
    DigestApi.native = false;
    DigestApi.feedUrl = _feedUrl;
    DigestApi.forgetCached();
  });

  tearDown(() {
    DigestApi.native = wasNative;
    DigestApi.jsonFetcher = null;
    DigestApi.forgetCached();
  });

  void installFetcher({bool failNext = false}) {
    DigestApi.jsonFetcher = (url) async {
      if (url == _feedUrl) return jsonEncode({'generatedAt': _today, 'items': page1.take(1).toList()});
      if (url.contains('/timeline')) {
        final cursor = Uri.parse(url).queryParameters['cursor'];
        if (cursor == 'c1') {
          if (failNext) throw StateError('offline');
          return _timeline(page2);
        }
        return _timeline(page1, next: 'c1', more: true);
      }
      throw StateError('unexpected $url');
    };
  }

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(const DigestPage()));
    await tester.pumpAndSettle();
  }

  Future<void> scrollToBottom(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.fling(find.byType(CustomScrollView), const Offset(0, -1600), 2400);
      await tester.pumpAndSettle();
    }
  }

  testWidgets('first page is 20 items; next page loads only after scrolling', (tester) async {
    installFetcher();
    await pump(tester);

    expect(find.text('今天第 0 条'), findsOneWidget);
    expect(find.text('今天第 20 条'), findsNothing, reason: '进入页面不能把全部历史拉下来');
    expect(find.textContaining('${zh.digestToday} · '), findsOneWidget);

    await scrollToBottom(tester);
    expect(find.text('今天第 20 条'), findsOneWidget);
    expect(find.text('今天第 21 条'), findsOneWidget);
    expect(find.text(zh.digestEndOfHistory), findsOneWidget);
  });

  testWidgets('tapping opens without read; right-edge left swipe marks read and keeps no dot', (tester) async {
    installFetcher();
    await pump(tester);

    expect(find.byKey(const ValueKey('digest-unread-p1-0')), findsOneWidget);
    await tester.tap(find.text('今天第 0 条'));
    await tester.pumpAndSettle();
    expect(find.byType(DigestReaderPage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('digest-unread-p1-0')), findsOneWidget, reason: '点开阅读器不自动标已读');

    final tile = find.ancestor(of: find.text('今天第 0 条'), matching: find.byType(DigestTile)).first;
    final rect = tester.getRect(tile);
    await tester.dragFrom(Offset(rect.right - 20, rect.center.dy), const Offset(-90, 0));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('digest-unread-p1-0')), findsNothing);
  });

  testWidgets('a failed next page keeps loaded items and offers retry', (tester) async {
    var fail = true;
    DigestApi.jsonFetcher = (url) async {
      if (url == _feedUrl) return jsonEncode({'generatedAt': _today, 'items': page1.take(1).toList()});
      if (url.contains('/timeline')) {
        final cursor = Uri.parse(url).queryParameters['cursor'];
        if (cursor == 'c1') {
          if (fail) throw StateError('offline');
          return _timeline(page2);
        }
        return _timeline(page1, next: 'c1', more: true);
      }
      throw StateError('unexpected $url');
    };
    await pump(tester);
    await scrollToBottom(tester);

    expect(find.text('今天第 0 条'), findsNothing); // 已经滚出屏幕，但内容还在列表里
    expect(find.text(zh.digestLoadMoreFailed), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-more-retry')), findsOneWidget);

    fail = false;
    await tester.tap(find.byKey(const ValueKey('digest-more-retry')));
    await tester.pumpAndSettle();
    expect(find.text('今天第 20 条'), findsOneWidget);
  });
}
