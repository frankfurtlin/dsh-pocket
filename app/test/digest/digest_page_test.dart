// 兴趣推送页（消息 tab）：作为根页面时没有返回键，下拉/刷新按钮拿回来的新条目
// 不能把「兴趣推送」这个开关弹回去 —— Kotlin 侧的 refresh 返回里不带开关。

import 'dart:convert';

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/digest/digest_page.dart';
import 'package:dsh_app/digest/digest_tile.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _channel = MethodChannel('top.frankfurtlin.dshfusion/digest');

/// 一部 360×800 的手机（AppPage 的左右留白在这一档是 0，页面自己的栅格
/// 才是唯一的左右内边距）。
const _phone = Size(1080, 2400);
const _dpr = 3.0;

/// 首次读到的缓存：一条，开关是关着的。
Map<String, Object?> _cached() => {
  'enabled': false,
  'json': jsonEncode({
    'generatedAt': '2026-11-29T09:00:00+08:00',
    'items': [
      {
        'id': 'a',
        'title': '缓存里的这一条',
        'summary': '摘要',
        'source': 'X',
        'url': 'https://example.com/a',
        'publishedAt': '2026-11-29T08:00:00Z',
        'tags': ['AI'],
      },
    ],
  }),
};

/// 手动刷新拿到的：两条，返回里没有开关（Kotlin 侧的 refresh 就是这样）。
Map<String, Object?> _refreshed() => {
  'fresh': true,
  'json': jsonEncode({
    'generatedAt': '2026-11-29T12:00:00+08:00',
    'items': [
      {'id': 'a', 'title': '缓存里的这一条', 'url': 'https://example.com/a'},
      {'id': 'b', 'title': '刷新拿到的这一条', 'url': 'https://example.com/b'},
    ],
  }),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final wasNative = DigestApi.native;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DigestApi.native = true;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      return switch (call.method) {
        'load' => _cached(),
        'refresh' => _refreshed(),
        'setEnabled' => call.arguments as bool,
        _ => null,
      };
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    DigestApi.native = wasNative;
  });

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = _phone;
    tester.view.devicePixelRatio = _dpr;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildLightTheme(),
          locale: AppLocale.zhCN,
          supportedLocales: AppLocale.supported,
          localizationsDelegates: appLocalizationsDelegates,
          home: const DigestPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a root page: the cached item, the switch as it was, no back key', (tester) async {
    await pumpPage(tester);

    expect(find.text('缓存里的这一条'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isFalse);
    // 根路由：不摆一个按了没反应的后退键（push 上来时才有）。
    expect(find.byTooltip(lookupL10n(AppLocale.zhCN).commonBack), findsNothing);
  });

  testWidgets('the switch row starts on the same column as the item cards', (tester) async {
    // 这一页是根内容，AppPage 在手机宽度上不给左右内边距；留白归这一页自己
    // （AppSpace.gutter）。开关行和卡片必须从同一条竖线开始，否则开关行就贴着
    // 屏幕边（真机反馈）。未读圆点在卡片内部占 15px，所以比的是卡片的左边缘，
    // 不是标题文字；标题自己再缩进 15，那是圆点的位置。
    await pumpPage(tester);

    final row = tester.getTopLeft(
      find.descendant(of: find.byType(SwitchListTile), matching: find.text(lookupL10n(AppLocale.zhCN).digestPushTitle)),
    );
    final card = tester.getTopLeft(find.byType(DigestTile).first);
    final title = tester.getTopLeft(
      find.descendant(of: find.byType(DigestTile), matching: find.text('缓存里的这一条')),
    );

    expect(row.dx, card.dx, reason: '开关行和卡片要同一条竖线');
    expect(row.dx, AppSpace.gutter, reason: '左右内边距就是项目的页面栅格');
    expect(card.dx, AppSpace.gutter);
    expect(title.dx, greaterThan(card.dx), reason: '未读时标题给圆点让出位置');
  });

  testWidgets('refresh brings the new items and leaves the switch alone', (tester) async {
    await pumpPage(tester);

    await tester.tap(find.byKey(const ValueKey('digest-refresh')));
    await tester.pumpAndSettle();

    expect(find.text('刷新拿到的这一条'), findsOneWidget);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
      reason: 'refresh 的返回里没有开关，别把它弹回开启',
    );
  });
}
