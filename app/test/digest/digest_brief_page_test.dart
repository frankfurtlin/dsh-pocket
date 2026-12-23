// 消息页的每日简报：默认只铺最新一份 top 8；未读只算简报和其后的 P0；
// 其余内容进「全部历史」且不画未读点；「今天看完了」可撤销，刷新/重启后
// 仍记得。简报不可用时退回原来的时间线（由 digest_page_test 守着）。

import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/digest/digest_page.dart';
import 'package:dsh_app/digest/digest_read_state.dart';
import 'package:dsh_app/digest/digest_reader_page.dart';
import 'package:dsh_app/digest/digest_tile.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _dir = 'https://feed.example/pocket/secret/';
const _feedUrl = '${_dir}digest.json';
const _summaryId = '20261222-18';
final _now = DateTime.now().toUtc();
final _summaryAt = _now.subtract(const Duration(hours: 2));
final _briefAt = _summaryAt.subtract(const Duration(minutes: 30)).toIso8601String();
final _oldAt = _summaryAt.subtract(const Duration(hours: 8)).toIso8601String();

Map<String, Object?> _item(
  String id,
  String title, {
  String? feedAt,
  String tier = 'P2',
  double rank = 0.5,
  int index = 0,
}) => {
  'id': id,
  'title': title,
  'summary': '原文摘要 $title',
  'source': 'X',
  'url': 'https://example.com/$id',
  'publishedAt': feedAt ?? _briefAt,
  'tags': const ['AI'],
  'tier': tier,
  'rank': rank,
  'score': 20 - index,
  'feedAt': feedAt ?? _briefAt,
  'aiSummary': {
    'tldr': 'AI $title',
    'points': ['要点 $id', '要点二'],
    'why': '为什么',
  },
};

String _summaryJson(List<Map<String, Object?>> items) =>
    jsonEncode({'schema': 1, 'id': _summaryId, 'at': _summaryAt.toIso8601String(), 'items': items});

String _timeline(List<Map<String, Object?>> items, {String? next, bool more = false}) =>
    jsonEncode({'ok': true, 'items': items, 'nextCursor': next, 'hasMore': more});

Widget _app() => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildLightTheme(),
  locale: AppLocale.zhCN,
  supportedLocales: AppLocale.supported,
  localizationsDelegates: appLocalizationsDelegates,
  home: const DigestPage(),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final zh = lookupL10n(AppLocale.zhCN);
  final wasNative = DigestApi.native;

  final brief = [_item('b0', '简报第一条', tier: 'P1'), _item('b1', '简报第二条'), _item('b2', '简报第三条')];
  final breaking = _item('p0', '简报后的突发', feedAt: _now.toIso8601String(), tier: 'P0');
  final archive = [_item('a0', '归档第一条', feedAt: _oldAt), _item('a1', '归档第二条', feedAt: _oldAt)];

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

  void installFetcher({List<Map<String, Object?>>? timeline}) {
    DigestApi.jsonFetcher = (url) async {
      if (url.endsWith('/summary.json')) return _summaryJson(brief);
      if (url.contains('/timeline')) return _timeline(timeline ?? [...brief, breaking, ...archive]);
      if (url == _feedUrl) {
        return jsonEncode({
          'generatedAt': _now.toIso8601String(),
          'items': [...brief, breaking, ...archive],
        });
      }
      throw StateError('unexpected $url');
    };
  }

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
  }

  testWidgets('the daily brief is the default; the archive waits behind its toggle', (tester) async {
    installFetcher();
    await pump(tester);

    expect(find.byKey(const ValueKey('digest-brief-title')), findsOneWidget);
    expect(find.text(zh.digestBriefTitle), findsOneWidget);
    expect(find.text('简报第一条'), findsOneWidget);
    expect(find.text('简报第二条'), findsOneWidget);
    expect(find.text('简报第三条'), findsOneWidget);
    expect(find.text('简报后的突发'), findsOneWidget, reason: '简报之后的 P0 单独置顶');
    expect(find.text('归档第一条'), findsNothing, reason: '其余内容默认归档，不铺满首屏');
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-unread-p0')), findsOneWidget);
    expect(find.byType(DigestTile), findsNWidgets(4));

    await tester.ensureVisible(find.byKey(const ValueKey('digest-brief-history-toggle')));
    await tester.tap(find.byKey(const ValueKey('digest-brief-history-toggle')));
    await tester.pumpAndSettle();

    expect(find.text('归档第一条'), findsOneWidget);
    expect(find.text('归档第二条'), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-unread-a0')), findsNothing, reason: '归档内容不再算未读');
  });

  testWidgets('opening a brief item clears its dot even though the archive watermark is later', (tester) async {
    installFetcher();
    await pump(tester);

    expect(find.byKey(const ValueKey('digest-unread-b0')), findsOneWidget);
    await tester.tap(find.text('简报第一条'));
    await tester.pumpAndSettle();
    expect(find.byType(DigestReaderPage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNothing);
    expect(find.byKey(const ValueKey('digest-brief-done')), findsOneWidget, reason: '其他简报条目仍未读');
  });

  testWidgets('showing a brief tells Android that issue is already seen', (tester) async {
    const channel = MethodChannel('top.frankfurtlin.dshfusion/digest');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final marked = <String?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'load':
          return {'url': _feedUrl, 'enabled': true, 'json': ''};
        case 'markSummarySeen':
          marked.add(call.arguments as String?);
          return null;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    DigestApi.native = true;
    installFetcher();
    await pump(tester);
    await tester.pump();

    // 后台不再为这一版补「每日简报」通知；页面进入时已经告知原生侧。
    expect(marked, contains(_summaryId));
  });

  testWidgets('Done for today clears the brief and breaking, and Undo restores them', (tester) async {
    installFetcher();
    await pump(tester);
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-unread-p0')), findsOneWidget);

    // Loading a brief moves the archive watermark to the brief's timestamp;
    // the brief itself stays unread (it is not covered by that watermark).
    final initialPrefs = await SharedPreferences.getInstance();
    final initialThrough = initialPrefs.getString(DigestReadStore.throughKey);
    expect(DateTime.parse(initialThrough!), _summaryAt);

    await tester.tap(find.byKey(const ValueKey('digest-brief-done')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNothing);
    expect(find.byKey(const ValueKey('digest-unread-p0')), findsNothing);
    expect(find.byKey(const ValueKey('digest-brief-done')), findsNothing);
    expect(find.text(zh.digestBriefDoneToast), findsOneWidget);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(DigestReadStore.doneKey), _summaryId);
    final through = prefs.getString(DigestReadStore.throughKey);
    expect(through, isNotNull);
    expect(DateTime.parse(through!).isAfter(_summaryAt), isTrue, reason: '看完后水位线推进到当前时刻');

    await tester.tap(find.text(zh.digestBriefUndo));
    await tester.pump();

    expect(find.byKey(const ValueKey('digest-unread-b0')), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-unread-p0')), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-brief-done')), findsOneWidget);
  });

  testWidgets('Done for today survives a re-entry without the in-memory cache', (tester) async {
    installFetcher();
    await pump(tester);

    await tester.tap(find.byKey(const ValueKey('digest-brief-done')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    DigestApi.forgetCached();
    installFetcher();
    await pump(tester);

    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNothing);
    expect(find.byKey(const ValueKey('digest-brief-done')), findsNothing);
  });

  testWidgets('a cached brief paints before the fresh requests return', (tester) async {
    installFetcher();
    await pump(tester);
    expect(find.text('简报第一条'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    final never = Completer<String>();
    DigestApi.jsonFetcher = (url) => never.future;
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app());
    await tester.pump();

    expect(find.byKey(const ValueKey('digest-brief-title')), findsOneWidget);
    expect(find.text('简报第一条'), findsOneWidget);
  });
}
