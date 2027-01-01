// The phone shell's three level-1 tabs: 对话 / 消息 / 设置.
//
// A stand-in for the chat keeps everything else in the shell out of the way;
// the pages under the other two tabs are the real ones (消息 is the interest
// feed, DigestPage; 设置 is the hub). Providers that would talk to a host
// resolve to their "not connected" values, as in the golden tests. 兴趣推送
// reads its snapshot through the digest channel, so the test hands that
// channel a fixed payload and pins DigestApi.native (the test host is never
// an Android device).

import 'dart:convert';
import 'dart:ui' show Tristate;

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/digest/digest_page.dart';
import 'package:dsh_app/digest/digest_settings_page.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/models_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/state/home_tab_state.dart';
import 'package:dsh_app/ui/settings/settings_screen.dart';
import 'package:dsh_app/plugins/native/native_state.dart';
import 'package:dsh_app/ui/features/schedules_page.dart';
import 'package:dsh_app/ui/plugins/plugins_screen.dart';
import 'package:dsh_app/ui/session/session_artifacts.dart';
import 'package:dsh_app/ui/settings/settings_widgets.dart';
import 'package:dsh_app/ui/shell/home_shell.dart';
import 'package:dsh_app/ui/shell/home_tab_bar.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';
import 'package:dsh_client/dsh_client.dart' show SessionSummary;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What the chat tab draws instead of the real screen. It stands on the
/// bottom of the column, so a test can tell where the content gives way.
const _chat = 'chat-stand-in';

/// A 360×800 logical phone.
const _phone = Size(360, 800);

/// A 840×800 logical window: the narrowest wide layout, which folds the list
/// into the rail (a sidebar needs more room).
const _railWindow = Size(840, 800);

/// A 1200×800 logical window: wide enough for the sidebar.
const _sidebarWindow = Size(1200, 800);

/// 360×1300 logical: tall enough for the settings hub's first groups, so the
/// 兴趣推送 row is on screen without scrolling.
const _tallPhone = Size(360, 1300);

const _dpr = 3.0;

final _zh = lookupL10n(AppLocale.zhCN);

const _digestChannel = MethodChannel('top.frankfurtlin.dshpocket/digest');

/// 兴趣推送的一屏：一条内容。
const _digestItem = '消息 tab 里的这一条';

const _digestFeed = {
  'generatedAt': '2026-11-29T09:00:00+08:00',
  'items': [
    {
      'id': 'a',
      'title': _digestItem,
      'summary': '摘要',
      'source': 'X',
      'url': 'https://example.com/a',
      'publishedAt': '2026-11-29T08:00:00Z',
      'tags': ['AI'],
    },
  ],
};

Future<void> _pumpShell(
  WidgetTester tester, {
  Size logical = _phone,
  bool drawerOpen = false,
  List<Override> overrides = const [],
}) async {
  tester.view.physicalSize = logical * _dpr;
  tester.view.devicePixelRatio = _dpr;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [operatingSystemProvider.overrideWithValue('android'), ...overrides],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildLightTheme(),
        locale: AppLocale.zhCN,
        supportedLocales: AppLocale.supported,
        localizationsDelegates: appLocalizationsDelegates,
        home: HomeShell(chatBuilder: (_) => const _ChatStub(), initiallyOpen: drawerOpen),
      ),
    ),
  );
  // The layout settles, and the async providers that have nothing to read
  // report it; fixed frames, never real time.
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

class _FakeChat extends ChatController {
  _FakeChat(super.sessionId);

  @override
  ChatState build() => const ChatState(title: '侧栏里的对话', loading: false);
}

class _FakeSessions extends SessionsController {
  @override
  Future<List<SessionSummary>> build() async => const [];
}

class _CountingSessions extends _FakeSessions {
  int refreshes = 0;
  int reloads = 0;

  @override
  Future<void> refresh({String trigger = 'refresh'}) async {
    refreshes++;
  }

  @override
  Future<void> reload({String trigger = 'reload'}) async {
    reloads++;
  }
}

HomeTab _tab(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(HomeShell))).read(homeTabProvider);

/// The tab's own semantic node: one button, its name, selected or not.
SemanticsNode _tabNode(WidgetTester tester, HomeTab tab) => tester.getSemantics(find.byKey(HomeTabBar.keyFor(tab)));

/// The chat stand-in: its text sits on the column's bottom edge.
class _ChatStub extends StatelessWidget {
  const _ChatStub();

  @override
  Widget build(BuildContext context) => const Align(alignment: Alignment.bottomLeft, child: Text(_chat));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final testMessenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final wasNative = DigestApi.native;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // The digest tab reads through the Kotlin side on Android; the test host
    // isn't one, so it says it is and mocks that channel.
    DigestApi.native = true;
    DigestApi.jsonFetcher = (url) async {
      if (url.contains('/timeline')) {
        return jsonEncode({
          'ok': true,
          'items': [
            for (final item in (_digestFeed['items'] as List))
              {...(item as Map<String, Object?>), 'feedAt': _digestFeed['generatedAt']},
          ],
          'hasMore': false,
        });
      }
      throw StateError('unexpected \$url');
    };
    testMessenger.setMockMethodCallHandler(_digestChannel, (call) async {
      switch (call.method) {
        case 'load':
        case 'refresh':
          return {
            'enabled': true,
            'url': 'https://feed.example/pocket/secret/digest.json',
            'json': jsonEncode(_digestFeed),
          };
        case 'setEnabled':
          return true;
      }
      return null;
    });
  });

  tearDown(() {
    testMessenger.setMockMethodCallHandler(_digestChannel, null);
    DigestApi.native = wasNative;
    DigestApi.jsonFetcher = null;
  });

  testWidgets('opens on 对话, with the bar naming all three tabs', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pumpShell(tester);

    expect(find.text(_chat), findsOneWidget);
    expect(find.byType(DigestPage), findsNothing);
    expect(find.byType(SettingsScreen), findsNothing);
    expect(find.byKey(HomeTabBar.barKey), findsOneWidget);
    expect(_tab(tester), HomeTab.chats);
    // The page gives the bar its strip: the content's bottom is the bar's top.
    final barTop = tester.getTopLeft(find.byKey(HomeTabBar.barKey)).dy;
    expect(tester.getBottomLeft(find.text(_chat)).dy, barTop);

    for (final (tab, label) in [
      (HomeTab.chats, _zh.shellTabChats),
      (HomeTab.messages, _zh.shellTabMessages),
      (HomeTab.settings, _zh.shellTabSettings),
    ]) {
      expect(find.byKey(HomeTabBar.keyFor(tab)), findsOneWidget);
      final node = _tabNode(tester, tab);
      expect(node.label, label, reason: '${tab.name} is announced by name');
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.flagsCollection.isSelected == Tristate.isTrue, tab == HomeTab.chats, reason: '${tab.name} selection');
    }
    semantics.dispose();
  });

  testWidgets('左滑快捷侧栏只属于对话页，消息和设置页不响应', (tester) async {
    await _pumpShell(tester);
    const swipe = Offset(-260, 0);

    await tester.dragFrom(const Offset(300, 300), swipe);
    await tester.pumpAndSettle();
    expect(find.text(_zh.shellQuickPanel), findsOneWidget);

    // 点遮罩收起后切到消息页：同样的左滑不该再拉出侧栏。
    await tester.tapAt(const Offset(20, 300));
    await tester.pumpAndSettle();
    expect(find.text(_zh.shellQuickPanel), findsNothing);

    await tester.tap(find.byKey(HomeTabBar.keyFor(HomeTab.messages)));
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(300, 300), swipe);
    await tester.pumpAndSettle();
    expect(find.text(_zh.shellQuickPanel), findsNothing);
    expect(_tab(tester), HomeTab.messages);

    await tester.tap(find.byKey(HomeTabBar.keyFor(HomeTab.settings)));
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(300, 300), swipe);
    await tester.pumpAndSettle();
    expect(find.text(_zh.shellQuickPanel), findsNothing);
    expect(_tab(tester), HomeTab.settings);
  });

  testWidgets('对话侧栏只留精简信息与六张卡片，没有切换/底部入口，点一张仍打开这个会话的功能并收起', (tester) async {
    const session = 'panel-session';
    await _pumpShell(
      tester,
      overrides: [
        chatProvider(session).overrideWith(() => _FakeChat(session)),
        sessionsProvider.overrideWith(_FakeSessions.new),
        activeConnectionProvider.overrideWithValue(const AsyncData(null)),
        currentModelCatalogProvider.overrideWithValue(null),
        nativeSessionActionsProvider.overrideWithValue(const []),
      ],
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(HomeShell)));
    container.read(currentSessionProvider.notifier).select(session);
    await tester.pump();

    await tester.dragFrom(const Offset(300, 300), const Offset(-260, 0));
    await tester.pumpAndSettle();
    expect(find.byType(SegmentedPill<String>), findsNothing);
    expect(find.text(_zh.catalogCurrentChat), findsNothing);
    expect(find.text('工作区'), findsNothing);
    expect(find.text('模型'), findsNothing);
    expect(find.text('主机'), findsNothing);
    expect(find.byKey(const ValueKey('quick-panel-plugins')), findsNothing);
    expect(find.byKey(const ValueKey('quick-panel-settings')), findsNothing);
    for (final id in ['session-detail', 'artifacts', 'files', 'terminal', 'jobs', 'skills']) {
      expect(find.byKey(ValueKey('current-chat-$id')), findsOneWidget, reason: id);
    }
    for (final id in ['export', 'plan-goal', 'subagents', 'reference']) {
      expect(find.byKey(ValueKey('current-chat-$id')), findsNothing, reason: id);
    }
    final card = find.byKey(const ValueKey('current-chat-artifacts'));

    await tester.ensureVisible(card);
    await tester.pumpAndSettle();
    await tester.tap(card);
    await tester.pumpAndSettle();

    final page = tester.widget<SessionArtifactsPage>(find.byType(SessionArtifactsPage));
    expect(page.sessionId, session, reason: '卡片作用于侧栏这个会话');

    Navigator.of(tester.element(find.byType(SessionArtifactsPage))).pop();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('current-chat-artifacts')), findsNothing, reason: '返回时侧栏已收起');
  });

  testWidgets('消息 shows 兴趣推送 as a root page, and 对话 comes back', (tester) async {
    await _pumpShell(tester);

    await tester.tap(find.byKey(HomeTabBar.keyFor(HomeTab.messages)));
    await tester.pumpAndSettle();

    expect(_tab(tester), HomeTab.messages);
    expect(find.byType(DigestPage), findsOneWidget);
    // The feed itself, not an empty frame: the item shows without a page title.
    expect(find.text(_zh.digestTitle), findsNothing);
    expect(find.text(_digestItem), findsOneWidget);
    expect(find.text(_chat), findsNothing);
    // A root page: no back key of its own, and nothing pushed over the shell.
    expect(find.byTooltip(_zh.commonBack), findsNothing);
    expect(Navigator.of(tester.element(find.byType(HomeShell))).canPop(), isFalse);
    // The bar stays: it is how one leaves this tab again.
    expect(find.byKey(HomeTabBar.barKey), findsOneWidget);

    await tester.tap(find.byKey(HomeTabBar.keyFor(HomeTab.chats)));
    await tester.pumpAndSettle();

    expect(_tab(tester), HomeTab.chats);
    expect(find.text(_chat), findsOneWidget);
    expect(find.byType(DigestPage), findsNothing);
  });

  testWidgets('the settings hub\'s 兴趣推送 row opens the interest-push page', (tester) async {
    // A tall phone so the row is on screen without scrolling the hub.
    await _pumpShell(tester, logical: _tallPhone);

    await tester.tap(find.byKey(HomeTabBar.keyFor(HomeTab.settings)));
    await tester.pumpAndSettle();
    expect(find.text(_zh.digestPushSubtitle), findsOneWidget);

    await tester.tap(find.text(_zh.digestPushSubtitle));
    await tester.pumpAndSettle();

    expect(find.byType(DigestSettingsPage), findsOneWidget);
    expect(find.byType(SettingsSwitchTile), findsOneWidget);
    expect(find.text(_zh.digestSourcesTitle), findsWidgets);
  });

  testWidgets('设置 › 能力 放着自动化任务与插件，点进去打开对应页面', (tester) async {
    await _pumpShell(tester, logical: _tallPhone);
    await tester.tap(find.byKey(HomeTabBar.keyFor(HomeTab.settings)));
    await tester.pumpAndSettle();

    expect(find.text(_zh.catalogSchedules), findsOneWidget);
    expect(find.text(_zh.hubPlugins), findsOneWidget);
    final abilitiesY = tester.getTopLeft(find.text(_zh.hubGroupCapabilities)).dy;
    final automationY = tester.getTopLeft(find.text(_zh.catalogSchedules)).dy;
    final pluginsY = tester.getTopLeft(find.text(_zh.hubPlugins)).dy;
    expect(automationY, greaterThan(abilitiesY));
    expect(pluginsY, greaterThan(automationY), reason: '自动化任务排在插件上面，同属 能力 组');

    await tester.tap(find.text(_zh.catalogSchedules));
    await tester.pumpAndSettle();
    expect(find.byType(SchedulesPage), findsOneWidget);
    Navigator.of(tester.element(find.byType(SchedulesPage))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.text(_zh.hubPlugins));
    await tester.pumpAndSettle();
    expect(find.byType(PluginsScreen), findsOneWidget);
  });

  testWidgets('消息和设置 tab 的内容从状态栏下面开始，没有预留顶部空行', (tester) async {
    await _pumpShell(tester);

    await tester.tap(find.byKey(HomeTabBar.keyFor(HomeTab.messages)));
    await tester.pumpAndSettle();
    final dateTop = tester.getTopLeft(find.byKey(const ValueKey('digest-date-filter'))).dy;
    expect(dateTop, lessThan(30), reason: '消息 tab 不再为空顶栏预留 56dp');

    await tester.tap(find.byKey(HomeTabBar.keyFor(HomeTab.settings)));
    await tester.pumpAndSettle();
    final searchTop = tester.getTopLeft(find.byKey(const ValueKey('settings-search'))).dy;
    expect(searchTop, lessThan(90), reason: '设置 tab 不再为空顶栏预留 56dp');
  });

  testWidgets('每次划开左侧抽屉只发一次节流刷新，不强制全量重读', (tester) async {
    final sessions = _CountingSessions();
    await _pumpShell(tester, overrides: [sessionsProvider.overrideWith(() => sessions)]);
    expect(sessions.refreshes, 0, reason: '首屏列表由 provider 自己读，不算抽屉打开');
    expect(sessions.reloads, 0);

    await tester.dragFrom(const Offset(20, 300), const Offset(280, 0));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('brand')), findsOneWidget);
    expect(sessions.refreshes, 1);
    expect(sessions.reloads, 0, reason: '抽屉打开要走 20 秒节流，只有下拉刷新/错误重试才强制重读');

    // Close it, open again: still the throttled path (the controller skips a
    // second full read inside its throttle window).
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(20, 300), const Offset(280, 0));
    await tester.pumpAndSettle();
    expect(sessions.refreshes, 2);
    expect(sessions.reloads, 0);
  });

  testWidgets('设置 is a root page under the bar, not a pushed one', (tester) async {
    await _pumpShell(tester);

    await tester.tap(find.byKey(HomeTabBar.keyFor(HomeTab.settings)));
    await tester.pumpAndSettle();

    expect(_tab(tester), HomeTab.settings);
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.text(_chat), findsNothing);
    // The hub itself, not an empty frame.
    expect(find.byKey(const ValueKey('settings-search')), findsOneWidget);
    // Shown in place: nothing was pushed, so the root route is still the shell.
    expect(find.byType(HomeShell), findsOneWidget);
    expect(Navigator.of(tester.element(find.byType(HomeShell))).canPop(), isFalse);
  });

  testWidgets('back on another tab returns to 对话 first', (tester) async {
    await _pumpShell(tester);

    await tester.tap(find.byKey(HomeTabBar.keyFor(HomeTab.settings)));
    await tester.pumpAndSettle();
    expect(_tab(tester), HomeTab.settings);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(_tab(tester), HomeTab.chats);
    expect(find.text(_chat), findsOneWidget);
    expect(find.byType(SettingsScreen), findsNothing);
    // The shell itself stays: the pop was intercepted, not the route popped.
    expect(find.byType(HomeShell), findsOneWidget);
  });

  testWidgets('back on another tab comes before the drawer left open over it', (tester) async {
    await _pumpShell(tester, drawerOpen: true);
    // A tab other than 对话 with something pulled over it (a deep link would).
    ProviderScope.containerOf(tester.element(find.byType(HomeShell)))
        .read(homeTabProvider.notifier)
        .select(HomeTab.settings);
    await tester.pumpAndSettle();
    expect(_tab(tester), HomeTab.settings);
    expect(find.byType(SettingsScreen), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    // The tab step wins: the drawer is still over the conversation.
    expect(_tab(tester), HomeTab.chats);
    expect(find.byKey(const ValueKey('brand')), findsOneWidget, reason: '抽屉还盖在上面');

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    // Now the usual order has its turn.
    expect(_tab(tester), HomeTab.chats);
    expect(find.byKey(const ValueKey('brand')), findsNothing);
  });

  testWidgets('the bar shows on a phone and is gone on a wide window', (tester) async {
    await _pumpShell(tester);
    expect(find.byKey(HomeTabBar.barKey), findsOneWidget);

    // ≥840: the left column is the level-1 navigation (rail here, the
    // sidebar at 1200), so the bar is not drawn.
    await _pumpShell(tester, logical: _railWindow);
    expect(find.byKey(HomeTabBar.barKey), findsNothing);
    expect(find.byKey(const ValueKey('rail-settings')), findsOneWidget);
    expect(find.text(_chat), findsOneWidget);

    await _pumpShell(tester, logical: _sidebarWindow);
    expect(find.byKey(HomeTabBar.barKey), findsNothing);
    expect(find.byKey(const ValueKey('persistent-sidebar')), findsOneWidget);
  });

  testWidgets('the rail\'s 消息 and ⚙ keys switch tabs', (tester) async {
    await _pumpShell(tester, logical: _railWindow);
    expect(find.byKey(const ValueKey('rail-messages')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('rail-messages')));
    await tester.pumpAndSettle();

    // A wide window has no tab bar; the rail is the level-1 navigation.
    expect(find.byKey(HomeTabBar.barKey), findsNothing);
    expect(_tab(tester), HomeTab.messages);
    expect(find.byType(DigestPage), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('rail-settings')));
    await tester.pumpAndSettle();
    expect(_tab(tester), HomeTab.settings);
    expect(find.byType(SettingsScreen), findsOneWidget);
  });

  testWidgets('宽屏持久侧边栏保留身份栏，消息仍可从那里进入', (tester) async {
    await _pumpShell(tester, logical: _sidebarWindow);
    expect(find.byKey(const ValueKey('persistent-sidebar')), findsOneWidget);
    expect(find.byKey(HomeTabBar.barKey), findsNothing);

    await tester.tap(find.byKey(const ValueKey('identity-messages')));
    await tester.pumpAndSettle();

    expect(_tab(tester), HomeTab.messages);
    // Beside the sidebar, in place.
    expect(find.byType(DigestPage), findsOneWidget);
    expect(find.byKey(const ValueKey('persistent-sidebar')), findsOneWidget);
  });

  testWidgets('the rail\'s ⚙ switches to the 设置 tab', (tester) async {
    await _pumpShell(tester, logical: _railWindow);

    await tester.tap(find.byKey(const ValueKey('rail-settings')));
    await tester.pumpAndSettle();

    expect(_tab(tester), HomeTab.settings);
    expect(find.byType(SettingsScreen), findsOneWidget);
  });

  testWidgets('拉出的抽屉不再显示底部四个入口，设置仍从底部 tab 进入', (tester) async {
    await _pumpShell(tester, drawerOpen: true);
    expect(_tab(tester), HomeTab.chats);
    expect(find.byKey(const ValueKey('brand')), findsOneWidget);
    expect(find.byKey(const ValueKey('identity-host-controls')), findsNothing);
    expect(find.byKey(const ValueKey('identity-host-switcher')), findsNothing);
    expect(find.byKey(const ValueKey('identity-messages')), findsNothing);
    expect(find.byTooltip(_zh.hubSettingsAllFeatures), findsNothing);

    // Close the drawer, then the home tab bar still reaches 设置 in place.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(HomeTabBar.keyFor(HomeTab.settings)));
    await tester.pumpAndSettle();

    expect(_tab(tester), HomeTab.settings);
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(Navigator.of(tester.element(find.byType(HomeShell))).canPop(), isFalse);
  });

  testWidgets('the keyboard leaves the bar where it is', (tester) async {
    await _pumpShell(tester);
    final bar = find.byKey(HomeTabBar.barKey);
    expect(bar, findsOneWidget);
    final restingTop = tester.getTopLeft(bar).dy;

    // The Scaffold doesn't resize for the keyboard: the bar stays put under it,
    // so the page does not move when the keyboard comes or goes.
    tester.view.viewInsets = const FakeViewPadding(bottom: 300 * _dpr);
    await tester.pumpAndSettle();
    expect(bar, findsOneWidget);
    expect(tester.getTopLeft(bar).dy, restingTop);

    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(bar, findsOneWidget);
    expect(tester.getTopLeft(bar).dy, restingTop);
  });
}
