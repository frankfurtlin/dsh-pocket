// 兴趣推送的条目在 App 内打开：卡片不再跳系统浏览器，而是 push 阅读器；
// 推送历史用的是同一个卡片，所以同样进阅读器。
//
// 阅读器先给中文 AI 摘要，网页要点「阅读原文」才被推上来 —— 所以这一组测试
// 守两件事：进阅读器时一个 WebView 都没建（更没发请求），以及按了那个按钮之后
// 地址真的交给内嵌页。测试宿主上没有 WebView 实现（WebViewPlatform.instance
// 为空，建一个 WebViewController 就断言失败），这里给一套最小的假平台，把真的
// WebViewPage 挂起来，并记下页面要求打开的地址；url_launcher 的 method channel
// 也接管，用来证明「点卡片」不会把系统浏览器拉起来 —— 只有顶栏那个
// 「在浏览器打开」会。
//
// 翻译入口已经移除（摘要本身就是中文）：这一组里 `find.text('译')` 必须是 0。
//
// 推送历史的数据是 `history/index.json` + `history/<id>.json`，走 DigestApi 里的
// HttpClient；测试里用 HttpOverrides 喂这两份 JSON，不连真实网络。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/digest/digest_history_page.dart';
import 'package:dsh_app/digest/digest_reader_page.dart';
import 'package:dsh_app/digest/digest_tile.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_app/ui/web/web_view_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

const _title = '端侧推理的这一条';
const _url = 'https://example.com/pocket/a';

const _digestChannel = MethodChannel('top.frankfurtlin.dshfusion/digest');

/// url_launcher 的默认实现走这条通道（`MethodChannelUrlLauncher`）。
const _launchChannel = MethodChannel('plugins.flutter.io/url_launcher');

const _feedDirectory = 'https://feed.example/pocket/secret/';
const _feedUrl = '${_feedDirectory}digest.json';

/// 一条像主机真会给的中文摘要：一句话结论 + 三个要点 + 为什么重要。
const _ai = DigestAiSummary(
  tldr: '端侧推理已经能跑 7B，瓶颈从算力换成了内存带宽。',
  points: ['手机上跑 7B 已经可行', '量化是主要手段', '内存带宽仍是瓶颈'],
  why: '决定了下一版 App 要不要把模型内置进来。',
);

DigestItem _item({
  String url = _url,
  String source = 'arXiv',
  String publishedAt = '2026-11-29T08:00:00Z',
  DigestAiSummary? aiSummary,
}) => DigestItem(
  id: 'a',
  title: _title,
  summary: '摘要',
  source: source,
  url: url,
  publishedAt: publishedAt,
  tags: const ['AI'],
  aiSummary: aiSummary,
);

Widget _app(Widget home) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildLightTheme(),
  locale: AppLocale.zhCN,
  supportedLocales: AppLocale.supported,
  localizationsDelegates: L10n.localizationsDelegates,
  home: home,
);

/// 最小的 WebView 平台：建控制器、记地址、把「加载完成」回给页面。
class _FakeWebViewPlatform extends WebViewPlatform {
  _FakeController? controller;

  /// 新控制器要不要自己回「加载完成」。关掉它，页面就停在一屏空白 + 加载中
  /// 那一帧 —— 真机上网络卡住时的样子。
  bool autoFinish = true;

  @override
  PlatformWebViewController createPlatformWebViewController(PlatformWebViewControllerCreationParams params) =>
      controller = _FakeController(params)..autoFinish = autoFinish;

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

  /// 让假的平台自己把「加载完成」回给页面；关掉它就能停在「一直加载中」
  /// 那一帧（真机上网络卡住就是那样）。
  bool autoFinish = true;

  @override
  Future<void> loadRequest(LoadRequestParams params) async {
    loads.add(params.uri);
    // 真的 WebView 会先报 onPageStarted，再报加载完成：页面收起加载条、错误页
    // 让位，测试里的 pumpAndSettle 也停得下来。
    scheduleMicrotask(() {
      delegate?.started?.call(params.uri.toString());
      if (autoFinish) delegate?.finished?.call(params.uri.toString());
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
  WebResourceErrorCallback? failed;

  @override
  Future<void> setOnNavigationRequest(NavigationRequestCallback onNavigationRequest) async {}

  @override
  Future<void> setOnPageStarted(PageEventCallback onPageStarted) async => started = onPageStarted;

  @override
  Future<void> setOnPageFinished(PageEventCallback onPageFinished) async => finished = onPageFinished;

  @override
  Future<void> setOnProgress(ProgressCallback onProgress) async {}

  @override
  Future<void> setOnWebResourceError(WebResourceErrorCallback onWebResourceError) async => failed = onWebResourceError;
}

class _FakeWebViewWidget extends PlatformWebViewWidget {
  _FakeWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

/// 推送历史要的那两份 JSON，按路径给；不认识的路径当 404。
class _FakeHttpOverrides extends HttpOverrides {
  _FakeHttpOverrides(this.responses);

  final Map<String, String> responses;

  @override
  HttpClient createHttpClient(SecurityContext? context) => _FakeHttpClient(responses);
}

class _FakeHttpClient implements HttpClient {
  _FakeHttpClient(this.responses);

  final Map<String, String> responses;

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _FakeHttpRequest(url, responses[url.path]);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpRequest implements HttpClientRequest {
  _FakeHttpRequest(this.uri, this.body);

  final Uri uri;
  final String? body;

  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  @override
  Future<HttpClientResponse> close() async {
    final text = body;
    if (text == null) throw HttpException('HTTP 404', uri: uri);
    return _FakeHttpResponse(text);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpHeaders implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpResponse extends Stream<List<int>> implements HttpClientResponse {
  _FakeHttpResponse(this.body);

  final String body;

  @override
  int get statusCode => HttpStatus.ok;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(utf8.encode(body)).listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final zh = lookupL10n(AppLocale.zhCN);
  final fake = _FakeWebViewPlatform();
  WebViewPlatform.instance = fake;

  /// 被交给系统浏览器的地址（任何一次 launchUrl 都算）。
  final launched = <Map<String, Object?>>[];

  final wasNative = DigestApi.native;
  HttpOverrides? savedOverrides;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    launched.clear();
    fake.controller = null;
    fake.autoFinish = true;
    savedOverrides = HttpOverrides.current;
    messenger.setMockMethodCallHandler(_launchChannel, (call) async {
      if (call.method == 'launch') launched.add((call.arguments as Map).cast<String, Object?>());
      return true;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_launchChannel, null);
    messenger.setMockMethodCallHandler(_digestChannel, null);
    HttpOverrides.global = savedOverrides;
    DigestApi.native = wasNative;
  });

  /// 打开阅读器，按「阅读原文」，等转场走完。摘要页本身没有无限动画，所以
  /// 前一步可以 pumpAndSettle；网页那一步不行（加载中转圈不会停）。
  Future<void> openOriginal(WidgetTester tester) async {
    await tester.pumpAndSettle();
    await tester.tap(find.text(zh.digestReadOriginal));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  test('the reader only takes http(s) links, and titles itself with source · date', () {
    expect(DigestReaderPage.uriOf(_item()), Uri.parse(_url));
    expect(DigestReaderPage.uriOf(_item(url: '')), isNull);
    expect(DigestReaderPage.uriOf(_item(url: 'javascript:alert(1)')), isNull);
    expect(DigestReaderPage.uriOf(_item(url: 'file:///etc/passwd')), isNull);
    expect(DigestReaderPage.uriOf(_item(url: 'https://')), isNull);

    expect(DigestReaderPage.uriOf(_item(url: 'http://arxiv.org/abs/2611.34813v1')), Uri.parse('https://arxiv.org/abs/2611.34813v1'));
    // 显式 :80 丢掉（https 上的 80 是错的端口），别的端口照留。
    expect(DigestReaderPage.uriOf(_item(url: 'http://example.com:80/x')), Uri.parse('https://example.com/x'));
    expect(DigestReaderPage.uriOf(_item(url: 'http://example.com:8080/x')), Uri.parse('https://example.com:8080/x'));

    expect(DigestReaderPage.subtitleOf(_item()), 'arXiv · 2026-11-29');
    expect(DigestReaderPage.subtitleOf(_item(source: '')), '2026-11-29');
    expect(DigestReaderPage.subtitleOf(_item(source: '', publishedAt: '')), isEmpty);
  });

  testWidgets('the reader opens on the AI summary, and asks for no page until 阅读原文', (tester) async {
    await tester.pumpWidget(_app(DigestReaderPage(item: _item(aiSummary: _ai))));
    await tester.pumpAndSettle();

    // 默认给的就是摘要：标题在上面，摘要卡里有结论、全部要点和为什么重要。
    expect(find.text(_title), findsWidgets, reason: '原文标题还在，是「这是什么」的锚点');
    expect(find.text(zh.digestAiSummary), findsOneWidget);
    expect(find.text(_ai.tldr), findsOneWidget);
    expect(find.text(zh.digestAiSummaryPoints), findsOneWidget);
    for (final point in _ai.points) {
      expect(find.text(point), findsOneWidget, reason: '阅读器给全部要点，不截断');
    }
    expect(find.text(zh.digestAiSummaryWhy), findsOneWidget);
    expect(find.text(_ai.why), findsOneWidget);
    expect(find.text(zh.digestReadOriginal), findsOneWidget);

    // 关键：进阅读器一个 WebView 都没建，loadRequest 更没发过。
    expect(find.byType(WebViewPage), findsNothing);
    expect(fake.controller, isNull, reason: '网页要等用户点「阅读原文」');
    expect(launched, isEmpty);

    await tester.tap(find.text(zh.digestReadOriginal));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(fake.controller?.loads, [Uri.parse(_url)], reason: '点了才加载，且只加载一次');
    expect(find.byType(WebViewPage), findsOneWidget);
  });

  testWidgets('a reader without an AI summary says so and falls back to the original summary', (tester) async {
    await tester.pumpWidget(_app(DigestReaderPage(item: _item())));
    await tester.pumpAndSettle();

    expect(find.text(zh.digestNoAiSummary), findsOneWidget);
    expect(find.text('摘要'), findsOneWidget, reason: '没有 AI 摘要时摆原文摘要，不是一张空卡片');
    expect(find.text(zh.digestReadOriginal), findsOneWidget, reason: '「阅读原文」照样在');
    expect(find.byType(WebViewPage), findsNothing);
    expect(fake.controller, isNull);
  });

  testWidgets('the AI summary card folds away and back', (tester) async {
    await tester.pumpWidget(_app(DigestReaderPage(item: _item(aiSummary: _ai))));
    await tester.pumpAndSettle();
    expect(find.text(_ai.tldr), findsOneWidget);

    // 点卡片标题收起来：只剩「AI 摘要」这一行。
    await tester.tap(find.text(zh.digestAiSummary));
    await tester.pumpAndSettle();
    expect(find.text(_ai.tldr), findsNothing);
    expect(find.text(zh.digestAiSummary), findsOneWidget);

    await tester.tap(find.text(zh.digestAiSummary));
    await tester.pumpAndSettle();
    expect(find.text(_ai.tldr), findsOneWidget, reason: '展开后摘要还在');
  });

  testWidgets('no translate entry is left in the reader, before or after the page opens', (tester) async {
    await tester.pumpWidget(_app(DigestReaderPage(item: _item(aiSummary: _ai))));
    await tester.pumpAndSettle();
    expect(find.text('译'), findsNothing);
    expect(find.byIcon(AppIcons.translate), findsNothing);

    await openOriginal(tester);
    expect(find.byType(WebViewPage), findsOneWidget);
    // 摘要已经是中文，阅读器里不该再有「译 / 原文」。
    expect(find.text('译'), findsNothing);
    expect(find.byIcon(AppIcons.translate), findsNothing);
    expect(find.text('原文'), findsNothing);
  });

  testWidgets('阅读原文 opens the entry in the embedded page, never the system browser', (tester) async {
    await tester.pumpWidget(_app(DigestReaderPage(item: _item())));
    await openOriginal(tester);

    final page = tester.widget<WebViewPage>(find.byType(WebViewPage));
    expect(page.url, Uri.parse(_url));
    expect(page.title, _title);
    expect(page.subtitle, 'arXiv · 2026-11-29', reason: '来源 + 日期写在顶栏');
    expect(page.allowOpenExternal, isTrue, reason: '保留「在浏览器打开」这个出口');
    expect(page.dshWeb, isFalse, reason: '别人的网页，不是 DSH Web');
    expect(fake.controller?.loads, [Uri.parse(_url)], reason: '地址真的交给了内嵌页');
    expect(find.text('$_title · arXiv · 2026-11-29'), findsOneWidget);
    expect(launched, isEmpty, reason: '阅读原文不等于打开系统浏览器');
  });

  testWidgets('an http entry is opened over https in the reader', (tester) async {
    // 服务端抓来的链接有明文 http（arXiv 一直是 http://arxiv.org/abs/…），而
    // Android 的网络安全配置只给回环地址放行明文：直接塞给 WebView 只会得到
    // net::ERR_CLEARTEXT_NOT_PERMITTED（真机日志）。所以阅读器升到 https。
    const url = 'http://arxiv.org/abs/2611.34813v1';
    await tester.pumpWidget(_app(DigestReaderPage(item: _item(url: url))));
    await openOriginal(tester);

    expect(tester.widget<WebViewPage>(find.byType(WebViewPage)).url, Uri.parse('https://arxiv.org/abs/2611.34813v1'));
    expect(fake.controller?.loads, [Uri.parse('https://arxiv.org/abs/2611.34813v1')]);
  });

  testWidgets('a page that never arrives says so, and offers the browser', (tester) async {
    // 站点被墙 / 不让内嵌时，Chromium 自己的网络超时要一分多钟才报错；在那之前
    // 不能是一屏白。先转圈，过了 slowLoadAfter 换成能读的一句话和出口。
    fake.autoFinish = false;
    await tester.pumpWidget(_app(DigestReaderPage(item: _item())));
    await openOriginal(tester);

    expect(fake.controller?.loads, [Uri.parse(_url)], reason: '加载真的在跑，只是没有结果');
    expect(find.byType(CircularProgressIndicator), findsWidgets, reason: '头几秒是转圈，不是空白');
    expect(find.text(zh.webSiteSlow), findsNothing);

    await tester.pump(WebChromeMetrics.slowLoadAfter);
    await tester.pump();
    expect(find.text(zh.webSiteSlow), findsOneWidget);
    expect(find.text(zh.webSiteNotEmbeddable), findsOneWidget);

    await tester.tap(find.text(zh.webOpenInBrowser));
    await tester.pump();
    expect(launched.single['url'], _url, reason: '卡住时页面上的出口能直接把浏览器拉起来');
    expect(fake.controller?.loads, [Uri.parse(_url)], reason: '不会被「在浏览器打开」带着再加载一次');
  });

  testWidgets('a retry after a failure starts from the loading cover again', (tester) async {
    await tester.pumpWidget(_app(DigestReaderPage(item: _item())));
    await openOriginal(tester);

    // 第一次失败：错误页。「重试」再打一次，而这一次又迟迟没有结果 —— 不能
    // 从错误页直接跳回一屏白（错误页刚消失、新结果还没来那一段）。
    fake.controller!.autoFinish = false;
    fake.controller?.delegate?.failed?.call(
      const WebResourceError(errorCode: -2, description: 'net::ERR_CONNECTION_CLOSED', isForMainFrame: true),
    );
    await tester.pump();
    expect(find.text(zh.webPageNotOpened), findsOneWidget);

    await tester.tap(find.text(zh.commonRetry));
    await tester.pump();
    expect(fake.controller?.loads, [Uri.parse(_url), Uri.parse(_url)], reason: '重试是再发一次同样的地址');
    expect(find.text(zh.webPageNotOpened), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsWidgets, reason: '重试后先回到转圈，不是白屏');

    await tester.pump(WebChromeMetrics.slowLoadAfter);
    await tester.pump();
    expect(find.text(zh.webSiteSlow), findsOneWidget);
  });

  testWidgets('a card opens the reader in the app, never the system browser', (tester) async {
    await tester.pumpWidget(_app(Scaffold(body: ListView(children: [DigestTile(item: _item())]))));

    await tester.tap(find.byType(DigestTile));
    await tester.pump(); // 转场开始
    await tester.pump(const Duration(milliseconds: 400)); // 转场结束，阅读器首帧

    expect(find.byType(DigestReaderPage), findsOneWidget);
    expect(find.byType(WebViewPage), findsNothing, reason: '先给摘要，网页等用户点开');
    expect(fake.controller, isNull);
    // 「在浏览器打开」还在顶栏上：这是保留的那个出口。
    expect(find.byTooltip(zh.webOpenInBrowser), findsOneWidget);
    // 点卡片不等于打开浏览器。
    expect(launched, isEmpty);
  });

  testWidgets('the reader backs out to the list', (tester) async {
    await tester.pumpWidget(_app(Scaffold(body: ListView(children: [DigestTile(item: _item())]))));
    await tester.tap(find.byType(DigestTile));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(DigestReaderPage), findsOneWidget);

    // 顶栏的返回键（没有可回退的网页历史）回到列表，而不是退出 App。
    await tester.tap(find.byTooltip(zh.commonBack));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(DigestReaderPage), findsNothing);
    expect(find.byType(DigestTile), findsOneWidget);
  });

  testWidgets('a card without a url is not tappable', (tester) async {
    await tester.pumpWidget(_app(Scaffold(body: ListView(children: [DigestTile(item: _item(url: ''))]))));

    final ink = tester.widget<InkWell>(find.descendant(of: find.byType(DigestTile), matching: find.byType(InkWell)));
    expect(ink.onTap, isNull);

    await tester.tap(find.byType(DigestTile));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(DigestReaderPage), findsNothing);
    expect(launched, isEmpty);
  });

  testWidgets('the card takes an injected destination', (tester) async {
    final opened = <DigestItem>[];
    await tester.pumpWidget(_app(Scaffold(body: ListView(children: [DigestTile(item: _item(), onOpen: opened.add)]))));

    await tester.tap(find.byType(DigestTile));
    await tester.pump();

    expect(opened.single.url, _url);
    expect(find.byType(DigestReaderPage), findsNothing);
    expect(launched, isEmpty);
  });

  testWidgets('a non-http url never reaches the web view', (tester) async {
    await tester.pumpWidget(_app(DigestReaderPage(item: _item(url: 'javascript:alert(1)'))));
    await tester.pumpAndSettle();

    expect(find.byType(WebViewPage), findsNothing);
    expect(find.text(zh.webPageNotOpened), findsOneWidget);
    expect(fake.controller, isNull);
    expect(find.text(_title), findsWidgets, reason: '页面上仍然写着是这一条');
  });

  testWidgets('when the page fails, the top bar still opens it in the browser', (tester) async {
    await tester.pumpWidget(_app(DigestReaderPage(item: _item())));
    await openOriginal(tester);

    // 主框架加载失败：WebViewPage 自己那张错误页（「页面没有打开」+ 重试）。
    fake.controller?.delegate?.failed?.call(
      const WebResourceError(errorCode: -2, description: 'net::ERR_NAME_NOT_RESOLVED', isForMainFrame: true),
    );
    await tester.pump();
    expect(find.text(zh.webPageNotOpened), findsOneWidget);
    // 别人的网页：「检查网络或引擎状态」这种话没用，要说清可能是站点不让内嵌 /
    // 这个网络到不了，并且把出口摆在页面上。
    expect(find.text(zh.webSiteNotEmbeddable), findsOneWidget);
    expect(find.text(zh.webCheckConnection), findsNothing);
    // 顶栏那个出口还在。
    expect(find.byTooltip(zh.webOpenInBrowser), findsOneWidget);

    // 错误页自己的「在浏览器打开」也真的把系统浏览器拉起来。
    await tester.tap(find.text(zh.webOpenInBrowser));
    await tester.pump();
    expect(launched.single['url'], _url);
    expect(launched.single['useWebView'], isFalse, reason: '走的是系统浏览器，不是内嵌页');
  });

  testWidgets('a history card opens the reader too', (tester) async {
    // 有 Kotlin 侧时，推送历史用通道给的摘要地址推目录。
    DigestApi.native = true;
    messenger.setMockMethodCallHandler(_digestChannel, (call) async {
      if (call.method == 'load') return {'enabled': true, 'url': _feedUrl};
      return null;
    });
    HttpOverrides.global = _FakeHttpOverrides({
      '${Uri.parse(_feedDirectory).path}history/index.json': jsonEncode({
        'batches': [
          {'id': '20261129-0900', 'at': '2026-11-29T09:00:00+08:00', 'count': 1, 'titles': [_title]},
        ],
      }),
      '${Uri.parse(_feedDirectory).path}history/20261129-0900.json': jsonEncode({
        'items': [
          {
            'id': 'a',
            'title': _title,
            'summary': '摘要',
            'source': 'arXiv',
            'url': _url,
            'publishedAt': '2026-11-29T08:00:00Z',
            'tags': ['AI'],
          },
        ],
      }),
    });

    await tester.pumpWidget(_app(const DigestHistoryPage()));
    await tester.pumpAndSettle();
    expect(find.byType(ExpansionTile), findsOneWidget);

    await tester.tap(find.byType(ExpansionTile));
    await tester.pumpAndSettle();
    expect(find.byType(DigestTile), findsOneWidget);

    await tester.tap(find.byType(DigestTile));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(DigestReaderPage), findsOneWidget);
    expect(find.byType(WebViewPage), findsNothing, reason: '历史里的条目也是先给摘要');
    await openOriginal(tester);
    expect(tester.widget<WebViewPage>(find.byType(WebViewPage)).url, Uri.parse(_url));
    expect(launched, isEmpty);
  });
}
