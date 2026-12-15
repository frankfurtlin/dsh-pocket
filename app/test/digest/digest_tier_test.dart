// 重要度徽章：P0/P1 才显示，P2/P3 不占位。

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/digest/digest_tile.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

DigestItem item(String tier) => DigestItem(
  id: 'i',
  title: '标题',
  summary: '摘要',
  source: '来源',
  url: 'https://example.com',
  publishedAt: '2026-12-15T08:00:00+08:00',
  tags: const [],
  tier: tier,
);

Widget app(DigestItem item) => MaterialApp(
  theme: buildLightTheme(),
  locale: AppLocale.zhCN,
  supportedLocales: AppLocale.supported,
  localizationsDelegates: appLocalizationsDelegates,
  home: Scaffold(body: DigestTile(item: item)),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final zh = lookupL10n(AppLocale.zhCN);

  testWidgets('P0 and P1 show a badge, P2 does not', (tester) async {
    await tester.pumpWidget(app(item('P0')));
    expect(find.text(zh.digestTierP0), findsOneWidget);
    await tester.pumpWidget(app(item('P1')));
    expect(find.text(zh.digestTierP1), findsOneWidget);
    await tester.pumpWidget(app(item('P2')));
    expect(find.text(zh.digestTierP0), findsNothing);
    expect(find.text(zh.digestTierP1), findsNothing);
  });
}
