// 「消息」页在 Android 运行时上的 UI 冒烟：字体、滚动、WebView、返回键这些
// widget 测试看不见的东西，只有跑在真机 / 模拟器上才算数。
//
// 跑法（接一台手机或模拟器）：
//
//   flutter test integration_test/digest_flow_test.dart -d <device-id>
//
// CI：`.github/workflows/android-emulator.yml`（GitHub ubuntu runner 开 KVM 跑
// android-emulator-runner，本文件就是它的测试脚本）。
//
// 不需要 DSH 登录：消息页自己从公开 feed/summary 读（这里把 [DigestApi.native] 关掉，
// 走 Dart HTTP），所以没有账号也能跑。断言四件事：
//   1. 首屏默认当天；当天简报已生成时置顶可折叠，未生成时提示今日简报尚未生成；
//   2. 切到全部日期后能按日期铺全部消息；
//   3. 一路往下滑，历史批次被接上、最后出现「已经是全部历史了」；
//   4. 阅读器没有「译 / 原文」入口（1.4.0 的决定）。
//
// 真实网络是外部依赖：feed 挂了测试就该红 —— 那正是它要冒烟的东西之一。

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/digest/digest_page.dart';
import 'package:dsh_app/digest/digest_reader_page.dart';
import 'package:dsh_app/digest/digest_tile.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_app/ui/web/web_view_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// 等某个 finder 出现；真机上的网络与动画都是真实时间，所以每轮都让出一下。
Future<void> pumpUntil(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 60),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await tester.pump();
    if (finder.evaluate().isNotEmpty) return;
  }
  fail(reason ?? 'timed out waiting for $finder');
}

/// 等任一 finder 出现；真机上的网络与动画都是真实时间，所以每轮都让出一下。
Future<void> pumpUntilAny(
  WidgetTester tester,
  List<Finder> finders, {
  Duration timeout = const Duration(seconds: 60),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await tester.pump();
    if (finders.any((finder) => finder.evaluate().isNotEmpty)) return;
  }
  fail(reason ?? 'timed out waiting for any of $finders');
}

Widget _app() => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildLightTheme(),
  locale: AppLocale.zhCN,
  supportedLocales: AppLocale.supported,
  localizationsDelegates: appLocalizationsDelegates,
  home: const DigestPage(),
);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('消息页：首屏默认当天、顶部按日期显示简报，切全部日期后能滑到底', (tester) async {
    final zh = lookupL10n(AppLocale.zhCN);
    DigestApi.native = false; // 不依赖 Kotlin 侧的通道
    DigestApi.feedUrl = digestDefaultUrl; // 线上真实 feed
    DigestApi.forgetCached();

    await tester.pumpWidget(_app());

    // 1. 首屏顶部：真实 summary 是今天生成的就显示可折叠的每日简报；首场 08:15
    //    之前最新一版还是昨天的，就显示今日简报未生成，不能拿昨天的简报顶替。
    final briefTitle = find.byKey(const ValueKey('digest-brief-title'));
    final briefPending = find.byKey(const ValueKey('digest-brief-pending'));
    await pumpUntilAny(
      tester,
      [briefTitle, briefPending],
      timeout: const Duration(seconds: 90),
      reason: '首屏顶部应显示今日简报或今日简报未生成提示',
    );
    expect(find.text(zh.digestAllMessages), findsOneWidget);
    if (briefTitle.evaluate().isNotEmpty) {
      expect(find.byKey(const ValueKey('digest-brief-toggle')), findsOneWidget);
    } else {
      expect(find.byKey(const ValueKey('digest-brief-toggle')), findsNothing);
    }

    // 2. 默认只查当天；点「全部日期」后简报收起，下面按日期铺全部消息。
    final allDates = find.byKey(const ValueKey('digest-date-clear'));
    if (allDates.evaluate().isNotEmpty) {
      await tester.tap(allDates);
      await tester.pump(const Duration(milliseconds: 600));
    }
    expect(
      briefTitle.evaluate().isNotEmpty || briefPending.evaluate().isNotEmpty,
      isTrue,
      reason: '切到全部日期后顶部的今日简报或未生成提示仍在',
    );

    // 一路往下滑：历史批次被接上，最后停在「已经是全部历史了」。
    //
    // 真机上的「滑一下」是抛物线：fling 之后只 pump 一小段时间让惯性继续走；
    // 每批历史的取回是真实网络（约 0.1-1s）。中途某批失败时页面给的是重试行，
    // 这里也把它当成流程的一部分 —— 不能因为一次网络抖动就判定「滑不到底」。
    final deadline = DateTime.now().add(const Duration(minutes: 6));
    var foundEnd = false;
    var steps = 0;
    while (DateTime.now().isBefore(deadline)) {
      steps += 1;
      final retry = find.byKey(const ValueKey('digest-more-retry'));
      if (retry.evaluate().isNotEmpty) {
        await tester.tap(retry);
        await tester.pump(const Duration(milliseconds: 400));
        continue;
      }
      if (find.text(zh.digestEndOfHistory).evaluate().isNotEmpty) {
        foundEnd = true;
        break;
      }
      await tester.fling(find.byType(CustomScrollView), const Offset(0, -2000), 3200);
      await tester.pump(const Duration(milliseconds: 250));
      if (steps % 20 == 0) {
        debugPrint(
          '[digest-smoke] step=$steps tiles=${find.byType(DigestTile).evaluate().length} '
          'end=${find.text(zh.digestEndOfHistory).evaluate().isNotEmpty}',
        );
      }
    }
    expect(foundEnd, isTrue, reason: '滑到底应该看到「已经是全部历史了」，而不是还有一批没接上（6 分钟、$steps 次下滑）');
  });

  testWidgets('阅读器：简报卡片能打开，没有译入口，阅读原文能在 App 内打开网页', (tester) async {
    final zh = lookupL10n(AppLocale.zhCN);
    DigestApi.native = false;
    DigestApi.feedUrl = digestDefaultUrl;
    DigestApi.forgetCached();

    await tester.pumpWidget(_app());
    await pumpUntil(tester, find.text(zh.digestAllMessages), timeout: const Duration(seconds: 90));
    // 当天可能还没有消息（例如凌晨）；阅读器测试不依赖今天，切到全部日期取一条。
    final allDates = find.byKey(const ValueKey('digest-date-clear'));
    if (allDates.evaluate().isNotEmpty) {
      await tester.tap(allDates);
      await tester.pump(const Duration(milliseconds: 600));
    }
    await pumpUntil(tester, find.byType(DigestTile), timeout: const Duration(seconds: 90));

    await tester.tap(find.byType(DigestTile).first);
    await pumpUntil(tester, find.byType(DigestReaderPage));
    expect(find.byType(WebViewPage), findsNothing, reason: '进阅读器不建 WebView');
    expect(find.text('译'), findsNothing);
    expect(find.byIcon(AppIcons.translate), findsNothing);
    // 主机给的是中文摘要：卡片头要在。
    await pumpUntil(tester, find.text(zh.digestAiSummary), timeout: const Duration(seconds: 20));

    // 「阅读原文」在长摘要的下面：真机上它不会一上来就被构建（SliverList 只建可见的），
    // 得先往下滑到它出现 —— 这也是「真机 vs widget 测试」的差别之一。
    final readOriginal = find.text(zh.digestReadOriginal);
    for (var i = 0; i < 20 && readOriginal.evaluate().isEmpty; i++) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -320));
      await tester.pump(const Duration(milliseconds: 150));
    }
    expect(readOriginal, findsOneWidget, reason: '滑到页尾就该有「阅读原文」');

    // 「阅读原文」真的能推起内嵌页（Android 上就是真实的 WebView）。
    await tester.tap(readOriginal);
    await pumpUntil(tester, find.byType(WebViewPage), timeout: const Duration(seconds: 90));
    expect(find.byType(WebViewPage), findsOneWidget);
  });
}
