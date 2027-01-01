import 'package:dsh_app/diagnostics/perf_trace.dart';
import 'package:dsh_app/diagnostics/resource_probe.dart';
import 'package:dsh_app/diagnostics/diagnostics_ai.dart';
import 'package:dsh_app/diagnostics/diagnostics_bundle.dart';
import 'package:dsh_app/diagnostics/diagnostics_channel.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/compose_inbox.dart';
import 'package:dsh_app/state/home_tab_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/state/ui_mode_state.dart';
import 'package:dsh_app/ui/settings/diagnostics_page.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _frames(WidgetTester tester, [int frames = 12]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pumpDiagnostics(WidgetTester tester, {List<Override> overrides = const []}) async {
  tester.view.physicalSize = const Size(1080, 3900);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        operatingSystemProvider.overrideWithValue('android'),
        resourceProbeProvider.overrideWithValue(ResourceProbe(read: () async => null)),
        ...overrides,
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildLightTheme(),
        locale: AppLocale.zhCN,
        supportedLocales: AppLocale.supported,
        localizationsDelegates: appLocalizationsDelegates,
        home: const DiagnosticsPage(),
      ),
    ),
  );
  await _frames(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final zh = lookupL10n(AppLocale.zhCN);

  setUp(() {
    AppLocale.use(AppLocale.zhCN);
    SharedPreferences.setMockInitialValues({});
    PerfTrace.reset();
    PerfTrace.note('perf_sample', 123);
  });
  tearDown(PerfTrace.reset);

  testWidgets('the API Key row is gone from the diagnostics page', (tester) async {
    await _pumpDiagnostics(tester);

    expect(find.text(zh.pluginsClient), findsOneWidget);
    expect(find.text('API Key'), findsNothing);
  });

  testWidgets('performance data stays collapsed until its row is tapped', (tester) async {
    await _pumpDiagnostics(tester);

    expect(find.text(zh.perfData), findsOneWidget);
    expect(find.text(zh.perfCopy), findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);

    final toggle = find.byKey(const ValueKey('perf-data-toggle'));
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await _frames(tester);
    final data = tester.widget<SelectableText>(find.byType(SelectableText));
    expect(data.data, contains('perf_sample 123ms'));

    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await _frames(tester);
    expect(find.byType(SelectableText), findsNothing);
  });

  testWidgets('一键诊断把关键信息填进新对话输入框，不自动发送', (tester) async {
    await _pumpDiagnostics(
      tester,
      overrides: [
        diagnosticsAiSnapshotProvider.overrideWithValue(
          (now) async => DiagnosticsSnapshot(
            at: now,
            settings: const AppSettings(),
            native: const NativeDiagnostics(
              app: {'versionName': '2.0.5', 'versionCode': 99},
              device: {'manufacturer': 'Test', 'brand': 'Test', 'model': 'Phone', 'android': '15'},
            ),
            connection: const {'kind': 'web', 'state': 'connected'},
          ),
        ),
      ],
    );

    final row = find.byKey(const ValueKey('diagnostics-one-tap'));
    expect(row, findsOneWidget);
    expect(find.text(zh.diagnosticsOneTap), findsOneWidget);
    await tester.ensureVisible(row);
    await tester.tap(row);
    await _frames(tester);

    final container = ProviderScope.containerOf(tester.element(find.byType(DiagnosticsPage)));
    final request = container.read(composeInboxProvider).first;
    expect(request.text, contains(zh.diagnosticsOneTapPrompt));
    expect(request.text, contains('# DSH Pocket 诊断'));
    expect(request.text, contains('Test · Phone'));
    expect(request.text, contains('perf_sample 123ms'));
    expect(container.read(currentSessionProvider), isNull, reason: '只打开新对话并预填，不创建/发送会话');
    expect(container.read(homeTabProvider), HomeTab.chats);
  });

  testWidgets('网页模式下不显示一键诊断', (tester) async {
    await _pumpDiagnostics(tester, overrides: [uiModeProvider.overrideWith(_WebUiMode.new)]);
    expect(find.byKey(const ValueKey('diagnostics-one-tap')), findsNothing);
  });
}

class _WebUiMode extends UiModeController {
  @override
  UiModeState build() => const UiModeState(mode: UiMode.web, loaded: true);
}
