// The conversation side panel now has no 信息/插件 tabs, no workspace/model/host
// rows, no heading, no foot shortcuts and only six 当前对话 cards.

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/plugins/native/native_state.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/ui/common/segmented_pill.dart';
import 'package:dsh_app/ui/features/current_chat_features.dart';
import 'package:dsh_app/ui/features/feature_catalog.dart';
import 'package:dsh_app/ui/session/conversation_overview.dart';
import 'package:dsh_app/ui/session/conversation_panel.dart';
import 'package:dsh_app/ui/session/session_artifacts.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_client/dsh_client.dart' show SessionSummary;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _session = 'panel-session';
final _zh = lookupL10n(AppLocale.zhCN);

class _FakeChat extends ChatController {
  _FakeChat(super.sessionId);

  @override
  ChatState build() => const ChatState(title: '侧栏里的对话', loading: false);
}

class _FakeSessions extends SessionsController {
  @override
  Future<List<SessionSummary>> build() async => const [];
}

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  VoidCallback? onClose,
  Size logical = const Size(360, 1400),
}) async {
  tester.view.physicalSize = logical * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        chatProvider(_session).overrideWith(() => _FakeChat(_session)),
        sessionsProvider.overrideWith(_FakeSessions.new),
        nativeSessionActionsProvider.overrideWithValue(const []),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildLightTheme(),
        locale: AppLocale.zhCN,
        supportedLocales: AppLocale.supported,
        localizationsDelegates: appLocalizationsDelegates,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 360, height: logical.height, child: child),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pumpOverview(WidgetTester tester, {VoidCallback? onClose}) => _pump(
  tester,
  ConversationOverview(sessionId: _session, onClose: onClose),
  onClose: onClose,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('侧栏只保留六张当前对话卡片，去掉工作区 / 模型 / 主机、分组标题和另外四张卡', (tester) async {
    await _pumpOverview(tester);

    expect(currentChatFeatures.length, 10, reason: '全部功能仍保留完整的当前对话组');
    expect(CurrentChatFeatures.cardIds, ['session-detail', 'artifacts', 'files', 'terminal', 'jobs', 'skills']);
    expect(find.text(_zh.catalogCurrentChat), findsNothing);
    expect(find.byKey(const ValueKey('overview-model')), findsNothing);
    expect(find.text('工作区'), findsNothing);
    expect(find.text('模型'), findsNothing);
    expect(find.text('主机'), findsNothing);

    for (final id in CurrentChatFeatures.cardIds) {
      final item = currentChatFeatures.firstWhere((item) => item.id == id);
      final card = find.byKey(ValueKey('current-chat-$id'));
      expect(card, findsOneWidget, reason: id);
      expect(
        find.descendant(of: card, matching: find.text(item.titleIn(_zh))),
        findsOneWidget,
        reason: id,
      );
      expect(
        find.descendant(of: card, matching: find.text(item.summary)),
        findsOneWidget,
        reason: id,
      );
    }
    for (final id in ['export', 'plan-goal', 'subagents', 'reference']) {
      expect(find.byKey(ValueKey('current-chat-$id')), findsNothing, reason: id);
    }
  });

  testWidgets('点卡片先收侧栏，再打开这个对话对应的功能页', (tester) async {
    var closed = 0;
    await _pumpOverview(tester, onClose: () => closed++);

    await tester.tap(find.byKey(const ValueKey('current-chat-artifacts')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(closed, 1);
    final page = tester.widget<SessionArtifactsPage>(find.byType(SessionArtifactsPage));
    expect(page.sessionId, _session, reason: '打开的是侧栏这个对话，不是别的对话');
  });

  testWidgets('侧栏顶部没有 信息 / 插件 切换，底部没有 插件 / 设置 快捷按钮', (tester) async {
    await _pump(
      tester,
      ConversationPanel(sessionId: _session, onClose: () {}),
      logical: const Size(360, 800),
    );

    expect(find.byType(SegmentedPill<String>), findsNothing);
    expect(find.text('信息'), findsNothing);
    expect(find.text(_zh.hubPlugins), findsNothing);
    expect(find.byKey(const ValueKey('quick-panel-plugins')), findsNothing);
    expect(find.byKey(const ValueKey('quick-panel-settings')), findsNothing);
    expect(find.byKey(const ValueKey('pane-open-full')), findsOneWidget);
  });
}
