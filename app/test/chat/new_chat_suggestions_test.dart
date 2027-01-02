// 新会话建议：优先结合最近的会话、置顶会话和当前工作区，点击填入真实的历史引用。

import 'dart:async';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/state/workspaces_state.dart';
import 'package:dsh_app/ui/chat/empty_actions.dart';
import 'package:dsh_app/ui/chat/empty_state.dart';
import 'package:dsh_app/ui/chat/mention/mention_syntax.dart';
import 'package:dsh_app/ui/chat/mention/mention_text_controller.dart';
import 'package:dsh_app/ui/chat/new_chat_suggestions.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _now = DateTime(2027, 1, 2, 12);

SessionSummary _session(
  String id,
  String title, {
  int minutesAgo = 0,
  bool running = false,
  bool agentAvailable = true,
}) => SessionSummary(
  sessionId: id,
  updatedAt: _now.subtract(Duration(minutes: minutesAgo)),
  running: running,
  blank: false,
  agentAvailable: agentAvailable,
  cwd: '/root/workspace/dsh-pocket',
  origin: 'human',
  projections: SessionProjections(1, {'title': title}),
  projectionsKind: 'sequenced',
);

class _FakeSessions extends SessionsController {
  _FakeSessions(this.rows);
  final List<SessionSummary> rows;

  @override
  Future<List<SessionSummary>> build() async => rows;
}

class _FakeWorkspaces extends WorkspacesController {
  _FakeWorkspaces(this.pinned);
  final List<String> pinned;

  @override
  WorkspacesState build() => WorkspacesState(
    status: WorkspacesStatus.ready,
    pinnedSessionIds: pinned,
    archivedSessionIds: const [],
  );
}

class _GatedSessions extends SessionsController {
  _GatedSessions(this.rowsFuture);
  final Future<List<SessionSummary>> rowsFuture;

  @override
  Future<List<SessionSummary>> build() => rowsFuture;
}

class _ReferenceCarrier extends DshCarrier {
  _ReferenceCarrier(this.mode, {this.allowed = true});

  /// ok / lookupNotFound / missing / transient
  final String mode;
  final bool allowed;
  int calls = 0;

  @override
  String get kind => 'memory';

  @override
  DshTracer? get tracer => null;

  @override
  bool allowsEndpoint(String endpoint) =>
      allowed || (endpoint != 'fileReferences/list' && endpoint != 'sessionReferenceResolver/candidates');

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    calls++;
    if (endpoint != 'sessionReferenceResolver/candidates') {
      return const RpcError(DshRemoteException('gateway/invocation-unavailable', 'missing'));
    }
    return switch (mode) {
      'ok' => const RpcOk([]),
      'lookupNotFound' => const RpcError(DshRemoteException('gateway/lookup-not-found', 'not live')),
      'missing' => const RpcError(DshRemoteException('gateway/invocation-unavailable', 'missing')),
      _ => const RpcError(DshRemoteException('gateway/internal', 'temporary')),
    };
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) => throw UnsupportedError('no streams');

  @override
  Future<void> close() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    AppLocale.use(AppLocale.zhCN);
  });

  test('recent sessions and workspace make contextual suggestions with real session references', () {
    final latest = _session('s1', '修复登录回传', minutesAgo: 10);
    final second = _session('s2', '补消息源', minutesAgo: 60);
    final third = _session('s3', '整理租约', minutesAgo: 120);
    final workspace = Workspace(
      workspaceId: 'w1',
      path: '/root/workspace/dsh-pocket',
      title: 'dsh-pocket',
      sessionIds: ['s1', 's2'],
    );

    final suggestions = buildNewChatSuggestions(
      now: _now,
      sessions: [latest, second, third],
      currentWorkspace: workspace,
      canReferenceSessions: true,
    );

    expect(suggestions.map((s) => s.label).toList(), ['接着上次', '复盘最近', '回到项目', '给点新点子']);
    expect(suggestions.map((s) => s.detail).toList(), ['修复登录回传', '近2天·3条', 'dsh-pocket', '基于近2天']);
    expect(suggestions[0].prompt, contains(formatSessionMention('s1', '修复登录回传')));
    expect(suggestions[1].prompt, contains(formatSessionMention('s1', '修复登录回传')));
    expect(suggestions[1].prompt, contains(formatSessionMention('s2', '补消息源')));
    expect(suggestions[1].prompt, contains(formatSessionMention('s3', '整理租约')));
    expect(suggestions[2].prompt, contains('dsh-pocket'));
    expect(suggestions[3].prompt, contains(formatSessionMention('s1', '修复登录回传')));
    expect(suggestions[3].prompt, contains(formatSessionMention('s2', '补消息源')));
  });

  test('running latest session becomes a progress card', () {
    final running = _session('s1', '跑一轮回归', minutesAgo: 5, running: true);
    final suggestions = buildNewChatSuggestions(
      now: _now,
      sessions: [running],
      currentWorkspace: null,
      canReferenceSessions: true,
    );

    expect(suggestions.first.label, '盯下进度');
    expect(suggestions.first.detail, '有会话正在跑');
    expect(suggestions.first.prompt, contains(formatSessionMention('s1', '跑一轮回归')));
  });

  test('pinned session takes the context card and plain mode avoids raw session markup', () {
    final latest = _session('s1', '修复登录回传', minutesAgo: 10);
    final pinned = _session('s2', '补消息源', minutesAgo: 60);
    final workspace = Workspace(
      workspaceId: 'w1',
      path: '/root/workspace/dsh-pocket',
      title: 'dsh-pocket',
      sessionIds: ['s1', 's2'],
    );

    final suggestions = buildNewChatSuggestions(
      now: _now,
      sessions: [latest, pinned],
      currentWorkspace: workspace,
      pinnedSessionIds: ['s2'],
      canReferenceSessions: false,
    );

    expect(suggestions.map((s) => s.label).toList(), ['接着上次', '复盘最近', '回看置顶', '给点新点子']);
    expect(suggestions[2].detail, '补消息源');
    expect(suggestions[2].prompt, contains('「补消息源」'));
    for (final s in suggestions) {
      expect(s.prompt, isNot(contains('dsh-session:')));
    }
  });

  test('no history shows four grounded fallbacks', () {
    final suggestions = buildNewChatSuggestions(
      now: _now,
      sessions: const [],
      currentWorkspace: null,
      canReferenceSessions: true,
    );

    expect(suggestions.map((s) => s.label).toList(), ['看看这里', '找点活干', '检查 Git', '写个小脚本']);
    for (final s in suggestions) {
      expect(s.prompt, isNot(contains('dsh-session:')));
    }
  });

  test('long session titles are compacted for card details', () {
    final compact = compactSuggestionText('APP端新会话推荐的四个问题太笨了');
    expect(compact.endsWith('…'), isTrue);
    expect(compact.length, lessThan('APP端新会话推荐的四个问题太笨了'.length));
    expect(compactSuggestionText('补消息源'), '补消息源');
    expect(compactSuggestionText('a\n b\tc'), 'a b c');
  });

  test('recap and ideas only use sessions updated in the last 48 hours', () {
    final recentA = _session('s1', '近两天甲', minutesAgo: 30);
    final recentB = _session('s2', '近两天乙', minutesAgo: 60 * 20);
    final old = _session('s3', '三天前旧会话', minutesAgo: 60 * 72);
    final suggestions = buildNewChatSuggestions(
      now: _now,
      sessions: [old, recentB, recentA],
      currentWorkspace: null,
      canReferenceSessions: true,
    );

    expect(suggestions.map((s) => s.label).toList(), ['接着上次', '复盘最近', '看看这里', '给点新点子']);
    expect(suggestions[1].detail, '近2天·2条');
    for (final index in [1, 3]) {
      final prompt = suggestions[index].prompt;
      expect(prompt, contains(formatSessionMention('s1', '近两天甲')));
      expect(prompt, contains(formatSessionMention('s2', '近两天乙')));
      expect(prompt, isNot(contains('三天前旧会话')));
    }
  });

  test('the 48-hour window keeps at most three most recent session references', () {
    final first = _session('s1', '最近一', minutesAgo: 10);
    final second = _session('s2', '最近二', minutesAgo: 60 * 8);
    final third = _session('s3', '最近三', minutesAgo: 60 * 30);
    final fourth = _session('s4', '最近四', minutesAgo: 60 * 47);
    final suggestions = buildNewChatSuggestions(
      now: _now,
      sessions: [fourth, third, second, first],
      currentWorkspace: null,
      canReferenceSessions: true,
    );

    final recap = suggestions.firstWhere((s) => s.label == '复盘最近');
    final ideas = suggestions.firstWhere((s) => s.label == '给点新点子');
    expect(recap.detail, '近2天·3条');
    for (final prompt in [recap.prompt, ideas.prompt]) {
      for (final session in [first, second, third]) {
        expect(prompt, contains(formatSessionMention(session.sessionId, session.title!)));
      }
      expect(prompt, isNot(contains('最近四')));
    }
  });

  test('recap and ideas disappear when nothing was updated in the last 48 hours', () {
    final oldA = _session('s1', '旧会话甲', minutesAgo: 60 * 72);
    final oldB = _session('s2', '旧会话乙', minutesAgo: 60 * 96);
    final suggestions = buildNewChatSuggestions(
      now: _now,
      sessions: [oldA, oldB],
      currentWorkspace: null,
      canReferenceSessions: true,
    );

    expect(suggestions.map((s) => s.label).toList(), ['接着上次', '看看这里', '找点活干', '检查 Git']);
    for (final suggestion in suggestions.where((s) => s.label != '接着上次')) {
      expect(suggestion.prompt, isNot(contains('dsh-session:')));
    }
  });

  test('suggestion prompt fills a session reference chip, also over an existing draft', () {
    final controller = MentionTextController();
    addTearDown(controller.dispose);
    final mention = formatSessionMention('s1', '修复登录回传');
    final prompt = '接着 $mention 的进度继续';

    controller.value = TextEditingValue(text: '接着 ', selection: const TextSelection.collapsed(offset: 3));
    controller.value = TextEditingValue(
      text: prompt,
      selection: TextSelection.collapsed(offset: prompt.length),
    );

    expect(controller.tokens, hasLength(1));
    expect(controller.tokens.single.kind, MentionKind.session);
    expect(controller.tokens.single.label, '修复登录回传');

    final recap = '看 @[修复登录回传](${encodeSessionReferenceUri('s1')}) '
        '@[补消息源](${encodeSessionReferenceUri('s2')})';
    controller.value = TextEditingValue(text: recap, selection: TextSelection.collapsed(offset: recap.length));
    expect(controller.tokens, hasLength(2));
    expect(controller.tokens.map((t) => t.label), ['修复登录回传', '补消息源']);
  });

  test('english locale uses the same contextual cards', () {
    addTearDown(() => AppLocale.use(AppLocale.zhCN));
    AppLocale.use(AppLocale.en);
    final latest = _session('s1', 'Fix login', minutesAgo: 10);
    final second = _session('s2', 'Add news sources', minutesAgo: 60);
    final workspace = Workspace(
      workspaceId: 'w1',
      path: '/root/workspace/dsh-pocket',
      title: 'dsh-pocket',
      sessionIds: ['s1', 's2'],
    );

    final suggestions = buildNewChatSuggestions(
      now: _now,
      sessions: [latest, second],
      currentWorkspace: workspace,
      canReferenceSessions: true,
    );

    expect(suggestions.map((s) => s.label).toList(), ['Pick up', 'Recap', 'Project', 'Fresh ideas']);
    expect(suggestions.map((s) => s.detail).toList(), ['Fix login', '2d, 2 chats', 'dsh-pocket', 'Last 2 days']);
    expect(suggestions[0].prompt, contains(formatSessionMention('s1', 'Fix login')));
  });

  test('provider combines sessions, pinned ids and workspace and falls back without reference capability', () async {
    final latest = _session('s1', '修复登录回传', minutesAgo: 10);
    final pinned = _session('s2', '补消息源', minutesAgo: 60);
    final workspace = Workspace(
      workspaceId: 'w1',
      path: '/root/workspace/dsh-pocket',
      title: 'dsh-pocket',
      sessionIds: ['s1', 's2'],
    );
    final container = ProviderContainer(
      overrides: [
        activeConnectionProvider.overrideWithValue(const AsyncData<HostConnection?>(null)),
        sessionsProvider.overrideWith(() => _FakeSessions([latest, pinned])),
        workspacesProvider.overrideWith(() => _FakeWorkspaces(['s2'])),
        selectedWorkspaceProvider.overrideWithValue(workspace),
        recentWorkspaceForNewChatProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(newChatSuggestionInputsProvider, (_, _) {});
    addTearDown(sub.close);

    await container.read(sessionsProvider.future);
    final inputs = container.read(newChatSuggestionInputsProvider);
    final suggestions = buildNewChatSuggestions(
      now: _now,
      sessions: inputs.sessions,
      currentWorkspace: inputs.currentWorkspace,
      pinnedSessionIds: inputs.pinnedSessionIds,
      canReferenceSessions: inputs.canReferenceSessions,
    );

    expect(inputs.sessionsReady, isTrue);
    expect(suggestions.map((s) => s.label).toList(), ['接着上次', '复盘最近', '回看置顶', '给点新点子']);
    for (final suggestion in suggestions) {
      expect(suggestion.prompt, isNot(contains('dsh-session:')));
    }
  });

  test('session reference support treats cold-session lookup-not-found as supported', () async {
    final cold = _session('s1', '冷会话', minutesAgo: 10, agentAvailable: false);
    final carrier = _ReferenceCarrier('lookupNotFound');
    final client = DshClient.withCarrier(carrier);
    final container = ProviderContainer(
      overrides: [
        activeConnectionProvider.overrideWithValue(
          AsyncData<HostConnection?>(HostConnection(client: client, kind: HostKind.web, hostId: 'h')),
        ),
        sessionsProvider.overrideWith(() => _FakeSessions([cold])),
        workspacesProvider.overrideWith(() => _FakeWorkspaces([])),
        selectedWorkspaceProvider.overrideWithValue(null),
        recentWorkspaceForNewChatProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    final support = container.listen(sessionReferenceSupportProvider, (_, _) {});
    addTearDown(support.close);

    await container.read(sessionsProvider.future);
    expect(await container.read(sessionReferenceSupportProvider.future), isTrue);
    expect(carrier.calls, 1, reason: '一次探测只发一个 RPC，冷会话也能确认端点存在');
    expect(await container.read(sessionReferenceSupportProvider.future), isTrue);
    expect(carrier.calls, 1, reason: '确定结论按 client 缓存');
  });

  test('session reference support falls back for missing endpoints and retries transient failures', () async {
    final latest = _session('s1', '修复登录回传', minutesAgo: 10);

    for (final mode in ['ok', 'missing']) {
      final carrier = _ReferenceCarrier(mode);
      final client = DshClient.withCarrier(carrier);
      final container = ProviderContainer(
        overrides: [
          activeConnectionProvider.overrideWithValue(
            AsyncData<HostConnection?>(HostConnection(client: client, kind: HostKind.web, hostId: 'h')),
          ),
          sessionsProvider.overrideWith(() => _FakeSessions([latest])),
          workspacesProvider.overrideWith(() => _FakeWorkspaces([])),
          selectedWorkspaceProvider.overrideWithValue(null),
          recentWorkspaceForNewChatProvider.overrideWithValue(null),
        ],
      );
      addTearDown(container.dispose);
      final support = container.listen(sessionReferenceSupportProvider, (_, _) {});
      addTearDown(support.close);

      await container.read(sessionsProvider.future);
      expect(await container.read(sessionReferenceSupportProvider.future), mode == 'ok');
      expect(carrier.calls, 1);
      container.invalidate(sessionReferenceSupportProvider);
      expect(await container.read(sessionReferenceSupportProvider.future), mode == 'ok');
      expect(carrier.calls, 1, reason: '成功或明确不支持都应缓存');
    }

    final transient = _ReferenceCarrier('transient');
    final transientClient = DshClient.withCarrier(transient);
    final container = ProviderContainer(
      overrides: [
        activeConnectionProvider.overrideWithValue(
          AsyncData<HostConnection?>(HostConnection(client: transientClient, kind: HostKind.web, hostId: 'h')),
        ),
        sessionsProvider.overrideWith(() => _FakeSessions([latest])),
        workspacesProvider.overrideWith(() => _FakeWorkspaces([])),
        selectedWorkspaceProvider.overrideWithValue(null),
        recentWorkspaceForNewChatProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    final support = container.listen(sessionReferenceSupportProvider, (_, _) {});
    addTearDown(support.close);

    await container.read(sessionsProvider.future);
    expect(await container.read(sessionReferenceSupportProvider.future), isFalse);
    expect(transient.calls, 1);
    container.invalidate(sessionReferenceSupportProvider);
    expect(await container.read(sessionReferenceSupportProvider.future), isFalse);
    expect(transient.calls, 2, reason: '瞬时失败不能永久缓存，下次要重试');

    final blocked = _ReferenceCarrier('ok', allowed: false);
    final blockedClient = DshClient.withCarrier(blocked);
    final blockedContainer = ProviderContainer(
      overrides: [
        activeConnectionProvider.overrideWithValue(
          AsyncData<HostConnection?>(HostConnection(client: blockedClient, kind: HostKind.web, hostId: 'h')),
        ),
        sessionsProvider.overrideWith(() => _FakeSessions([latest])),
        workspacesProvider.overrideWith(() => _FakeWorkspaces([])),
        selectedWorkspaceProvider.overrideWithValue(null),
        recentWorkspaceForNewChatProvider.overrideWithValue(null),
      ],
    );
    addTearDown(blockedContainer.dispose);
    final blockedSupport = blockedContainer.listen(sessionReferenceSupportProvider, (_, _) {});
    addTearDown(blockedSupport.close);
    await blockedContainer.read(sessionsProvider.future);
    expect(await blockedContainer.read(sessionReferenceSupportProvider.future), isFalse);
    expect(blocked.calls, 0, reason: 'carrier 不允许该端点时连探测都不发');
  });

  test('long workspace names stay complete in the prompt and are only shortened for the card', () {
    final latest = _session('s1', '修复登录回传', minutesAgo: 10);
    final workspace = Workspace(
      workspaceId: 'w1',
      path: '/root/workspace/dsh-pocket',
      title: '一个非常非常长的工作区名字超出卡片宽度',
      sessionIds: ['s1'],
    );
    final suggestions = buildNewChatSuggestions(
      now: _now,
      sessions: [latest],
      currentWorkspace: workspace,
      canReferenceSessions: true,
    );
    final project = suggestions.firstWhere((s) => s.label == '回到项目');
    expect(project.detail, endsWith('…'));
    expect(project.prompt, contains('一个非常非常长的工作区名字超出卡片宽度'));
  });

  test('sessions are ordered by time, titles with brackets are escaped, and English plain titles use ASCII quotes', () {
    final older = _session('s-old', '旧会话', minutesAgo: 120);
    final newest = _session('s-new', '修复 ] 问题', minutesAgo: 5);
    final suggestions = buildNewChatSuggestions(
      now: _now,
      sessions: [older, newest],
      currentWorkspace: null,
      canReferenceSessions: true,
    );
    expect(suggestions.first.detail, '修复 ] 问题');
    expect(suggestions.first.prompt, contains('@[修复 \\] 问题](dsh-session:'));

    AppLocale.use(AppLocale.en);
    addTearDown(() => AppLocale.use(AppLocale.zhCN));
    final plain = buildNewChatSuggestions(
      now: _now,
      sessions: [newest],
      currentWorkspace: null,
      canReferenceSessions: false,
    );
    expect(plain.first.prompt, contains('"修复 ] 问题"'));
  });

  test('suggestions wait for the session list before showing fallbacks', () async {
    final latest = _session('s1', '修复登录回传', minutesAgo: 10);
    final gate = Completer<List<SessionSummary>>();
    final container = ProviderContainer(
      overrides: [
        activeConnectionProvider.overrideWithValue(const AsyncData<HostConnection?>(null)),
        sessionsProvider.overrideWith(() => _GatedSessions(gate.future)),
        workspacesProvider.overrideWith(() => _FakeWorkspaces([])),
        selectedWorkspaceProvider.overrideWithValue(null),
        recentWorkspaceForNewChatProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(newChatSuggestionInputsProvider, (_, _) {});
    addTearDown(sub.close);

    expect(container.read(newChatSuggestionInputsProvider).sessionsReady, isFalse);
    gate.complete([latest]);
    await container.read(sessionsProvider.future);
    expect(container.read(newChatSuggestionInputsProvider).sessionsReady, isTrue);
  });

  test('localized cards follow the l10n passed at build time even when the global locale differs', () {
    AppLocale.use(AppLocale.zhCN);
    final en = lookupL10n(AppLocale.en);
    final latest = _session('s1', 'Fix login', minutesAgo: 10);
    final suggestions = buildNewChatSuggestions(
      now: _now,
      sessions: [latest],
      currentWorkspace: null,
      canReferenceSessions: true,
      l10n: en,
    );
    expect(suggestions.map((s) => s.label).toList(), ['Pick up', 'Look here', 'Fresh ideas', 'Quick wins']);
  });

  testWidgets('cards rebuilt from context.l10n follow a locale change', (tester) async {
    final latest = _session('s1', 'Fix login', minutesAgo: 10);
    var locale = AppLocale.zhCN;
    late StateSetter update;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          update = setState;
          return MaterialApp(
            locale: locale,
            supportedLocales: AppLocale.supported,
            localizationsDelegates: appLocalizationsDelegates,
            home: Builder(
              builder: (context) => Column(
                children: [
                  for (final suggestion in buildNewChatSuggestions(
      now: _now,
                    sessions: [latest],
                    currentWorkspace: null,
                    canReferenceSessions: true,
                    l10n: context.l10n,
                  ))
                    Text(suggestion.label),
                ],
              ),
            ),
          );
        },
      ),
    );
    expect(find.text('接着上次'), findsOneWidget);

    update(() => locale = AppLocale.en);
    await tester.pumpAndSettle();
    expect(find.text('Pick up'), findsOneWidget);
    expect(find.text('接着上次'), findsNothing);
  });

  testWidgets('new chat suggestions show four cards with details and report taps', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final latest = _session('s1', '修复登录回传', minutesAgo: 10);
    final second = _session('s2', '补消息源', minutesAgo: 60);
    final workspace = Workspace(
      workspaceId: 'w1',
      path: '/root/workspace/dsh-pocket',
      title: '项目',
      sessionIds: ['s1', 's2'],
    );
    final suggestions = buildNewChatSuggestions(
      now: _now,
      sessions: [latest, second],
      currentWorkspace: workspace,
      canReferenceSessions: true,
    );
    ChatSuggestion? tapped;

    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildLightTheme(),
          locale: AppLocale.zhCN,
          supportedLocales: AppLocale.supported,
          localizationsDelegates: appLocalizationsDelegates,
          home: Scaffold(
            body: SingleChildScrollView(
              child: ChatEmptyState(
                connected: true,
                workspace: 'dsh-pocket',
                onWorkspace: () {},
                suggestions: suggestions,
                onSuggestion: (suggestion) => tapped = suggestion,
                tips: const [],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(SuggestionCard), findsNWidgets(4));
    final cards = tester.widgetList<SuggestionCard>(find.byType(SuggestionCard)).toList();
    expect(cards.every((card) => card.showDetail), isTrue);
    expect(find.text('接着上次'), findsOneWidget);
    expect(find.text('复盘最近'), findsOneWidget);
    expect(find.text('回到项目'), findsOneWidget);
    expect(find.text('给点新点子'), findsOneWidget);

    await tester.tap(find.text('接着上次'));
    await tester.pump();
    expect(tapped?.label, '接着上次');
    expect(tapped?.prompt, contains(formatSessionMention('s1', '修复登录回传')));
  });
}
