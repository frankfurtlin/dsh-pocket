import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/credential_recovery.dart';
import 'package:dsh_app/ui/settings/settings_screen.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _pumpSettings(WidgetTester tester, {bool credentialsUnreadable = false}) async {
  tester.view.physicalSize = const Size(1080, 3900);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        operatingSystemProvider.overrideWithValue('android'),
        credentialsUnreadableProvider.overrideWith((ref) async => credentialsUnreadable),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildLightTheme(),
        locale: AppLocale.zhCN,
        supportedLocales: AppLocale.supported,
        localizationsDelegates: appLocalizationsDelegates,
        home: const SettingsScreen(rootTab: true),
      ),
    ),
  );
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final zh = lookupL10n(AppLocale.zhCN);

  setUp(() {
    AppLocale.use(AppLocale.zhCN);
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('the privacy and sharing row is gone from settings', (tester) async {
    await _pumpSettings(tester);

    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.text(zh.hubGroupGeneral), findsOneWidget);
    expect(find.text('隐私与分享'), findsNothing);
    expect(find.text('隐私与分析'), findsNothing);
    expect(find.text(zh.harmonyCredentialsClear), findsNothing);
  });

  testWidgets('an unreadable vault has a clear entry at the top of settings', (tester) async {
    await _pumpSettings(tester, credentialsUnreadable: true);

    expect(find.text(zh.harmonyCredentialsSection), findsOneWidget);
    expect(find.text(zh.harmonyCredentialsClear), findsOneWidget);
    expect(find.text(zh.harmonyCredentialsUnreadable), findsOneWidget);

    await tester.tap(find.text(zh.harmonyCredentialsClear));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text(zh.harmonyCredentialsClearBody), findsOneWidget);

    await tester.tap(find.text(zh.commonCancel));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  });
}
