// The conversation side panel's 信息 tab: below the Host row it carries the
// same ten 当前对话 cards as 全部功能, each acting on the panel's conversation.

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/models_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/ui/features/feature_catalog.dart';
import 'package:dsh_app/plugins/native/native_state.dart';
import 'package:dsh_app/ui/session/conversation_overview.dart';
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

Future<void> _pumpOverview(WidgetTester tester, {VoidCallback? onClose, Size logical = const Size(360, 1400)}) async {
  tester.view.physicalSize = logical * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        chatProvider(_session).overrideWith(() => _FakeChat(_session)),
        sessionsProvider.overrideWith(_FakeSessions.new),
        activeConnectionProvider.overrideWithValue(const AsyncData(null)),
        currentModelCatalogProvider.overrideWithValue(null),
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
            child: SizedBox(
              width: 360,
              height: logical.height,
              child: ConversationOverview(sessionId: _session, onClose: onClose),
            ),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('所有十个 当前对话 卡片都在 主机 下面，并沿用 全部功能 的标题与说明', (tester) async {
    await _pumpOverview(tester);

    expect(currentChatFeatures.length, 10);
    expect(find.text(_zh.catalogCurrentChat), findsOneWidget);
    final hostY = tester.getTopLeft(find.text(_zh.shellPanelHost)).dy;
    final headingY = tester.getTopLeft(find.text(_zh.catalogCurrentChat)).dy;
    expect(headingY, greaterThan(hostY), reason: '卡片区在 主机 下面');

    for (final item in currentChatFeatures) {
      final card = find.byKey(ValueKey('current-chat-${item.id}'));
      expect(card, findsOneWidget, reason: item.id);
      expect(
        find.descendant(of: card, matching: find.text(item.titleIn(_zh))),
        findsOneWidget,
        reason: item.id,
      );
      expect(
        find.descendant(of: card, matching: find.text(item.summary)),
        findsOneWidget,
        reason: item.id,
      );
      expect(tester.getTopLeft(card).dy, greaterThan(headingY), reason: item.id);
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

  testWidgets('引用文件和对话 卡片同样先收侧栏，留在对话页', (tester) async {
    var closed = 0;
    await _pumpOverview(tester, onClose: () => closed++);

    await tester.tap(find.byKey(const ValueKey('current-chat-reference')));
    await tester.pump(const Duration(milliseconds: 400));

    expect(closed, 1);
    expect(find.byType(ConversationOverview), findsOneWidget, reason: '没有打开别的页面，回到输入框所在的对话');
  });
}
