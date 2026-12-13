// 使用帮助：整页都在 App 里，不跳 AI 问答；每次发版都要同步这页的文案。

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/settings/help_page.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final zh = lookupL10n(AppLocale.zhCN);

  Widget app() => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildLightTheme(),
    locale: AppLocale.zhCN,
    supportedLocales: AppLocale.supported,
    localizationsDelegates: appLocalizationsDelegates,
    home: const HelpPage(),
  );

  testWidgets('shows every capability section in the app itself', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text(zh.helpIntro), findsOneWidget);
    final scrollable = find.byType(Scrollable).first;
    for (final title in [
      zh.helpConnectTitle,
      zh.helpChatTitle,
      zh.helpTerminalTitle,
      zh.helpPhoneTitle,
      zh.helpDigestTitle,
      zh.helpPluginsTitle,
      zh.helpModelsTitle,
      zh.helpLookTitle,
      zh.helpSystemTitle,
    ]) {
      await tester.scrollUntilVisible(find.text(title), 320, scrollable: scrollable);
      expect(find.text(title), findsOneWidget, reason: title);
    }
    expect(find.textContaining(zh.askAiTooltip), findsNothing);
  });
}
