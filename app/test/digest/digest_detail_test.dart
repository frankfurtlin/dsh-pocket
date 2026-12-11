// 「AI 全文提炼」与「延伸阅读」：解析容错、按顺序渲染、点击进内嵌页。
//
// 数据形状照线上那份真实产物：
//   "aiDetail": {"sections":[{"h":"背景","p":"…"}, …], "chars":853, "basis":"summary"}
//   "related":  [{"title":"…","url":"…","source":"…","publishedAt":"…","reason":"…"}]
// 两块都可能整体缺失；缺失时阅读器必须和加它们之前一样（摘要卡 → 阅读原文），
// 不留空白、不摆空壳。列表卡片（DigestTile）这一版没有改，所以这里也不动它。
//
// 测试宿主上没有 WebView 实现，这里给一套最小的假平台（和 digest_reader_test
// 同一套做法），并用 url_launcher 的通道记下「有没有把系统浏览器拉起来」：
// 延伸阅读和阅读原文走同一条内嵌页路径，谁都不许直接开浏览器。

import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/digest/digest_reader_page.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_app/ui/web/web_view_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

const _title = '端侧推理的这一条';
const _url = 'https://example.com/pocket/a';

/// url_launcher 的默认实现走这条通道（`MethodChannelUrlLauncher`）。
const _launchChannel = MethodChannel('plugins.flutter.io/url_launcher');

/// 一条像主机真会给的中文摘要。
const _ai = DigestAiSummary(
  tldr: '端侧推理已经能跑 7B，瓶颈从算力换成了内存带宽。',
  points: ['手机上跑 7B 已经可行', '量化是主要手段'],
  why: '决定了下一版 App 要不要把模型内置进来。',
);

/// 线上那份产物的三段：背景 / 核心结果 / 影响与限制。
const _sections = [
  DigestAiSection(h: '背景', p: 'Gemini 4 在 2026 年 11 月发布，先在欧洲上线。'),
  DigestAiSection(h: '核心结果', p: '在 MMLU 上提升 4 个百分点，长文仍然丢细节。'),
  DigestAiSection(h: '影响与限制', p: '中文长文仍会丢细节，引用要回原文。'),
];

const _detail = DigestAiDetail(sections: _sections, chars: 853, basis: 'fullText');

const _relatedTitle = 'Google 官方博客：Gemini 4';
const _relatedUrl = 'https://blog.google/gemini-4';

const _related = [
  DigestRelated(
    title: _relatedTitle,
    url: _relatedUrl,
    source: 'Google AI：官方博客',
    publishedAt: '2026-11-30T08:00:00Z',
    reason: '同为 Gemini 4 的报道',
  ),
  DigestRelated(
    title: 'The Verge：Gemini 4 上手',
    url: 'https://theverge.com/gemini-4',
    source: 'The Verge',
    publishedAt: '2026-11-29T08:00:00Z',
    reason: '同一天发布',
  ),
];

/// 「没有这个字段」和「字段是 null」是两回事，用这个哨兵分开测。
const _missing = Object();

Map<String, Object?> _json({Object? aiSummary = _missing, Object? aiDetail = _missing, Object? related = _missing}) => {
  'id': 'a',
  'title': _title,
  'summary': '原文摘要：手机上跑大模型这件事。',
  'source': 'arXiv',
  'url': _url,
  'publishedAt': '2026-11-29T08:00:00Z',
  'tags': ['AI'],
  if (!identical(aiSummary, _missing)) 'aiSummary': aiSummary,
  if (!identical(aiDetail, _missing)) 'aiDetail': aiDetail,
  if (!identical(related, _missing)) 'related': related,
};

/// 走真的那条路：JSON 字符串 → [DigestSnapshot.parse] → 一条内容。
DigestItem _parse({Object? aiSummary = _missing, Object? aiDetail = _missing, Object? related = _missing}) =>
    DigestSnapshot.parse(
      jsonEncode({
        'items': [_json(aiSummary: aiSummary, aiDetail: aiDetail, related: related)],
      }),
      enabled: true,
    ).items.single;

/// 主机的三段 + 字数；[basis] 决定卡头下那行说明。
Map<String, Object?> _detailJson({String basis = 'fullText', Object? chars = 853}) => {
  'sections': [
    for (final section in _sections) {'h': section.h, 'p': section.p},
  ],
  'chars': chars,
  'basis': basis,
};

DigestItem _item({DigestAiSummary? aiSummary, DigestAiDetail? aiDetail, List<DigestRelated> related = const []}) =>
    DigestItem(
      id: 'a',
      title: _title,
      summary: '原文摘要：手机上跑大模型这件事。',
      source: 'arXiv',
      url: _url,
      publishedAt: '2026-11-29T08:00:00Z',
      tags: const ['AI'],
      aiSummary: aiSummary,
      aiDetail: aiDetail,
      related: related,
    );

Widget _app(Widget home) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildLightTheme(),
  locale: AppLocale.zhCN,
  supportedLocales: AppLocale.supported,
  localizationsDelegates: appLocalizationsDelegates,
  home: home,
);

/// 最小的 WebView 平台：建控制器、记地址、把「加载完成」回给页面。
class _FakeWebViewPlatform extends WebViewPlatform {
  _FakeController? controller;

  @override
  PlatformWebViewController createPlatformWebViewController(PlatformWebViewControllerCreationParams params) =>
      controller = _FakeController(params);

  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(PlatformNavigationDelegateCreationParams params) =>
      _FakeNavigationDelegate(params);

  @override
  PlatformWebViewWidget createPlatformWebViewWidget(PlatformWebViewWidgetCreationParams params) =>
      _FakeWebViewWidget(params);
}

class _FakeController extends PlatformWebViewController {
  _FakeController(super.params) : super.implementation();

  /// 页面让这个 WebView 打开的地址（一页一条）。
  final loads = <Uri>[];

  _FakeNavigationDelegate? delegate;

  @override
  Future<void> setJavaScriptMode(JavaScriptMode javaScriptMode) async {}

  @override
  Future<void> setPlatformNavigationDelegate(PlatformNavigationDelegate delegate) async {
    this.delegate = delegate as _FakeNavigationDelegate;
  }

  @override
  Future<void> loadRequest(LoadRequestParams params) async {
    loads.add(params.uri);
    scheduleMicrotask(() {
      delegate?.started?.call(params.uri.toString());
      delegate?.finished?.call(params.uri.toString());
    });
  }

  @override
  Future<void> reload() async {}

  @override
  Future<void> runJavaScript(String javaScript) async {}

  @override
  Future<void> setBackgroundColor(Color color) async {}

  @override
  Future<bool> canGoBack() async => false;

  @override
  Future<void> goBack() async {}

  @override
  Future<String?> currentUrl() async => loads.isEmpty ? null : loads.last.toString();

  @override
  Future<void> addJavaScriptChannel(JavaScriptChannelParams javaScriptChannelParams) async {}
}

class _FakeNavigationDelegate extends PlatformNavigationDelegate {
  _FakeNavigationDelegate(super.params) : super.implementation();

  PageEventCallback? finished;
  PageEventCallback? started;

  @override
  Future<void> setOnNavigationRequest(NavigationRequestCallback onNavigationRequest) async {}

  @override
  Future<void> setOnPageStarted(PageEventCallback onPageStarted) async => started = onPageStarted;

  @override
  Future<void> setOnPageFinished(PageEventCallback onPageFinished) async => finished = onPageFinished;

  @override
  Future<void> setOnProgress(ProgressCallback onProgress) async {}

  @override
  Future<void> setOnWebResourceError(WebResourceErrorCallback onWebResourceError) async {}
}

class _FakeWebViewWidget extends PlatformWebViewWidget {
  _FakeWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final zh = lookupL10n(AppLocale.zhCN);
  final fake = _FakeWebViewPlatform();
  WebViewPlatform.instance = fake;

  /// 被交给系统浏览器的地址（任何一次 launchUrl 都算）。
  final launched = <Map<String, Object?>>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    launched.clear();
    fake.controller = null;
    messenger.setMockMethodCallHandler(_launchChannel, (call) async {
      if (call.method == 'launch') launched.add((call.arguments as Map).cast<String, Object?>());
      return true;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_launchChannel, null);
  });

  /// 一块够高的屏幕：三段提炼 + 两条延伸阅读 + 按钮要同时排在一屏里，位置
  /// 断言才拿得到（SliverList 不建屏幕外的孩子）。
  Future<void> pumpReader(WidgetTester tester, DigestItem item) async {
    tester.view.physicalSize = const Size(1080, 6000);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_app(DigestReaderPage(item: item)));
    await tester.pumpAndSettle();
  }

  /// 点一条延伸阅读，等转场走完（网页那一步不能 pumpAndSettle：加载动画不停）。
  Future<void> tapRelated(WidgetTester tester, String title) async {
    await tester.tap(find.text(title));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  group('解析 aiDetail', () {
    test('a full aiDetail is read section by section', () {
      final detail = _parse(aiDetail: _detailJson()).aiDetail!;

      expect(detail.sections.map((section) => section.h), ['背景', '核心结果', '影响与限制']);
      expect(detail.sections.first.p, _sections.first.p);
      expect(detail.chars, 853);
      expect(detail.basis, 'fullText');
      expect(detail.fromSummary, isFalse);
      expect(detail.isEmpty, isFalse);
    });

    test('basis: summary is remembered so the card can say the full text was missing', () {
      final detail = _parse(aiDetail: _detailJson(basis: 'summary')).aiDetail!;
      expect(detail.basis, 'summary');
      expect(detail.fromSummary, isTrue);
    });

    test('aiDetail: null, missing, not an object, or no usable section is no detail', () {
      for (final raw in <Object?>[
        null,
        _missing,
        'x',
        42,
        <Object?>[],
        {'sections': <Object?>[]},
        {'sections': 'x'},
        {
          'sections': [null, 7, 'x', <String, Object?>{}],
        },
        {
          'sections': [
            {'h': '只有标题'},
            {'p': '只有正文'},
          ],
        },
        {
          'sections': [
            {'h': '', 'p': '正文'},
            {'h': '标题', 'p': '   '},
          ],
        },
      ]) {
        final item = _parse(aiDetail: raw);
        expect(item.aiDetail, isNull, reason: 'aiDetail: $raw');
        expect(item.title, isNotEmpty, reason: '整条还在，只是没有提炼卡');
      }
    });

    test('a section with a non-string heading or body is dropped, the rest stay', () {
      final detail = _parse(
        aiDetail: {
          'sections': [
            {'h': 42, 'p': '正文'},
            {'h': '留下', 'p': '这一段的正文'},
            {
              'h': '标题',
              'p': <String, Object?>{'text': '不是字符串'},
            },
          ],
          'chars': 10,
          'basis': 'fullText',
        },
      ).aiDetail!;

      expect(detail.sections.length, 1);
      expect(detail.sections.single.h, '留下');
      expect(detail.sections.single.p, '这一段的正文');
    });

    test('chars takes a number or a numeric string, anything else is 0', () {
      int charsOf(Object? chars) => _parse(aiDetail: _detailJson(chars: chars)).aiDetail!.chars;

      expect(charsOf(853), 853);
      expect(charsOf(853.9), 853);
      expect(charsOf('853'), 853);
      expect(charsOf(null), 0);
      expect(charsOf('约 853 字'), 0);
      expect(charsOf(-2), 0);
      expect(charsOf(<String, Object?>{}), 0);
    });

    test('basis other than summary/fullText is empty and never claims to be a summary', () {
      for (final raw in <Object?>[null, 42, '', 'FULLTEXT', 'full_text']) {
        final detail = _parse(aiDetail: {..._detailJson(), 'basis': raw}).aiDetail!;
        expect(detail.basis, raw is String ? raw.trim() : '', reason: 'basis: $raw');
        expect(detail.fromSummary, isFalse, reason: 'basis: $raw');
      }
    });
  });

  group('解析 related', () {
    test('related keeps order, drops rows without a title or a url, and stops at three', () {
      final related = _parse(
        related: [
          {
            'title': '一',
            'url': 'https://example.com/1',
            'source': 'A',
            'publishedAt': '2026-11-30T00:00:00Z',
            'reason': 'r1',
          },
          {'title': '', 'url': 'https://example.com/drop'},
          {'title': '没有地址'},
          {'title': 42, 'url': 'https://example.com/5'},
          {'title': '二', 'url': 'https://example.com/2'},
          {'title': '三', 'url': 'https://example.com/3'},
          {'title': '四', 'url': 'https://example.com/4'},
          'junk',
          null,
        ],
      ).related;

      expect(related.map((entry) => entry.title), ['一', '二', '三'], reason: '坏条目丢掉，最多三条');
      expect(related.first.source, 'A');
      expect(related.first.reason, 'r1');
      expect(related.first.publishedAt, '2026-11-30T00:00:00Z');
      expect(related.last.source, isEmpty);
      expect(related.last.reason, isEmpty);
    });

    test('related: null, missing, not an array, or an empty array is no related', () {
      for (final raw in <Object?>[null, _missing, 'x', 42, <Object?>[], <String, Object?>{}]) {
        expect(_parse(related: raw).related, isEmpty, reason: 'related: $raw');
      }
    });

    test('a related url only has to be a string here; the reader decides what opens', () {
      final related = _parse(
        related: [
          {'title': '明文', 'url': 'http://example.com/x'},
          {'title': '脚本', 'url': 'javascript:alert(1)'},
        ],
      ).related;

      expect(related.length, 2, reason: '地址不合法是渲染层的事，解析层不替它删');
      expect(DigestReaderPage.openable(related).map((entry) => entry.title), ['明文']);
    });
  });

  group('渲染', () {
    testWidgets('summary → 全文提炼 → 延伸阅读 → 阅读原文, in that order and nothing fetched', (tester) async {
      await pumpReader(tester, _item(aiSummary: _ai, aiDetail: _detail, related: _related));

      final tldr = tester.getTopLeft(find.text(_ai.tldr)).dy;
      final detailHead = tester.getTopLeft(find.text(zh.digestAiDetail)).dy;
      final firstHead = tester.getTopLeft(find.text(_sections[0].h)).dy;
      final firstBody = tester.getTopLeft(find.text(_sections[0].p)).dy;
      final secondHead = tester.getTopLeft(find.text(_sections[1].h)).dy;
      final relatedHead = tester.getTopLeft(find.text(zh.digestRelated)).dy;
      final firstRow = tester.getTopLeft(find.text(_related[0].title)).dy;
      final button = tester.getTopLeft(find.text(zh.digestReadOriginal)).dy;

      expect(tldr, lessThan(detailHead), reason: '摘要在最上面');
      expect(detailHead, lessThan(firstHead), reason: '卡头在段落之上');
      expect(firstHead, lessThan(firstBody), reason: '小标题在段落之上');
      expect(firstBody, lessThan(secondHead), reason: '第二段在第一段之后');
      expect(secondHead, lessThan(relatedHead), reason: '延伸阅读在提炼卡之后');
      expect(relatedHead, lessThan(firstRow));
      expect(firstRow, lessThan(button), reason: '两块都在「阅读原文」之前');

      // 进页面不建 WebView、不发请求。
      expect(find.byType(WebViewPage), findsNothing);
      expect(fake.controller, isNull);
      expect(launched, isEmpty);
    });

    testWidgets('the 全文提炼 card is laid out like the summary card: padding 16, 16 between sections', (tester) async {
      await pumpReader(tester, _item(aiSummary: _ai, aiDetail: _detail));

      // 卡内边距 16 + 页面 gutter 16 = 32。
      expect(tester.getTopLeft(find.text(_sections[0].h)).dx, AppSpace.gutter + AppSpace.lg);
      expect(tester.getTopLeft(find.text(_sections[0].p)).dx, AppSpace.gutter + AppSpace.lg);

      // 段间 16：上一段最后一行的底到下一段小标题的顶。
      final gap = tester.getTopLeft(find.text(_sections[1].h)).dy - tester.getBottomLeft(find.text(_sections[0].p)).dy;
      expect(gap, closeTo(AppSpace.lg, 0.01));
      final gap2 = tester.getTopLeft(find.text(_sections[2].h)).dy - tester.getBottomLeft(find.text(_sections[1].p)).dy;
      expect(gap2, closeTo(AppSpace.lg, 0.01));

      // 卡头和摘要卡同一档：eyebrow（12/w600/三级色），右边「约 853 字」（11/三级色）。
      final context = tester.element(find.byType(DigestReaderPage));
      final colors = DshColors.of(context);
      final head = tester.widget<Text>(find.text(zh.digestAiDetail));
      expect(head.style?.fontSize, 12);
      expect(head.style?.fontWeight, FontWeight.w600);
      expect(head.style?.color, colors.textTertiary);

      final count = tester.widget<Text>(find.text(zh.digestAiDetailChars(853)));
      expect(count.style?.fontSize, 11);
      expect(count.style?.color, colors.textTertiary);

      // 小标题 13/w600 正文色；段落 14/1.6 次要色。
      final theme = Theme.of(context);
      final sectionHead = tester.widget<Text>(find.text(_sections[0].h));
      expect(sectionHead.style?.fontSize, 13);
      expect(sectionHead.style?.fontWeight, FontWeight.w600);
      expect(sectionHead.style?.color, theme.colorScheme.onSurface);

      final body = tester.widget<Text>(find.text(_sections[0].p));
      expect(body.style?.fontSize, 14);
      expect(body.style?.height, 1.6);
      expect(body.style?.color, theme.colorScheme.onSurfaceVariant);
    });

    testWidgets('basis: summary adds the "built from the summary" line right under the header', (tester) async {
      final summaryOnly = DigestAiDetail(sections: _sections, chars: 120, basis: 'summary');
      await pumpReader(tester, _item(aiSummary: _ai, aiDetail: summaryOnly));

      expect(find.text(zh.digestAiDetailFromSummary), findsOneWidget);
      final head = tester.getTopLeft(find.text(zh.digestAiDetail)).dy;
      final note = tester.getTopLeft(find.text(zh.digestAiDetailFromSummary)).dy;
      final firstHead = tester.getTopLeft(find.text(_sections[0].h)).dy;
      expect(head, lessThan(note));
      expect(note, lessThan(firstHead), reason: '说明在卡头下、段落上');

      final context = tester.element(find.byType(DigestReaderPage));
      final noteText = tester.widget<Text>(find.text(zh.digestAiDetailFromSummary));
      expect(noteText.style?.fontSize, 11);
      expect(noteText.style?.color, DshColors.of(context).textTertiary);
    });

    testWidgets('basis: fullText never shows that line', (tester) async {
      await pumpReader(tester, _item(aiSummary: _ai, aiDetail: _detail));
      expect(find.text(zh.digestAiDetailFromSummary), findsNothing);
    });

    testWidgets('a detail without chars draws no "约 N 字"', (tester) async {
      await pumpReader(
        tester,
        _item(
          aiSummary: _ai,
          aiDetail: const DigestAiDetail(sections: _sections, chars: 0, basis: 'fullText'),
        ),
      );
      expect(find.text(zh.digestAiDetailChars(0)), findsNothing);
      expect(find.textContaining('853'), findsNothing);
      expect(find.text(zh.digestAiDetail), findsOneWidget);
    });

    testWidgets('a related row shows source · date · reason, a thin arrow, and opens inside the app', (tester) async {
      await pumpReader(tester, _item(aiSummary: _ai, related: _related));

      expect(find.text(zh.digestRelated), findsOneWidget);
      expect(find.text('Google AI：官方博客 · 2026-11-30 · 同为 Gemini 4 的报道'), findsOneWidget);
      expect(find.text('The Verge · 2026-11-29 · 同一天发布'), findsOneWidget);
      expect(find.byIcon(AppIcons.disclosure), findsNWidgets(_related.length));

      // 标题最多两行，第二行是三级色小字。
      final titleText = tester.widget<Text>(find.text(_related[0].title));
      expect(titleText.maxLines, 2);
      expect(titleText.overflow, TextOverflow.ellipsis);
      expect(titleText.style?.fontSize, 13);
      expect(titleText.style?.fontWeight, FontWeight.w500);
      final context = tester.element(find.byType(DigestReaderPage));
      final metaText = tester.widget<Text>(find.text('Google AI：官方博客 · 2026-11-30 · 同为 Gemini 4 的报道'));
      expect(metaText.style?.fontSize, 11);
      expect(metaText.style?.color, DshColors.of(context).textTertiary);

      await tapRelated(tester, _related[0].title);

      final page = tester.widget<WebViewPage>(find.byType(WebViewPage));
      expect(page.url, Uri.parse(_relatedUrl), reason: '地址真的交给了内嵌页');
      expect(page.title, _relatedTitle);
      expect(page.subtitle, 'Google AI：官方博客 · 2026-11-30');
      expect(page.dshWeb, isFalse, reason: '别人的网页，不是 DSH Web');
      expect(page.allowOpenExternal, isTrue, reason: '保留「在浏览器打开」这个出口');
      expect(fake.controller?.loads, [Uri.parse(_relatedUrl)]);
      expect(launched, isEmpty, reason: '在 App 内打开，不是系统浏览器');
    });

    testWidgets('related rows are 12 apart, and each row keeps its own link', (tester) async {
      await pumpReader(tester, _item(aiSummary: _ai, related: _related));

      final gap =
          tester.getTopLeft(find.text(_related[1].title)).dy -
          tester.getBottomLeft(find.text(DigestReaderPage.metaOf(_related[0]))).dy;
      expect(gap, closeTo(AppSpace.md, 0.01), reason: '行间 12');

      await tapRelated(tester, _related[1].title);
      expect(tester.widget<WebViewPage>(find.byType(WebViewPage)).url, Uri.parse('https://theverge.com/gemini-4'));
      expect(fake.controller?.loads, [Uri.parse('https://theverge.com/gemini-4')]);
      expect(launched, isEmpty);
    });

    testWidgets('an http related link is upgraded to https, same as 阅读原文', (tester) async {
      const httpRelated = DigestRelated(
        title: '明文地址',
        url: 'http://arxiv.org/abs/2611.34813v1',
        source: 'arXiv',
        publishedAt: '2026-11-29T08:00:00Z',
        reason: '同一天',
      );
      await pumpReader(tester, _item(aiSummary: _ai, related: const [httpRelated]));
      await tapRelated(tester, httpRelated.title);

      expect(tester.widget<WebViewPage>(find.byType(WebViewPage)).url, Uri.parse('https://arxiv.org/abs/2611.34813v1'));
      expect(fake.controller?.loads, [Uri.parse('https://arxiv.org/abs/2611.34813v1')]);
    });

    testWidgets('a related row that cannot be opened is not rendered at all', (tester) async {
      const broken = DigestRelated(title: '脚本地址', url: 'javascript:alert(1)', source: 'X', publishedAt: '', reason: '');
      await pumpReader(tester, _item(aiSummary: _ai, related: const [broken]));

      expect(find.text(broken.title), findsNothing);
      expect(find.text(zh.digestRelated), findsNothing, reason: '一条都点不开，整个区块不摆');
      expect(fake.controller, isNull);
    });

    testWidgets('with only an aiSummary the reader is exactly what it was', (tester) async {
      await pumpReader(tester, _item(aiSummary: _ai));

      expect(find.text(zh.digestAiSummary), findsOneWidget);
      expect(find.text(_ai.tldr), findsOneWidget);
      expect(find.text(zh.digestAiDetail), findsNothing, reason: '没有 aiDetail 就没有这张卡');
      expect(find.text(zh.digestRelated), findsNothing, reason: '没有 related 就没有这个区块');
      expect(find.text(zh.digestReadOriginal), findsOneWidget);
      expect(find.byType(WebViewPage), findsNothing);
      expect(fake.controller, isNull);
      expect(launched, isEmpty);
    });

    testWidgets('with nothing at all the reader keeps its old empty state', (tester) async {
      await pumpReader(tester, _item());

      expect(find.text(zh.digestNoAiSummary), findsOneWidget);
      expect(find.text('原文摘要：手机上跑大模型这件事。'), findsOneWidget);
      expect(find.text(zh.digestAiDetail), findsNothing);
      expect(find.text(zh.digestRelated), findsNothing);
      expect(find.text(zh.digestReadOriginal), findsOneWidget);
      expect(find.byType(WebViewPage), findsNothing);
      expect(fake.controller, isNull);
    });

    testWidgets('a related entry with only a source still renders one meta line, not an empty one', (tester) async {
      const bare = DigestRelated(
        title: '只有来源',
        url: 'https://example.com/bare',
        source: 'The Verge',
        publishedAt: '',
        reason: '',
      );
      await pumpReader(tester, _item(related: const [bare]));

      expect(find.text(DigestReaderPage.metaOf(bare)), findsOneWidget);
      expect(find.text('The Verge'), findsOneWidget);
      expect(find.text('延伸阅读'), findsOneWidget);
      // 没有 aiSummary 时摘要卡还是老样子，两块各归各的。
      expect(find.text(zh.digestNoAiSummary), findsOneWidget);
    });
  });

  group('工具方法', () {
    test('subtitleOfRelated / metaOf skip whatever the host did not give', () {
      expect(
        DigestReaderPage.subtitleOfRelated(
          const DigestRelated(
            title: 't',
            url: 'https://example.com',
            source: 'arXiv',
            publishedAt: '2026-11-29T08:00:00Z',
            reason: '',
          ),
        ),
        'arXiv · 2026-11-29',
      );
      expect(
        DigestReaderPage.metaOf(
          const DigestRelated(title: 't', url: 'https://example.com', source: '', publishedAt: '', reason: '理由'),
        ),
        '理由',
      );
      expect(
        DigestReaderPage.metaOf(
          const DigestRelated(title: 't', url: 'https://example.com', source: '', publishedAt: '', reason: ''),
        ),
        isEmpty,
      );
      expect(
        DigestReaderPage.metaOf(
          const DigestRelated(
            title: 't',
            url: 'https://example.com',
            source: 'arXiv',
            publishedAt: '2026-11-29T08:00:00Z',
            reason: '同为 Gemini 4 的报道',
          ),
        ),
        'arXiv · 2026-11-29 · 同为 Gemini 4 的报道',
      );
    });

    test('openable keeps http(s) rows only', () {
      const rows = [
        DigestRelated(title: 'a', url: 'https://example.com/a', source: '', publishedAt: '', reason: ''),
        DigestRelated(title: 'b', url: 'javascript:alert(1)', source: '', publishedAt: '', reason: ''),
        DigestRelated(title: 'c', url: 'file:///etc/passwd', source: '', publishedAt: '', reason: ''),
        DigestRelated(title: 'd', url: '', source: '', publishedAt: '', reason: ''),
        DigestRelated(title: 'e', url: 'http://example.com/e', source: '', publishedAt: '', reason: ''),
      ];
      expect(DigestReaderPage.openable(rows).map((row) => row.title), ['a', 'e']);
    });
  });
}
