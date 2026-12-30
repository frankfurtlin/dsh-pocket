// Golden baselines for the pages the app still has after 1.2.2 (local engine,
// account and tavern removed). They pin layout, grouping and which rows exist —
// not glyphs: Flutter tests render text in the Ahem block font, so every CJK
// character shows as a box. That is fine here (the baseline is self-consistent
// and the pages' text is asserted separately where it matters), but never read
// a baseline for wording.
//
// 字形为 Ahem（Flutter 测试的默认字体，中文会渲染成方块），基线只验证布局、
// 分组与行数，不验证文案或字形。Glyphs are Ahem: layout only, never wording.
//
// Everything below is deterministic: a fixed 1080×2400 surface at dpr 3 (a
// 360×800 logical phone; the settings hub and 全部功能 get a taller surface so
// their groups fit), a pinned text scale, fixed frame pumps instead of timers,
// and providers overridden or fed from mock preferences. No test opens a
// socket: there is no active host in any of them, so the host link, session
// list and plugin inventory all resolve to their "not connected" values.
//
// Regenerate the baselines after an intended UI change:
//   flutter test --update-goldens test/golden
// Then run it without --update-goldens to prove the baselines match.
//
// 兴趣推送 (DigestPage) reads its cached snapshot through the
// `top.frankfurtlin.dshpocket/digest` method channel (the Kotlin side does the
// download); the test pins DigestApi.native — the test host is never an Android
// device — and hands that channel a fixed payload, so no request leaves the
// process and the page's two item cards come from a constant.

import 'dart:convert';

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/digest/digest_page.dart';
import 'package:dsh_app/digest/digest_tile.dart' show DigestTile;
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/remote/relay/relay_backend.dart';
import 'package:dsh_app/remote/web/web_host_config.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/models_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/plugins/native/native_state.dart';
import 'package:dsh_app/state/terminal_state.dart';
import 'package:dsh_app/ui/common/feature_tile.dart';
import 'package:dsh_app/ui/features/all_features_page.dart';
import 'package:dsh_app/ui/remote/remote_screen.dart';
import 'package:dsh_app/ui/settings/settings_screen.dart';
import 'package:dsh_app/ui/terminal/terminal_page.dart';
import 'package:dsh_app/ui/session/conversation_overview.dart';
import 'package:dsh_app/ui/terminal/terminal_screen.dart' show TerminalCardFrame;
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_client/dsh_client.dart' show SessionSummary, TerminalEnvironment, TerminalInfo, TerminalShell;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart' show Terminal;

/// A 360×800 logical phone.
const _phone = Size(1080, 2400);

/// 360×1300 logical: tall enough for the hub's first three groups at once.
const _tallPage = Size(1080, 3900);

const _dpr = 3.0;

final _zh = lookupL10n(AppLocale.zhCN);

/// Give async providers a fixed number of frames; never wait on real time.
Future<void> _frames(WidgetTester tester, [int frames = 12]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pumpPage(
  WidgetTester tester,
  Widget home, {
  List<Override> overrides = const [],
  Size physical = _phone,
}) async {
  tester.view.physicalSize = physical;
  tester.view.devicePixelRatio = _dpr;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildLightTheme(),
        locale: AppLocale.zhCN,
        supportedLocales: AppLocale.supported,
        localizationsDelegates: appLocalizationsDelegates,
        // Pin the text scale: a desktop with a system text size would
        // otherwise reflow every row and break the baseline.
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
          child: child!,
        ),
        home: home,
      ),
    ),
  );
  await _frames(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const digestChannel = MethodChannel('top.frankfurtlin.dshpocket/digest');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final wasDigestNative = DigestApi.native;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DigestApi.forgetCached();
    AppLocale.use(AppLocale.zhCN);
    // The digest tab's data comes from the Kotlin side; the test host isn't one.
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
    messenger.setMockMethodCallHandler(digestChannel, (call) async {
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
    messenger.setMockMethodCallHandler(digestChannel, null);
    DigestApi.native = wasDigestNative;
    DigestApi.jsonFetcher = null;
  });

  testWidgets('settings hub: AI / 能力 / 外观 with 兴趣推送 still there', (tester) async {
    await _pumpPage(
      tester,
      const SettingsScreen(rootTab: true),
      overrides: [operatingSystemProvider.overrideWithValue('android')],
      physical: _tallPage,
    );
    expect(find.text(_zh.hubGroupAi), findsOneWidget);
    expect(find.text(_zh.hubGroupCapabilities), findsOneWidget);
    expect(find.text(_zh.catalogSchedules), findsOneWidget);
    expect(find.text(_zh.hubPlugins), findsOneWidget);
    expect(find.text(_zh.hubSettingsAppearance), findsOneWidget);
    expect(find.text(_zh.digestPushSubtitle), findsOneWidget);
    await expectLater(find.byType(SettingsScreen), matchesGoldenFile('golden/settings_hub_zh.png'));
  });

  testWidgets('remote hosts: a web-login row and both add entries, offline', (tester) async {
    const host = WebHostConfig(id: 'web-golden', name: 'dsh', baseUrl: 'https://dsh.example.com', username: 'frank');
    SharedPreferences.setMockInitialValues({
      HostsController.webPrefsKey: jsonEncode([host.toJson()]),
    });
    await _pumpPage(
      tester,
      const RemoteScreen(),
      overrides: [
        operatingSystemProvider.overrideWithValue('android'),
        // The relay stays off: no socket, and the page's relay row is absent.
        relayBackendProvider.overrideWithValue(const UnavailableRelayBackend()),
      ],
    );
    expect(find.text(_zh.webLoginTitle), findsOneWidget);
    expect(find.text('dsh'), findsOneWidget);
    expect(find.text('frank@dsh.example.com'), findsOneWidget);
    expect(find.text(_zh.webLoginAdd), findsOneWidget);
    expect(find.text(_zh.remoteSshHosts), findsOneWidget);
    expect(find.text(_zh.remoteSshDirect), findsOneWidget);
    await expectLater(find.byType(RemoteScreen), matchesGoldenFile('golden/remote_hosts_zh.png'));
  });

  // 语音页（识别方式 / 实时字幕 / 通话）在 1.2.2 随语音输入与语音通话删除，
  // 它和 golden 基线 golden/voice_settings_zh.png 一起没了。

  testWidgets('interest brief: today by default, collapsible brief above the day\'s messages', (tester) async {
    final items = [
      for (final item in (_digestFeed['items'] as List))
        {...(item as Map<String, Object?>), 'feedAt': _digestFeed['generatedAt'], 'tier': 'P2'},
    ];
    final archive = {...items.first, 'id': 'item-old', 'title': '更早的一条', 'feedAt': '2026-11-26T08:00:00+08:00'};
    DigestApi.forgetCached();
    DigestApi.jsonFetcher = (url) async {
      if (url.endsWith('/summary.json')) {
        return jsonEncode({'schema': 1, 'id': '20261127-08', 'at': _digestFeed['generatedAt'], 'items': items});
      }
      if (url.contains('/timeline')) {
        final date = Uri.parse(url).queryParameters['date'];
        return jsonEncode({
          'ok': true,
          'items': date == null ? [...items, archive] : items,
          'hasMore': false,
        });
      }
      throw StateError('unexpected $url');
    };
    await _pumpPage(
      tester,
      DigestPage(now: DateTime(2026, 11, 27)),
      overrides: [operatingSystemProvider.overrideWithValue('android')],
    );

    expect(find.byKey(const ValueKey('digest-brief-title')), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-brief-toggle')), findsOneWidget);
    expect(find.byKey(const ValueKey('digest-date-filter')), findsOneWidget);
    expect(find.byType(DigestTile), findsNWidgets(4));
    expect(find.byKey(const ValueKey('digest-brief-done')), findsOneWidget);
    expect(find.text('更早的一条'), findsNothing);
    await expectLater(find.byType(DigestPage), matchesGoldenFile('golden/digest_brief_zh.png'));
  });

  testWidgets('interest brief: before today\'s first brief, yesterday\'s summary is not rendered', (tester) async {
    final items = [
      for (final item in (_digestFeed['items'] as List))
        {...(item as Map<String, Object?>), 'feedAt': _digestFeed['generatedAt'], 'tier': 'P2'},
    ];
    DigestApi.forgetCached();
    DigestApi.jsonFetcher = (url) async {
      if (url.endsWith('/summary.json')) {
        return jsonEncode({'schema': 1, 'id': '20261126-18', 'at': '2026-11-26T18:15:00+08:00', 'items': items});
      }
      if (url.contains('/timeline')) {
        return jsonEncode({'ok': true, 'items': const [], 'hasMore': false});
      }
      throw StateError('unexpected $url');
    };
    await _pumpPage(
      tester,
      DigestPage(now: DateTime(2026, 11, 27, 0, 6)),
      overrides: [operatingSystemProvider.overrideWithValue('android')],
    );

    expect(find.byKey(const ValueKey('digest-brief-toggle')), findsNothing);
    expect(find.byKey(const ValueKey('digest-brief-pending')), findsOneWidget);
    expect(find.byType(DigestTile), findsNothing);
    expect(find.text(_zh.digestDateEmptyTitle), findsOneWidget);
    await expectLater(find.byType(DigestPage), matchesGoldenFile('golden/digest_brief_pending_zh.png'));
  });

  testWidgets('interest brief: left swipe reveals the 已读 action on the right', (tester) async {
    final items = [
      for (final item in (_digestFeed['items'] as List))
        {...(item as Map<String, Object?>), 'feedAt': _digestFeed['generatedAt'], 'tier': 'P2'},
    ];
    DigestApi.forgetCached();
    DigestApi.jsonFetcher = (url) async {
      if (url.endsWith('/summary.json')) {
        return jsonEncode({'schema': 1, 'id': '20261127-08', 'at': _digestFeed['generatedAt'], 'items': items});
      }
      if (url.contains('/timeline')) {
        return jsonEncode({'ok': true, 'items': items, 'hasMore': false});
      }
      throw StateError('unexpected $url');
    };
    await _pumpPage(
      tester,
      DigestPage(now: DateTime(2026, 11, 27)),
      overrides: [operatingSystemProvider.overrideWithValue('android')],
    );
    final tile = find.ancestor(of: find.text('手机端 golden 基线').first, matching: find.byType(DigestTile)).first;
    await tester.ensureVisible(tile);
    final rect = tester.getRect(tile);
    await tester.dragFrom(rect.center, const Offset(-120, 0));
    await _frames(tester);
    expect(find.byKey(const ValueKey('digest-swipe-action-item-1')), findsOneWidget);
    expect(find.text(_zh.digestMarkRead), findsOneWidget);
    expect(find.byType(DigestPage), findsOneWidget);
    await expectLater(find.byType(DigestPage), matchesGoldenFile('golden/digest_swipe_zh.png'));
  });

  testWidgets('interest feed: the item cards', (tester) async {
    await _pumpPage(
      tester,
      DigestPage(now: DateTime(2026, 11, 27)),
      overrides: [operatingSystemProvider.overrideWithValue('android')],
    );
    // 没有大标题、没有开关；卡片只钉标题 + 一句摘要，要点在阅读器里。
    expect(find.text(_zh.digestPushTitle), findsNothing);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(find.byType(DigestTile), findsNWidgets(2));
    expect(find.text('手机端 golden 基线'), findsOneWidget);
    expect(find.text('一句话：基线只钉布局，不钉文案。'), findsOneWidget);
    expect(find.text('· '), findsNothing);
    expect(find.text('每页一张基线图'), findsNothing);
    await expectLater(find.byType(DigestPage), matchesGoldenFile('golden/digest_zh.png'));
  });

  testWidgets('terminal page: the dark card, its tabs and the key row', (tester) async {
    await _pumpPage(
      tester,
      const TerminalPage(sessionId: _terminalSession),
      overrides: [
        operatingSystemProvider.overrideWithValue('android'),
        terminalWorkspaceProvider(_terminalSession).overrideWith(() => _GoldenTerminalWorkspace(_terminalSession)),
      ],
    );
    expect(find.text(_zh.botsTerminal), findsWidgets);
    // The screen is xterm's own painter (no Flutter text widgets inside the
    // card), so assert the card and the key row's own widgets by type/key.
    expect(find.byType(TerminalCardFrame), findsOneWidget);
    expect(find.byKey(const ValueKey('terminal-new')), findsOneWidget);
    await expectLater(find.byType(TerminalPage), matchesGoldenFile('golden/terminal_zh.png'));
  });

  testWidgets('all features: the feature grid', (tester) async {
    await _pumpPage(
      tester,
      const AllFeaturesPage(),
      overrides: [operatingSystemProvider.overrideWithValue('android')],
      physical: _tallPage,
    );
    expect(find.text(_zh.catalogAllFeatures), findsWidgets);
    expect(find.byType(FeatureTile), findsWidgets);
    expect(find.byKey(const ValueKey('all-feature-schedules')), findsNothing);
    expect(find.byKey(const ValueKey('all-feature-plugins')), findsNothing);
    expect(find.byKey(const ValueKey('all-feature-cordis')), findsOneWidget);
    expect(find.byKey(const ValueKey('all-feature-agent-team')), findsOneWidget);
    await expectLater(find.byType(AllFeaturesPage), matchesGoldenFile('golden/all_features_zh.png'));
  });

  testWidgets('conversation side panel: six 当前对话 cards, no heading/rows', (tester) async {
    const session = 'golden-panel-session';
    await _pumpPage(
      tester,
      const Scaffold(body: ConversationOverview(sessionId: session)),
      overrides: [
        chatProvider(session).overrideWith(() => _PanelChat(session)),
        sessionsProvider.overrideWith(_PanelSessions.new),
        activeConnectionProvider.overrideWithValue(const AsyncData(null)),
        currentModelCatalogProvider.overrideWithValue(null),
        nativeSessionActionsProvider.overrideWithValue(const []),
      ],
      physical: _tallPage,
    );
    expect(find.text(_zh.catalogCurrentChat), findsNothing);
    for (final id in ['session-detail', 'artifacts', 'files', 'terminal', 'jobs', 'skills']) {
      expect(find.byKey(ValueKey('current-chat-$id')), findsOneWidget, reason: id);
    }
    for (final id in ['export', 'plan-goal', 'subagents', 'reference']) {
      expect(find.byKey(ValueKey('current-chat-$id')), findsNothing, reason: id);
    }
    await expectLater(find.byType(Scaffold), matchesGoldenFile('golden/conversation_features_zh.png'));
  });
}

class _PanelChat extends ChatController {
  _PanelChat(super.sessionId);

  @override
  ChatState build() => const ChatState(title: '侧栏里的对话', loading: false);
}

class _PanelSessions extends SessionsController {
  @override
  Future<List<SessionSummary>> build() async => const [];
}

/// A terminal page with one live tab, no Host behind it. The tab's screen has
/// a little output so the golden shows the card's real geometry; input stays
/// writable so the key row is drawn enabled.
const _terminalSession = 'golden-session';

class _GoldenTerminalWorkspace extends TerminalWorkspace {
  _GoldenTerminalWorkspace(super.sessionId);

  @override
  TerminalWorkspaceState build() {
    final terminal = Terminal(maxLines: 1000)
      ..write('\$ dsh --version\r\n')
      ..write('1.2.2\r\n')
      ..write('\$ ls\r\n')
      ..write('app  docs  packages  tooling\r\n')
      ..write('\$ ');
    return TerminalWorkspaceState(
      loading: false,
      tabs: [
        TerminalTab(
          id: 'golden-tab',
          terminal: terminal,
          title: 'zsh',
          phase: TerminalPhase.live,
          writable: true,
          info: const TerminalInfo(
            id: 'golden-tab',
            title: 'zsh',
            shell: TerminalShell(path: '/bin/zsh', name: 'zsh'),
            cwd: '/home/me/project',
          ),
        ),
      ],
      selectedId: 'golden-tab',
      environment: const TerminalEnvironment(cwd: '/home/me/project'),
    );
  }
}

/// A fixed feed for 兴趣推送: enough for two cards, no URL that a tap could open.
/// The first item carries the host-side `aiSummary`, the second one does not:
/// the baseline covers both the summary layout and the fallback.
const _digestFeed = {
  'generatedAt': '2026-11-27T08:00:00+08:00',
  'items': [
    {
      'id': 'item-1',
      'title': '手机端 golden 基线',
      'summary': '为当前界面固定视觉基线，防止布局回归。',
      'source': 'DSH Pocket',
      'url': '',
      'publishedAt': '2026-11-27',
      'tags': ['测试', '界面'],
      'aiSummary': {
        'tldr': '一句话：基线只钉布局，不钉文案。',
        'points': ['每页一张基线图', '文案单独断言', '字形是 Ahem 方块'],
        'why': '布局回归要能一眼看出来。',
        'lang': 'zh',
        'model': 'qwen3.8-flash',
        'at': '2026-11-27T08:00:00+08:00',
      },
    },
    {
      'id': 'item-2',
      'title': '删掉的东西不再回来',
      'summary': '本机引擎、账号与酒馆页面都已移除。',
      'source': 'DSH Pocket',
      'url': '',
      'publishedAt': '2026-11-26',
      'tags': ['记录'],
    },
  ],
};
