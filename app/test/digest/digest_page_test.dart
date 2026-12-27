// 消息 tab：没有大标题/开关/刷新按钮；进入自动拉第一页 timeline；按日期分组，
// 卡片只显示标题 + 一段摘要；搜索图标进入搜索页。

import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/digest/digest_page.dart';
import 'package:dsh_app/digest/digest_read_state.dart';
import 'package:dsh_app/digest/digest_search_page.dart';
import 'package:dsh_app/digest/digest_tile.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _dir = 'https://feed.example/pocket/secret/';
const _feedUrl = '${_dir}digest.json';
final _at = DateTime.now().toUtc().toIso8601String();
String _localDay(String iso) {
  final day = DateTime.parse(iso).toLocal();
  return '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';
}

Map<String, Object?> _item(int i, {String tier = 'P2', String source = 'X'}) => {
  'id': 'i$i',
  'title': '标题 $i',
  'summary': '原文摘要 $i',
  'source': source,
  'url': 'https://example.com/$i',
  'publishedAt': _at,
  'tags': const ['AI'],
  'tier': tier,
  'rank': 0.9 - i * 0.1,
  'score': 20 - i,
  'feedAt': _at,
  'aiSummary': {
    'tldr': 'AI 摘要 $i',
    'points': ['要点 $i-1', '要点 $i-2', '要点 $i-3'],
    'why': '为什么 $i',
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

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DigestApi.native = false;
    DigestApi.feedUrl = _feedUrl;
    DigestApi.forgetCached();
  });

  tearDown(() {
    DigestApi.native = wasNative;
    DigestApi.jsonFetcher = null;
    DigestApi.forgetCached();
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(const DigestPage()));
    await tester.pumpAndSettle();
  }

  testWidgets('no title, switch, or refresh button; today\'s first page is loaded automatically', (tester) async {
    final dates = <String?>[];
    DigestApi.jsonFetcher = (url) async {
      if (url == _feedUrl) {
        return jsonEncode({
          'generatedAt': _at,
          'items': [_item(0)],
        });
      }
      if (url.contains('/timeline')) {
        dates.add(Uri.parse(url).queryParameters['date']);
        return _timeline([_item(0), _item(1)]);
      }
      throw StateError('unexpected $url');
    };
    await pump(tester);

    expect(dates, [_localDay(DateTime.now().toIso8601String())], reason: '默认按当天日期请求时间线');
    expect(find.text('兴趣推送'), findsNothing);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(find.byKey(const ValueKey('digest-refresh')), findsNothing);
    // 日期头 + 标题 + 一段 AI 摘要；要点留在阅读器里。
    expect(find.textContaining(zh.digestToday), findsOneWidget);
    expect(find.text('标题 1'), findsOneWidget);
    expect(find.text('AI 摘要 1'), findsOneWidget);
    expect(find.text('要点 1-1'), findsNothing);
    expect(find.byType(DigestTile), findsNWidgets(2));
  });

  testWidgets('cached content survives when the timeline refresh fails', (tester) async {
    DigestApi.jsonFetcher = (url) async {
      if (url == _feedUrl) {
        return jsonEncode({
          'generatedAt': _at,
          'items': [_item(0)],
        });
      }
      throw StateError('offline');
    };
    await pump(tester);
    expect(find.text('标题 0'), findsOneWidget);
    expect(find.text('AI 摘要 0'), findsOneWidget);
  });

  testWidgets('re-entering starts from the last timeline page, not the old digest cache', (tester) async {
    final old = _item(9);
    DigestApi.jsonFetcher = (url) async {
      if (url == _feedUrl) {
        return jsonEncode({
          'generatedAt': _at,
          'items': [old],
        });
      }
      if (url.contains('/timeline')) return _timeline([_item(0), _item(1)]);
      throw StateError('unexpected $url');
    };
    await pump(tester);
    expect(find.text('标题 1'), findsOneWidget);

    // A tab switch disposes the page. The next entry has an old digest cache
    // and a timeline request still in flight.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    final timeline = Completer<String>();
    DigestApi.jsonFetcher = (url) async {
      if (url == _feedUrl) {
        return jsonEncode({
          'generatedAt': _at,
          'items': [old],
        });
      }
      if (url.contains('/timeline')) return timeline.future;
      throw StateError('unexpected $url');
    };
    await tester.pumpWidget(_app(const DigestPage()));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(find.text('标题 1'), findsOneWidget, reason: '重进页面先用上次的 timeline 页，不能先画旧摘要缓存');
    expect(find.text('旧标题'), findsNothing);

    timeline.complete(_timeline([_item(1)]));
    await tester.pumpAndSettle();
    expect(find.text('标题 1'), findsOneWidget);
  });

  testWidgets('tags are rare: only the top two P1 get 重要 in a day with contrast', (tester) async {
    final items = [for (var i = 0; i < 5; i++) _item(i, tier: 'P1')];
    DigestApi.jsonFetcher = (url) async {
      if (url == _feedUrl) return jsonEncode({'generatedAt': _at, 'items': items});
      if (url.contains('/timeline')) return _timeline(items);
      throw StateError('unexpected $url');
    };
    await pump(tester);
    expect(find.text(zh.digestTierP1), findsNWidgets(2));
  });

  testWidgets('GitHub Trending 热榜全部标重要，不占每天两条普通重要的名额', (tester) async {
    final items = [
      for (var i = 0; i < 4; i++) _item(i, tier: 'P1', source: 'GitHub Trending'),
      _item(4, tier: 'P1'),
      _item(5, tier: 'P1'),
    ];
    DigestApi.jsonFetcher = (url) async {
      if (url == _feedUrl) return jsonEncode({'generatedAt': _at, 'items': items});
      if (url.contains('/timeline')) return _timeline(items);
      throw StateError('unexpected $url');
    };
    await pump(tester);
    final tiles = tester.widgetList<DigestTile>(find.byType(DigestTile)).toList();
    final trending = tiles.where((tile) => tile.item.source == 'GitHub Trending').toList();
    expect(trending, isNotEmpty);
    expect(trending.every((tile) => tile.tag == 'P1'), isTrue, reason: '每条 GitHub 热榜都显示重要');
    final ordinaryP1 = tester
        .widgetList<DigestTile>(find.byType(DigestTile))
        .where((tile) => tile.item.source != 'GitHub Trending' && tile.tag == 'P1');
    expect(ordinaryP1.length, lessThanOrEqualTo(2), reason: '其它源仍最多两条重要');
  });

  testWidgets('search button opens the search page', (tester) async {
    DigestApi.jsonFetcher = (url) async {
      if (url == _feedUrl) {
        return jsonEncode({
          'generatedAt': _at,
          'items': [_item(0)],
        });
      }
      if (url.contains('/timeline')) return _timeline([_item(0)]);
      throw StateError('unexpected $url');
    };
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('digest-search')));
    await tester.pumpAndSettle();
    expect(find.byType(DigestSearchPage), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-search-field')), findsOneWidget);
  });

  testWidgets('进入消息页自动定位到首屏外的第一篇未读消息', (tester) async {
    final items = [for (var i = 0; i < 16; i++) _item(i)];
    DigestApi.jsonFetcher = (url) async {
      if (url == _feedUrl) return jsonEncode({'generatedAt': _at, 'items': items});
      if (url.contains('/timeline')) return _timeline(items);
      throw StateError('unexpected $url');
    };
    SharedPreferences.setMockInitialValues({for (var i = 0; i < 10; i++) '${DigestReadStore.itemPrefix}i$i': true});
    DigestReadStore.forgetPending();
    await pump(tester);

    expect(find.text('标题 10'), findsOneWidget);
    final top = tester.getTopLeft(find.text('标题 10')).dy;
    expect(top, greaterThan(0));
    expect(top, lessThan(300), reason: '首屏外的未读被带到屏幕上部');
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: find.byType(DigestPage), matching: find.byType(Scrollable)).first,
    );
    expect(scrollable.position.pixels, greaterThan(0));
  });

  testWidgets('第一页都读过时自动补页，再定位第一篇未读', (tester) async {
    final items = [for (var i = 0; i < 40; i++) _item(i)];
    SharedPreferences.setMockInitialValues({for (var i = 0; i < 20; i++) '${DigestReadStore.itemPrefix}i$i': true});
    DigestReadStore.forgetPending();
    final requests = <String?>[];
    DigestApi.jsonFetcher = (url) async {
      if (url == _feedUrl) return jsonEncode({'generatedAt': _at, 'items': []});
      if (url.contains('/timeline')) {
        final cursor = Uri.parse(url).queryParameters['cursor'];
        requests.add(cursor);
        if (cursor == null) {
          return _timeline(items.sublist(0, 20), next: 'cursor-1', more: true);
        }
        return _timeline(items.sublist(20));
      }
      throw StateError('unexpected $url');
    };
    await pump(tester);

    expect(requests, [null, 'cursor-1'], reason: '首屏没有未读时自动补下一批');
    expect(find.text('标题 20'), findsOneWidget, reason: '补到第二页后定位第一篇未读');
    final top = tester.getTopLeft(find.text('标题 20')).dy;
    expect(top, greaterThan(0));
    expect(top, lessThan(300));
  });

  testWidgets('第一篇未读已在首屏时不滚动，全部已读时留在顶部', (tester) async {
    final items = [for (var i = 0; i < 16; i++) _item(i)];
    DigestApi.jsonFetcher = (url) async {
      if (url == _feedUrl) return jsonEncode({'generatedAt': _at, 'items': items});
      if (url.contains('/timeline')) return _timeline(items);
      throw StateError('unexpected $url');
    };
    DigestReadStore.forgetPending();
    await pump(tester);
    var scrollable = tester.state<ScrollableState>(
      find.descendant(of: find.byType(DigestPage), matching: find.byType(Scrollable)).first,
    );
    expect(scrollable.position.pixels, 0, reason: '第一篇未读已经在首屏，不该动');

    SharedPreferences.setMockInitialValues({for (var i = 0; i < 16; i++) '${DigestReadStore.itemPrefix}i$i': true});
    DigestReadStore.forgetPending();
    await pump(tester);
    scrollable = tester.state<ScrollableState>(
      find.descendant(of: find.byType(DigestPage), matching: find.byType(Scrollable)).first,
    );
    expect(scrollable.position.pixels, 0, reason: '没有未读时停在顶部');
  });
}
