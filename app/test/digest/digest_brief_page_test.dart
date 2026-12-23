// 消息页：每日简报仍钉在顶部；下面始终按日期铺全部消息，可按某一天筛选。
// 只有手动点开或「今天看完了」才标已读，加载/归档/旧水位线不会把没看过的
// 消息当已读；「今天看完了」只清简报和之后的 P0，可撤销。
// 简报不可用时退回原来的时间线（由 digest_page_test 守着）。

import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/digest/digest_page.dart';
import 'package:dsh_app/digest/digest_read_state.dart';
import 'package:dsh_app/digest/digest_reader_page.dart';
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
final _twoDaysAgo = DateTime.now().subtract(const Duration(days: 2)).toUtc().toIso8601String();

String _localDay(String iso) {
  final day = DateTime.parse(iso).toLocal();
  return '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';
}

String _todayQuery() => _localDay(DateTime.now().toIso8601String());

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
  final early = _item('e0', '前天的消息', feedAt: _twoDaysAgo);
  final all = [...brief, breaking, ...archive, early];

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

  List<String?> installFetcher({List<Map<String, Object?>>? timeline}) {
    final dates = <String?>[];
    final items = timeline ?? all;
    DigestApi.jsonFetcher = (url) async {
      if (url.endsWith('/summary.json')) return _summaryJson(brief);
      if (url.contains('/timeline')) {
        final date = Uri.parse(url).queryParameters['date'];
        dates.add(date);
        final selected = date == null
            ? items
            : [
                for (final item in items)
                  if (_localDay(item['feedAt'] as String) == date) item,
              ];
        return _timeline(selected);
      }
      if (url == _feedUrl) {
        return jsonEncode({'generatedAt': _now.toIso8601String(), 'items': items});
      }
      throw StateError('unexpected $url');
    };
    return dates;
  }

  Future<void> pump(WidgetTester tester, {Size physical = const Size(1080, 6000)}) async {
    tester.view.physicalSize = physical;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
  }

  testWidgets('the brief stays on top and all messages are date-grouped below it', (tester) async {
    installFetcher();
    await pump(tester);

    expect(find.byKey(const ValueKey('digest-brief-title')), findsOneWidget);
    expect(find.text(zh.digestBriefTitle), findsOneWidget);
    expect(find.text(zh.digestAllMessages), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-date-filter')), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-brief-history-toggle')), findsNothing);

    // 简报和它之后的 P0 在上面；全部消息列表会把它们再列一次。
    expect(find.text('简报第一条'), findsNWidgets(2));
    expect(find.text('简报后的突发'), findsNWidgets(2));
    expect(find.text('归档第一条'), findsOneWidget);
    expect(find.text('归档第二条'), findsOneWidget);
    expect(find.text('前天的消息'), findsOneWidget);
    expect(find.textContaining('${zh.digestToday} · '), findsWidgets);
    expect(find.text(zh.digestEndOfHistory), findsOneWidget);

    // 归档不再自动变已读；圆点和手动点开的消息一起按真实状态显示。
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNWidgets(2));
    expect(find.byKey(const ValueKey('digest-unread-p0')), findsNWidgets(2));
    expect(find.byKey(const ValueKey('digest-unread-a0')), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-unread-e0')), findsOneWidget);
  });

  testWidgets('the date filter narrows the messages but keeps the brief above', (tester) async {
    final dates = installFetcher();
    await pump(tester);
    expect(find.text('前天的消息'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('digest-date-filter')));
    await tester.pumpAndSettle();
    final localizations = MaterialLocalizations.of(tester.element(find.byType(DigestPage)));
    await tester.tap(find.widgetWithText(TextButton, localizations.okButtonLabel));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('digest-date-clear')), findsOneWidget);
    expect(find.text('前天的消息'), findsNothing);
    expect(find.text('简报后的突发'), findsWidgets, reason: '筛选只动下面的全部消息；简报和当日突发还在');
    expect(find.text(zh.digestBriefTitle), findsOneWidget);
    expect(dates.last, _todayQuery());

    await tester.tap(find.byKey(const ValueKey('digest-date-clear')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('digest-date-clear')), findsNothing);
    expect(find.text('前天的消息'), findsOneWidget);
    expect(dates.last, isNull);
  });

  testWidgets('opening a brief item clears its dots in the brief and in the full list', (tester) async {
    installFetcher();
    await pump(tester);

    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNWidgets(2));
    await tester.tap(find.text('简报第一条').first);
    await tester.pumpAndSettle();
    expect(find.byType(DigestReaderPage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNothing);
    expect(find.byKey(const ValueKey('digest-brief-done')), findsOneWidget, reason: '其他简报条目仍未读');
  });

  testWidgets('opening an unimportant message clears only its own dots', (tester) async {
    installFetcher();
    await pump(tester);

    expect(find.byKey(const ValueKey('digest-unread-a0')), findsOneWidget);
    await tester.tap(find.text('归档第一条'));
    await tester.pumpAndSettle();
    expect(find.byType(DigestReaderPage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('digest-unread-a0')), findsNothing);
    expect(find.byKey(const ValueKey('digest-unread-a1')), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNWidgets(2));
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

  testWidgets('Done for today clears the brief and the P0 after it, but not unread history', (tester) async {
    installFetcher();
    await pump(tester, physical: const Size(1080, 2400));
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsWidgets);
    expect(find.byKey(const ValueKey('digest-unread-p0')), findsWidgets);
    expect(await const DigestReadStore().load(), isEmpty);

    final initialPrefs = await SharedPreferences.getInstance();
    expect(initialPrefs.getString(DigestReadStore.throughKey), isNull, reason: '加载简报不再推进旧水位线');

    await tester.tap(find.byKey(const ValueKey('digest-brief-done')));
    for (var i = 0; i < 20 && find.text(zh.digestBriefDoneToast).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // Let the SnackBar finish entering so its action is hit-testable.
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNothing);
    expect(find.byKey(const ValueKey('digest-unread-p0')), findsNothing);
    expect(find.byKey(const ValueKey('digest-brief-done')), findsNothing);
    expect(find.text(zh.digestBriefDoneToast), findsOneWidget);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(DigestReadStore.doneKey), _summaryId);
    expect(prefs.getString(DigestReadStore.throughKey), isNull, reason: '完成今天也不动旧水位线');
    final read = await const DigestReadStore().load();
    expect(read, containsAll(['b0', 'p0']));
    expect(read, isNot(contains('a0')), reason: '今天看完不动没看过的历史');
    expect(read, isNot(contains('e0')));

    await tester.tap(find.text(zh.digestBriefUndo));
    await tester.pump();

    expect(find.byKey(const ValueKey('digest-unread-b0')), findsWidgets);
    expect(find.byKey(const ValueKey('digest-unread-p0')), findsWidgets);
    expect(find.byKey(const ValueKey('digest-brief-done')), findsOneWidget);
    expect(await const DigestReadStore().load(), isNot(contains('b0')));
    expect(await const DigestReadStore().load(), isNot(contains('p0')));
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
    expect(find.byKey(const ValueKey('digest-unread-a0')), findsOneWidget);
  });

  testWidgets('legacy auto-read history stays read, but the current brief does not', (tester) async {
    SharedPreferences.setMockInitialValues({DigestReadStore.throughKey: _summaryAt.toIso8601String()});
    installFetcher();
    await pump(tester);

    // 旧水位线覆盖的归档保持历史状态；它不能把当前简报算成已读。
    expect(find.byKey(const ValueKey('digest-unread-a0')), findsNothing);
    expect(find.byKey(const ValueKey('digest-unread-e0')), findsNothing);
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNWidgets(2));
    expect(find.byKey(const ValueKey('digest-unread-p0')), findsNWidgets(2));
    expect(find.byKey(const ValueKey('digest-brief-done')), findsOneWidget);
  });

  testWidgets('a cached brief paints before the fresh requests return', (tester) async {
    installFetcher();
    await pump(tester);
    expect(find.text('简报第一条'), findsWidgets);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    final never = Completer<String>();
    DigestApi.jsonFetcher = (url) => never.future;
    tester.view.physicalSize = const Size(1080, 6000);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app());
    await tester.pump();

    expect(find.byKey(const ValueKey('digest-brief-title')), findsOneWidget);
    expect(find.text('简报第一条'), findsWidgets);
  });
}
