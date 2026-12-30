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
final _summaryAt = _now.subtract(const Duration(minutes: 1));
final _briefAt = _now.toIso8601String();
final _todayLocal = DateTime.now();
final _todayDate = DateTime(_todayLocal.year, _todayLocal.month, _todayLocal.day);
final _yesterdayDate = _todayDate.subtract(const Duration(days: 1));

String _localDayAt(int daysAgo, {int hour = 12}) {
  final day = _todayDate.subtract(Duration(days: daysAgo));
  return DateTime(day.year, day.month, day.day, hour).toUtc().toIso8601String();
}

final _oldAt = _localDayAt(1);
final _twoDaysAgo = _localDayAt(2);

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

Widget _app({DateTime? now}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildLightTheme(),
  locale: AppLocale.zhCN,
  supportedLocales: AppLocale.supported,
  localizationsDelegates: appLocalizationsDelegates,
  home: DigestPage(now: now),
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

  Future<void> revealAction(WidgetTester tester, Finder text) async {
    final tile = find.ancestor(of: text, matching: find.byType(DigestTile)).first;
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    final rect = tester.getRect(tile);
    await tester.dragFrom(rect.center, const Offset(-120, 0));
    await tester.pumpAndSettle();
  }

  testWidgets('defaults to today, with the daily brief on top and collapsible', (tester) async {
    final dates = installFetcher();
    await pump(tester);

    expect(dates.first, _todayQuery(), reason: '首屏只查询当天');
    expect(find.byKey(const ValueKey('digest-brief-title')), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-brief-toggle')), findsOneWidget);
    expect(find.text(zh.digestBriefTitle), findsOneWidget);
    expect(find.text(zh.digestAllMessages), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-date-filter')), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-brief-history-toggle')), findsNothing);

    // 当天：简报、当天突发和它们的完整消息列表；昨天 / 前天默认不出现。
    expect(find.text('简报第一条'), findsNWidgets(2));
    expect(find.text('简报后的突发'), findsNWidgets(2));
    expect(find.text('归档第一条'), findsNothing);
    expect(find.text('归档第二条'), findsNothing);
    expect(find.text('前天的消息'), findsNothing);
    expect(find.textContaining('${zh.digestToday} · '), findsWidgets);

    // 归档不再自动变已读；圆点和手动点开的消息一起按真实状态显示。
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNWidgets(2));
    expect(find.byKey(const ValueKey('digest-unread-p0')), findsNWidgets(2));
    expect(find.byKey(const ValueKey('digest-brief-done')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('digest-brief-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('简报第一条'), findsOneWidget, reason: '折叠只收起顶部简报，下面当天全部消息还在');
    expect(find.text('简报后的突发'), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-brief-title')), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-brief-done')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('digest-brief-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('简报第一条'), findsNWidgets(2));
    expect(find.byKey(const ValueKey('digest-brief-done')), findsOneWidget);
  });

  testWidgets('the daily brief is hidden when it was generated on an earlier day', (tester) async {
    final now = DateTime(2026, 12, 31, 0, 6);
    final yesterdayAt = DateTime(2026, 12, 30, 18, 15).toUtc().toIso8601String();
    final stale = [_item('s0', '昨天的每日简报', feedAt: DateTime(2026, 12, 30, 17).toUtc().toIso8601String())];
    final dates = <String?>[];
    DigestApi.jsonFetcher = (url) async {
      if (url.endsWith('/summary.json')) {
        return jsonEncode({'schema': 1, 'id': '20261230-18', 'at': yesterdayAt, 'items': stale});
      }
      if (url.contains('/timeline')) {
        dates.add(Uri.parse(url).queryParameters['date']);
        return _timeline(const []);
      }
      if (url == _feedUrl) return jsonEncode({'generatedAt': now.toUtc().toIso8601String(), 'items': const []});
      throw StateError('unexpected $url');
    };

    tester.view.physicalSize = const Size(1080, 6000);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(now: now));
    await tester.pumpAndSettle();

    expect(dates, ['2026-12-31'], reason: '仍按今天查询时间线');
    expect(find.byKey(const ValueKey('digest-brief-toggle')), findsNothing, reason: '昨天的简报不能当成今天的简报');
    expect(find.text('昨天的每日简报'), findsNothing);
    expect(find.byKey(const ValueKey('digest-brief-pending')), findsOneWidget);
    expect(find.text(zh.digestBriefPending), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-brief-done')), findsNothing);
    expect(find.text(zh.digestAllMessages), findsOneWidget);
    expect(find.text(zh.digestDateEmptyTitle), findsOneWidget);
  });

  testWidgets('tapping a date queries it and closes the picker with no confirm', (tester) async {
    final dates = installFetcher();
    await pump(tester);
    expect(find.text('归档第一条'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('digest-date-filter')));
    await tester.pumpAndSettle();
    expect(find.byType(CalendarDatePicker), findsOneWidget);
    final localizations = MaterialLocalizations.of(tester.element(find.byType(DigestPage)));
    final months = (_todayDate.year - _yesterdayDate.year) * 12 + _todayDate.month - _yesterdayDate.month;
    for (var i = 0; i < months; i++) {
      await tester.tap(find.byTooltip(localizations.previousMonthTooltip));
      await tester.pumpAndSettle();
    }
    await tester.tap(
      find.descendant(of: find.byType(CalendarDatePicker), matching: find.text('${_yesterdayDate.day}')),
    );
    await tester.pumpAndSettle();

    expect(find.byType(CalendarDatePicker), findsNothing, reason: '点日期直接收起，无需再点确定');
    expect(dates.last, _localDay(_oldAt));
    expect(find.text('归档第一条'), findsOneWidget);
    expect(find.text('归档第二条'), findsOneWidget);
    expect(find.text('前天的消息'), findsNothing);
    expect(find.text('简报第一条'), findsNothing, reason: '切日期后简报自动收起');
    expect(find.byKey(const ValueKey('digest-brief-title')), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-brief-done')), findsNothing);

    // 收起状态仍能手动展开简报；下面仍是所选日期的消息。
    await tester.tap(find.byKey(const ValueKey('digest-brief-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('简报第一条'), findsOneWidget);
    expect(find.text('归档第一条'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('digest-date-clear')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('digest-date-clear')), findsNothing);
    expect(dates.last, isNull);
    expect(find.text('前天的消息'), findsOneWidget);
    expect(find.text('归档第一条'), findsOneWidget);
    expect(find.text('简报第一条'), findsOneWidget, reason: '切到全部日期也会收起简报，只保留下面全部消息');
  });

  testWidgets('tapping a brief item opens reader and marks it read; pressing alone does not', (tester) async {
    installFetcher();
    await pump(tester);

    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNWidgets(2));
    final gesture = await tester.startGesture(tester.getCenter(find.text('简报第一条').first));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNWidgets(2), reason: '按住还没打开，不能提前标已读');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(DigestReaderPage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNothing);
    expect(find.byKey(const ValueKey('digest-unread-b1')), findsNWidgets(2), reason: '其他简报条目仍未读');
  });

  testWidgets('swipe reveals QQ-style action; only tapping it marks read or unread', (tester) async {
    installFetcher();
    await pump(tester);

    await revealAction(tester, find.text('简报第一条').first);
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNWidgets(2), reason: '左滑只露出按钮，不自动已读');
    expect(find.byType(DigestReaderPage), findsNothing);
    expect(find.byKey(const ValueKey('digest-swipe-action-b0')), findsOneWidget);
    expect(find.text(zh.digestMarkRead), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('digest-swipe-action-b0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNothing);
    expect(find.byType(DigestReaderPage), findsNothing, reason: '点操作按钮不打开阅读器');
    expect(find.byKey(const ValueKey('digest-unread-b1')), findsNWidgets(2), reason: '只改当前条目');
    expect(find.byKey(const ValueKey('digest-brief-done')), findsOneWidget);

    await revealAction(tester, find.text('简报第一条').first);
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNothing, reason: '滑动本身不改状态');
    expect(find.byKey(const ValueKey('digest-swipe-action-b0')), findsOneWidget);
    expect(find.text(zh.digestMarkUnread), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('digest-swipe-action-b0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNWidgets(2), reason: '取消已读后两处圆点都恢复');
  });

  testWidgets('opening an unimportant message clears only its own dots', (tester) async {
    installFetcher();
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('digest-date-clear')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('digest-unread-a0')), findsOneWidget);
    await tester.tap(find.text('归档第一条'));
    await tester.pumpAndSettle();
    expect(find.byType(DigestReaderPage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('digest-unread-a0')), findsNothing);
    expect(find.byKey(const ValueKey('digest-unread-a1')), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsOneWidget);
  });

  testWidgets('showing a brief tells Android that issue is already seen', (tester) async {
    const channel = MethodChannel('top.frankfurtlin.dshpocket/digest');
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

  testWidgets('an older brief is not marked as seen', (tester) async {
    final now = DateTime(2026, 12, 31, 0, 6);
    const channel = MethodChannel('top.frankfurtlin.dshpocket/digest');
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
    final staleAt = DateTime(2026, 12, 30, 18, 15).toUtc().toIso8601String();
    final stale = [_item('s0', '昨天的每日简报', feedAt: DateTime(2026, 12, 30, 17).toUtc().toIso8601String())];
    DigestApi.jsonFetcher = (url) async {
      if (url.endsWith('/summary.json')) {
        return jsonEncode({'schema': 1, 'id': '20261230-18', 'at': staleAt, 'items': stale});
      }
      if (url.contains('/timeline')) return _timeline(const []);
      if (url == _feedUrl) return jsonEncode({'generatedAt': now.toUtc().toIso8601String(), 'items': const []});
      throw StateError('unexpected $url');
    };

    tester.view.physicalSize = const Size(1080, 6000);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(now: now));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('digest-brief-pending')), findsOneWidget);
    expect(marked, isNot(contains('20261230-18')));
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
    expect(find.text('简报第一条'), findsOneWidget, reason: '今天看完后每日简报自动收起');
    expect(find.text('简报第三条'), findsOneWidget);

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
    expect(find.text('简报第一条'), findsNWidgets(2), reason: '撤销后简报重新展开');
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
    await tester.tap(find.byKey(const ValueKey('digest-date-clear')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('digest-unread-a0')), findsOneWidget);
  });

  testWidgets('legacy auto-read history stays read, but the current brief does not', (tester) async {
    SharedPreferences.setMockInitialValues({DigestReadStore.throughKey: _summaryAt.toIso8601String()});
    installFetcher();
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('digest-date-clear')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('digest-brief-toggle')));
    await tester.pumpAndSettle();

    // 旧水位线覆盖的归档保持历史状态；它不能把当前简报算成已读。
    expect(find.byKey(const ValueKey('digest-unread-a0')), findsNothing);
    expect(find.byKey(const ValueKey('digest-unread-e0')), findsNothing);
    expect(find.byKey(const ValueKey('digest-unread-b0')), findsNWidgets(2));
    expect(find.byKey(const ValueKey('digest-unread-p0')), findsNWidgets(2));
    expect(find.byKey(const ValueKey('digest-brief-done')), findsOneWidget);
  });

  testWidgets('每日简报全部已读时进入页面自动收起，手动展开后读完会再收起', (tester) async {
    SharedPreferences.setMockInitialValues({
      for (final id in ['b0', 'b1', 'b2']) '${DigestReadStore.itemPrefix}$id': true,
    });
    installFetcher();
    await pump(tester);

    expect(find.byKey(const ValueKey('digest-brief-title')), findsOneWidget);
    expect(find.text('简报第一条'), findsOneWidget, reason: '进入页面时已全部已读，简报默认收起');
    expect(find.text('简报第二条'), findsOneWidget);
    expect(find.text('简报第三条'), findsOneWidget);

    // 手动展开后不应被下一次 build 强行收回。
    await tester.tap(find.byKey(const ValueKey('digest-brief-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('简报第一条'), findsNWidgets(2));
    await tester.pump();
    expect(find.text('简报第一条'), findsNWidgets(2));

    // 取消已读 -> 出现未读，保持展开；再标回已读 -> 全部已读后再次自动收起。
    await revealAction(tester, find.text('简报第一条').first);
    expect(find.text(zh.digestMarkUnread), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('digest-swipe-action-b0')));
    await tester.pumpAndSettle();
    expect(find.text('简报第一条'), findsNWidgets(2));
    await revealAction(tester, find.text('简报第一条').first);
    expect(find.text(zh.digestMarkRead), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('digest-swipe-action-b0')));
    await tester.pumpAndSettle();
    expect(find.text('简报第一条'), findsOneWidget, reason: '重新全部读完后再次自动收起');
  });

  testWidgets('点开最后一条每日简报后自动收起，未读完前保持展开', (tester) async {
    installFetcher();
    await pump(tester);
    expect(find.text('简报第一条'), findsNWidgets(2));

    Future<void> readAndBack(String title) async {
      await tester.tap(find.text(title).first);
      await tester.pumpAndSettle();
      expect(find.byType(DigestReaderPage), findsOneWidget);
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await tester.pumpAndSettle();
    }

    await readAndBack('简报第一条');
    expect(find.text('简报第三条'), findsNWidgets(2), reason: '还有未读时不收起');
    await readAndBack('简报第二条');
    expect(find.text('简报第三条'), findsNWidgets(2));
    await readAndBack('简报第三条');

    expect(find.byKey(const ValueKey('digest-brief-title')), findsOneWidget);
    expect(find.text('简报第一条'), findsOneWidget, reason: '最后一条读完自动收起');
    expect(find.text('简报第二条'), findsOneWidget);
    expect(find.text('简报第三条'), findsOneWidget);
  });

  testWidgets('简报全部已读自动收起后，进入页面跳到下方第一篇未读', (tester) async {
    final items = [for (var i = 0; i < 16; i++) _item('t$i', '标题 $i')];
    SharedPreferences.setMockInitialValues({
      for (final id in ['b0', 'b1', 'b2']) '${DigestReadStore.itemPrefix}$id': true,
      for (var i = 0; i < 10; i++) '${DigestReadStore.itemPrefix}t$i': true,
    });
    DigestReadStore.forgetPending();
    installFetcher(timeline: items);
    await pump(tester, physical: const Size(1080, 2400));

    expect(find.text('标题 10'), findsOneWidget, reason: '简报全部已读后会跳到下方第一篇未读');
    final top = tester.getTopLeft(find.text('标题 10')).dy;
    expect(top, greaterThan(0));
    expect(top, lessThan(300));
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: find.byType(DigestPage), matching: find.byType(Scrollable)).first,
    );
    expect(scrollable.position.pixels, greaterThan(0));
  });

  testWidgets('顶部简报展开且还有未读时不往列表跳', (tester) async {
    installFetcher();
    await pump(tester);

    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: find.byType(DigestPage), matching: find.byType(Scrollable)).first,
    );
    expect(scrollable.position.pixels, 0);
  });

  testWidgets('搜索按钮和日期选择器在同一行最右边且高度一致', (tester) async {
    installFetcher();
    await pump(tester);

    final date = tester.getRect(find.byKey(const ValueKey('digest-date-filter')));
    final search = tester.getRect(find.byKey(const ValueKey('digest-search')));
    expect(search.center.dy, closeTo(date.center.dy, 0.5), reason: '同一行');
    expect(search.height, closeTo(date.height, 0.5), reason: '等高');
    expect(search.left, greaterThan(date.right), reason: '搜索在日期选择器右边');
    expect(search.right, closeTo(360 - AppSpace.gutter, 0.5), reason: '贴内容区最右边');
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
