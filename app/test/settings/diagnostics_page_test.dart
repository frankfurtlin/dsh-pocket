import 'package:dsh_app/diagnostics/perf_trace.dart';
import 'package:dsh_app/diagnostics/resource_probe.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/ui/settings/diagnostics_page.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _frames(WidgetTester tester, [int frames = 12]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pumpDiagnostics(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1080, 3900);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        operatingSystemProvider.overrideWithValue('android'),
        resourceProbeProvider.overrideWithValue(ResourceProbe(read: () async => null)),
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
}
