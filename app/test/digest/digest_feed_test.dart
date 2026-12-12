// 消息页是一条流：最新一批在上面，往下滑按批次接上 history/ 里的旧内容 ——
// 不再有单独的「推送历史」页，也不需要用户先点进某个入口。
//
// 这里守住三件事：
//   1. 滑到底会把更早的批次接在同一张列表里（当前批次不会重复出现）；
//   2. 全部翻完后底部只说一句「已经是全部历史了」，不会假装还有更多；
//   3. 某一批加载失败时，底部给一行可点的重试，已经看到的内容不受影响。

import 'dart:convert';

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/digest/digest_page.dart';
import 'package:dsh_app/digest/digest_reader_page.dart';
import 'package:dsh_app/digest/digest_read_state.dart';
import 'package:dsh_app/digest/digest_tile.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _feedDirectory = 'https://feed.example/pocket/secret/';
const _feedUrl = '${_feedDirectory}digest.json';

/// 当前这一批：30 条，一屏放不下 —— 保证首屏不会自动把历史也填进来。
Map<String, Object?> _snapshot() => {
  'generatedAt': '2026-12-10T06:18:20+08:00',
  'items': [
    for (var i = 0; i < 30; i++)
      {
        'id': 'new-$i',
        'title': '最新的一条 $i',
        'summary': '摘要 $i',
        'source': 'X',
        'url': 'https://example.com/new/$i',
        'publishedAt': '2026-12-10T05:00:00Z',
        'tags': const ['AI'],
      },
  ],
};

/// 索引里的第一批就是当前这一批（id 相同），必须被跳过。
String _index() => jsonEncode({
  'batches': [
    {'id': '20261210-0618', 'at': '2026-12-10T06:18:20+08:00', 'count': 30, 'titles': ['最新的一条 0']},
    {'id': '20261209-1800', 'at': '2026-12-09T18:00:00+08:00', 'count': 2, 'titles': ['更早的一条', '再早一条']},
    {'id': '20261209-1200', 'at': '2026-12-09T12:00:00+08:00', 'count': 1, 'titles': ['最老的一条']},
  ],
});

String _batch(String id) => jsonEncode({
  'generatedAt': '2026-12-09T18:00:00+08:00',
  'items': [
    if (id == '20261209-1800') ...[
      {'id': 'old-1', 'title': '更早的一条', 'url': 'https://example.com/old/1'},
      {'id': 'old-2', 'title': '再早一条', 'url': 'https://example.com/old/2'},
    ] else
      {'id': 'old-3', 'title': '最老的一条', 'url': 'https://example.com/old/3'},
  ],
});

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

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DigestReadStore.forgetPending();
    DigestApi.native = false;
    DigestApi.feedUrl = _feedUrl;
    DigestApi.forgetCached();
    DigestApi.jsonFetcher = (url) async {
      if (url == _feedUrl) return jsonEncode(_snapshot());
      if (url.endsWith('history/index.json')) return _index();
      if (url.endsWith('history/20261209-1800.json')) return _batch('20261209-1800');
      if (url.endsWith('history/20261209-1200.json')) return _batch('20261209-1200');
      throw StateError('unexpected url $url');
    };
  });

  tearDown(() {
    DigestApi.native = wasNative;
    DigestApi.jsonFetcher = null;
    DigestApi.forgetCached();
  });

  Future<void> pumpPage(WidgetTester tester) async {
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

  testWidgets('scrolling past the newest batch appends older batches in place', (tester) async {
    await pumpPage(tester);

    expect(find.text('最新的一条 0'), findsOneWidget);
    expect(find.text('更早的一条'), findsNothing, reason: '首屏只有最新一批');
    expect(find.byType(DigestTile), findsWidgets);
    // 批次之间的分界：最新一批有自己的头和未读数（30 条都没读）。
    expect(find.byKey(const ValueKey('digest-batch-20261210-0618')), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-batch-unread-20261210-0618')), findsOneWidget);
    expect(find.text(zh.digestBatchUnread(30)), findsOneWidget);
    // 未读圆点：这一条还没打开过。
    expect(find.byKey(const ValueKey('digest-unread-new-0')), findsOneWidget);

    await scrollToBottom(tester);

    expect(find.text('更早的一条'), findsOneWidget);
    expect(find.text('最老的一条'), findsOneWidget);
    expect(find.text(zh.digestEndOfHistory), findsOneWidget);
    // 每一批都有自己的日期头；更早的两批也各有一条。
    expect(find.byKey(const ValueKey('digest-batch-20261209-1800')), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-batch-20261209-1200')), findsOneWidget);
    // 当前这一批不会被历史那一份重复接一遍。
    expect(find.text('最新的一条 0'), findsNothing, reason: '滑到底后顶部那批已经滚出屏幕');
  });

  testWidgets('read state survives leaving and reopening the page', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('最新的一条 0'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(_app(const SizedBox()));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(const DigestPage()));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('digest-unread-new-0')), findsNothing);
  });

  testWidgets('opening an item marks it read and the unread count drops', (tester) async {
    await pumpPage(tester);

    expect(find.byKey(const ValueKey('digest-unread-new-0')), findsOneWidget);
    expect(find.text(zh.digestBatchUnread(30)), findsOneWidget);

    await tester.tap(find.text('最新的一条 0'));
    await tester.pumpAndSettle();
    // 阅读器打开了（摘要页），返回后那一条是已读。
    expect(find.byType(DigestReaderPage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('digest-unread-new-0')), findsNothing);
    expect(find.text(zh.digestBatchUnread(29)), findsOneWidget);
    expect(find.text(zh.digestBatchUnread(30)), findsNothing);
  });

  testWidgets('a failed batch leaves what is on screen and offers a retry', (tester) async {
    final original = DigestApi.jsonFetcher!;
    DigestApi.jsonFetcher = (url) async {
      if (url.endsWith('history/20261209-1800.json')) throw StateError('offline');
      return original(url);
    };

    await pumpPage(tester);
    await scrollToBottom(tester);

    expect(find.text(zh.digestLoadMoreFailed), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-more-retry')), findsOneWidget);
    expect(find.text('最新的一条 0'), findsNothing);
    expect(find.text('更早的一条'), findsNothing, reason: '这一批没拿到，就不摆半份');

    DigestApi.jsonFetcher = original;
    await tester.tap(find.byKey(const ValueKey('digest-more-retry')));
    await tester.pumpAndSettle();
    expect(find.text('更早的一条'), findsOneWidget);
  });
}
