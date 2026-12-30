// 消息的分享按钮在打开后的阅读器顶栏：分享文案只取 AI 摘要第一段，换行接
// 原文链接；点击复制后走系统分享（share_plus / ACTION_SEND），QQ、微信等由系统列出。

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

  group('reader share button', () {
    testWidgets('sits left of the two existing reader actions, not on the message tile', (tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: ListView(
              children: [DigestTile(item: _item(aiSummary: _ai))],
            ),
          ),
        ),
      );

      // 列表行不再有分享入口。
      expect(find.byTooltip(zh.commonShare), findsNothing);

      await tester.tap(find.byType(DigestTile));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final share = find.byKey(const ValueKey('digest-reader-share'));
      final newChat = find.byKey(const ValueKey('digest-new-chat'));
      final browser = find.byTooltip(zh.webOpenInBrowser);
      expect(find.byType(DigestReaderPage), findsOneWidget);
      expect(share, findsOneWidget);
      expect(find.byTooltip(zh.commonShare), findsOneWidget);
      expect(newChat, findsOneWidget);
      expect(browser, findsOneWidget);
      expect(tester.getCenter(share).dx, lessThan(tester.getCenter(newChat).dx), reason: '分享在「用摘要开新对话」左边');
      expect(tester.getCenter(newChat).dx, lessThan(tester.getCenter(browser).dx), reason: '新对话在浏览器按钮左边');
    });

    testWidgets('copies the share text and opens the system share sheet from the reader', (tester) async {
      final copied = <String>[];
      final calls = <MethodCall>[];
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

      await tester.pumpWidget(_app(DigestReaderPage(item: _item(aiSummary: _ai))));
      await tester.pumpAndSettle();

      final share = find.byKey(const ValueKey('digest-reader-share'));
      expect(share, findsOneWidget);
      expect(find.byTooltip(zh.commonShare), findsOneWidget);

      await tester.tap(share);
      await tester.pumpAndSettle();

      const expected = '端侧推理已经能跑 7B，瓶颈从算力换成了内存带宽。\nhttps://example.com/pocket/a';
      expect(copied, [expected]);
      expect(calls, hasLength(1));
      expect(calls.single.method, 'share');
      final arguments = calls.single.arguments as Map<Object?, Object?>;
      expect(arguments['text'], expected);
      expect(arguments['subject'], '端侧推理的这一条');
      // 分享是阅读器里的动作，不离开这一页。
      expect(find.byType(DigestReaderPage), findsOneWidget);
    });

    testWidgets('a reader without an openable link still offers share', (tester) async {
      await tester.pumpWidget(_app(DigestReaderPage(item: _item(url: 'javascript:alert(1)'))));
      await tester.pumpAndSettle();
      expect(find.text(zh.webPageNotOpened), findsOneWidget);
      expect(find.byKey(const ValueKey('digest-reader-share')), findsOneWidget);
      expect(find.byTooltip(zh.commonShare), findsOneWidget);
    });
  });
}
