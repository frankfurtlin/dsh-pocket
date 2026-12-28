// 消息列表的分享按钮：分享文案只取 AI 摘要第一段，换行接原文链接；
// 点击复制后走系统分享（share_plus / ACTION_SEND），QQ、微信等由系统列出。

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/digest/digest_reader_page.dart';
import 'package:dsh_app/digest/digest_share.dart';
import 'package:dsh_app/digest/digest_tile.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _shareChannel = MethodChannel('dev.fluttercommunity.plus/share');

const _ai = DigestAiSummary(tldr: '端侧推理已经能跑 7B，瓶颈从算力换成了内存带宽。\n\n补充段落不应出现在分享文案里。', points: ['要点一', '要点二'], why: '为什么重要');

DigestItem _item({
  String id = 'a',
  DigestAiSummary? aiSummary,
  String summary = '原文摘要：手机上跑大模型这件事。',
  String url = 'https://example.com/pocket/a',
}) => DigestItem(
  id: id,
  title: '端侧推理的这一条',
  summary: summary,
  source: 'arXiv',
  url: url,
  publishedAt: '2026-11-29T08:00:00Z',
  tags: const ['AI'],
  aiSummary: aiSummary,
);

Widget _app(Widget home) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildLightTheme(),
  locale: AppLocale.zhCN,
  supportedLocales: AppLocale.supported,
  localizationsDelegates: appLocalizationsDelegates,
  home: home,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final zh = lookupL10n(AppLocale.zhCN);

  group('digestShareText', () {
    test('uses the first AI tldr paragraph, a newline, and the original link', () {
      expect(digestShareText(_item(aiSummary: _ai)), '端侧推理已经能跑 7B，瓶颈从算力换成了内存带宽。\nhttps://example.com/pocket/a');
    });

    test('falls back to the original summary when there is no AI summary', () {
      expect(digestShareText(_item()), '原文摘要：手机上跑大模型这件事。\nhttps://example.com/pocket/a');
    });

    test('falls back when the AI summary has no tldr', () {
      const pointsOnly = DigestAiSummary(tldr: '  ', points: ['只有要点'], why: '原因');
      expect(digestShareText(_item(aiSummary: pointsOnly)), startsWith('原文摘要：手机上跑大模型这件事。\n'));
    });

    test('omits an empty link and trims whitespace', () {
      expect(
        digestShareText(
          _item(
            aiSummary: const DigestAiSummary(tldr: '  第一段  \n\n第二段  ', points: [], why: ''),
            url: '   ',
          ),
        ),
        '第一段',
      );
    });

    test('uses only the original link when there is no summary at all', () {
      expect(digestShareText(_item(summary: '   ')), 'https://example.com/pocket/a');
    });

    test('returns empty when there is neither summary nor link', () {
      expect(digestShareText(_item(summary: '', url: '')), '');
    });
  });

  group('share button', () {
    testWidgets('copies the share text and opens the system share sheet without opening the item', (tester) async {
      final copied = <String>[];
      final calls = <MethodCall>[];
      final opened = <DigestItem>[];
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          final arguments = call.arguments as Map<Object?, Object?>;
          copied.add(arguments['text'] as String? ?? '');
        }
        return null;
      });
      messenger.setMockMethodCallHandler(_shareChannel, (call) async {
        calls.add(call);
        return 'success';
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        messenger.setMockMethodCallHandler(_shareChannel, null);
      });

      await tester.pumpWidget(
        _app(
          Scaffold(
            body: DigestTile(
              item: _item(aiSummary: _ai),
              onOpen: opened.add,
            ),
          ),
        ),
      );

      final share = find.byKey(const ValueKey('digest-share-a'));
      expect(share, findsOneWidget);
      expect(find.byTooltip(zh.commonShare), findsOneWidget);
      // 按钮靠右上角：在标题右侧，贴着条目的右边缘。
      expect(tester.getTopRight(share).dx, closeTo(tester.getTopRight(find.byType(DigestTile)).dx, 0.5));

      await tester.tap(share);
      await tester.pumpAndSettle();

      const expected = '端侧推理已经能跑 7B，瓶颈从算力换成了内存带宽。\nhttps://example.com/pocket/a';
      expect(copied, [expected]);
      expect(calls, hasLength(1));
      expect(calls.single.method, 'share');
      final arguments = calls.single.arguments as Map<Object?, Object?>;
      expect(arguments['text'], expected);
      expect(arguments['subject'], '端侧推理的这一条');
      // 点分享不应打开阅读器。
      expect(opened, isEmpty);
      expect(find.byType(DigestReaderPage), findsNothing);
    });

    testWidgets('the share button is present on every digest tile', (tester) async {
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: ListView(
              children: [
                DigestTile(item: _item(id: 'a')),
                DigestTile(item: _item(id: 'b')),
              ],
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('digest-share-a')), findsOneWidget);
      expect(find.byKey(const ValueKey('digest-share-b')), findsOneWidget);
    });
  });
}
