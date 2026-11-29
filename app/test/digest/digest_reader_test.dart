// 兴趣推送的条目在 App 内打开：卡片不再跳系统浏览器，而是 push 阅读器
// （WebViewPage 包一层）；推送历史用的是同一个卡片，所以同样进阅读器。
//
// 测试宿主上没有 WebView 实现（WebViewPlatform.instance 为空，建一个
// WebViewController 就断言失败），这里给一套最小的假平台，把真的 WebViewPage
// 挂起来，并记下页面要求打开的地址；url_launcher 的 method channel 也接管，
// 用来证明「点卡片」不会把系统浏览器拉起来 —— 只有顶栏那个「在浏览器打开」会。
//
// 推送历史的数据是 `history/index.json` + `history/<id>.json`，走 DigestApi 里的
// HttpClient；测试里用 HttpOverrides 喂这两份 JSON，不连真实网络。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/digest/digest_blocks.dart';
import 'package:dsh_app/digest/digest_history_page.dart';
import 'package:dsh_app/digest/digest_reader_page.dart';
import 'package:dsh_app/digest/digest_tile.dart';
import 'package:dsh_app/digest/digest_translation_view.dart';
import 'package:dsh_app/digest/pocket_translate_api.dart';
import 'package:dsh_app/l10n/l10n.dart';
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

DigestItem _item({String url = _url, String source = 'arXiv', String publishedAt = '2026-11-29T08:00:00Z'}) => DigestItem(
  id: 'a',
  title: _title,
  summary: '摘要',
  source: source,
  url: url,
  publishedAt: publishedAt,
  tags: const ['AI'],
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

  /// 网页正文：阅读器点「译」时会读 `document.body.innerText`。
  String jsResult = '';

  /// 页面问过 WebView 的每一段脚本。
  final scripts = <String>[];

  @override
  Future<Object> runJavaScriptReturningResult(String javaScript) async {
    scripts.add(javaScript);
    return jsResult;
  }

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

/// 假的主机翻译后端：记下要翻的原文，按「译：」造译文；可以卡住（看进度）、
/// 指定某几段失败、或者整个不可用。
class _FakeTranslateApi implements PocketTranslateApi {
  _FakeTranslateApi({
    this.available = true,
    this.bad = const {},
    this.failEverything = false,
    this.gate,
  });

  final bool available;

  /// 这些原文会被「主机拒绝」，落在 failed 里并保留原文。
  final Set<String> bad;

  bool failEverything;

  /// 卡住主机：测试在这段时间里检查进度。
  final Completer<void>? gate;

  final calls = <List<String>>[];
  final targets = <String>[];

  @override
  Future<PocketTranslateLimits> limits() async => PocketTranslateLimits(available: available);

  @override
  Future<PocketTranslateResult> translate(
    List<String> texts, {
    required String targetLanguage,
    void Function(int done, int total)? onProgress,
    PocketTranslatePartial? onPartial,
  }) async {
    calls.add(List.of(texts));
    targets.add(targetLanguage);
    onProgress?.call(0, texts.length);
    if (gate case final gate?) await gate.future;
    final failed = <int>{};
    final out = <String>[];
    for (var index = 0; index < texts.length; index++) {
      if (failEverything || bad.contains(texts[index])) {
        failed.add(index);
        out.add(texts[index]);
      } else {
        out.add('译：${texts[index]}');
      }
    }
    onProgress?.call(texts.length - failed.length, texts.length);
    return PocketTranslateResult(
      texts: out,
      failed: failed,
      failure: failed.isEmpty ? null : PocketTranslateFailure.rejected,
    );
  }
}

/// 假主机那一头的线上调用：记下每一批发出去的原文，并把第一批之后的批次卡住
/// ——真机上第二批要跑很久，而第一批的结果应该先上屏。
class FakeTranslateWire {
  final batches = <List<String>>[];

  /// 设了它就卡在这一批上（第一批永远照常回来，进度才能像真机那样走到中途）。
  Completer<void>? hold;

  Completer<void>? gateOf(int batch) => batch <= 1 ? null : hold;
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

  testWidgets('the reader really asks the web view for its url, once', (tester) async {
    await tester.pumpWidget(_app(DigestReaderPage(item: _item())));
    await tester.pumpAndSettle();

    // 这条守的是阅读器的骨头：WebViewPage 挂了三个可选钩子（顶栏动作、译文层、
    // controller 回调），钩子在不在这条路上都得把地址真的交给 WebView。
    expect(fake.controller?.loads, [Uri.parse(_url)], reason: '进阅读器后 loadRequest 必须发出，且只有一条');
    expect(fake.controller?.loads.single.toString(), _url);
  });

  testWidgets('an http entry is opened over https in the reader', (tester) async {
    // 服务端抓来的链接有明文 http（arXiv 一直是 http://arxiv.org/abs/…），而
    // Android 的网络安全配置只给回环地址放行明文：直接塞给 WebView 只会得到
    // net::ERR_CLEARTEXT_NOT_PERMITTED（真机日志）。所以阅读器升到 https。
    const url = 'http://arxiv.org/abs/2611.34813v1';
    await tester.pumpWidget(_app(DigestReaderPage(item: _item(url: url))));
    await tester.pumpAndSettle();

    expect(tester.widget<WebViewPage>(find.byType(WebViewPage)).url, Uri.parse('https://arxiv.org/abs/2611.34813v1'));
    expect(fake.controller?.loads, [Uri.parse('https://arxiv.org/abs/2611.34813v1')]);
  });

  testWidgets('a page that never arrives says so, and offers the browser', (tester) async {
    // 站点被墙 / 不让内嵌时，Chromium 自己的网络超时要一分多钟才报错；在那之前
    // 不能是一屏白。先转圈，过了 slowLoadAfter 换成能读的一句话和出口。
    fake.autoFinish = false;
    await tester.pumpWidget(_app(DigestReaderPage(item: _item())));
    await tester.pump();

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
    await tester.pumpAndSettle();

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
    final page = tester.widget<WebViewPage>(find.byType(WebViewPage));
    expect(page.url, Uri.parse(_url));
    expect(page.title, _title);
    expect(page.subtitle, 'arXiv · 2026-11-29', reason: '来源 + 日期写在顶栏');
    expect(page.allowOpenExternal, isTrue, reason: '保留「在浏览器打开」这个出口');
    expect(page.dshWeb, isFalse, reason: '别人的网页，不是 DSH Web');

    // 地址真的交给了内嵌页，而不是空转。
    expect(fake.controller?.loads, [Uri.parse(_url)]);
    // 条目信息在页面顶部（玻璃顶栏：标题 · 来源 · 日期）。
    expect(find.text('$_title · arXiv · 2026-11-29'), findsOneWidget);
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
    await tester.pumpWidget(_app(Scaffold(body: ListView(children: [DigestTile(item: _item())]))));
    await tester.tap(find.byType(DigestTile));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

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
    expect(tester.widget<WebViewPage>(find.byType(WebViewPage)).url, Uri.parse(_url));
    expect(launched, isEmpty);
  });

  group('翻译', () {
    /// 译文层里的某个控件（顶栏上也有同名标签，别抓错）。
    Finder inView(Finder finder) =>
        find.descendant(of: find.byType(DigestTranslationView), matching: finder);

    testWidgets('译 asks once, shows the progress, then the paragraphs', (tester) async {
      final gate = Completer<void>();
      final api = _FakeTranslateApi(gate: gate);
      await tester.pumpWidget(
        _app(
          DigestReaderPage(
            item: _item(),
            translateApi: api,
            bodyTextProvider: () async => '第一段\n\n第二段',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(fake.controller, isNotNull, reason: '真的 WebViewPage 挂起来了');

      // 顶上那个按钮一按下去就转圈（翻译要跑一会儿），转圈不停，pumpAndSettle
      // 会一直等，所以这里按帧推。
      await tester.tap(find.text(zh.digestTranslate));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(zh.digestTranslateNotice), findsOneWidget, reason: '第一次译之前说清正文会发到主机');
      await tester.tap(find.text(zh.digestTranslateNoticeOk));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // 主机还在翻：已经能看见译文层和「已译 0/2 段」。
      expect(find.byType(DigestTranslationView), findsOneWidget);
      expect(inView(find.text(zh.digestTranslateProgress(0, 2))), findsOneWidget);

      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('译：第一段'), findsOneWidget);
      expect(find.text('译：第二段'), findsOneWidget);
      expect(
        inView(find.text(zh.digestTranslateProgress(2, 2))),
        findsNothing,
        reason: '翻完了就不必一直占着进度那一行',
      );

      // 一次批量请求，目标语言是 App 当前语言。
      expect(api.calls, [
        ['第一段', '第二段'],
      ]);
      expect(api.targets.single, 'zh');

      // 那句话只出现一次，已经记住了。
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(DigestReaderPage.noticeKey), isTrue);
    });

    /// 真机那条路的假主机：切段 / 分批都走真的 [HostPocketTranslateApi]，只把
    /// 那两次线上调用换掉。
    ///
    /// claude.com 那篇文章 60 段，一批上限 32 段：第一批回来时进度就到 32/60，
    /// 第二批还在主机上。这里把上限压到 2 段，形状一样。
    HostPocketTranslateApi twoPerBatch(FakeTranslateWire wire) {
      Future<Object?> call(String endpoint, Map<String, Object?> args, [Duration? timeout]) async {
        if (endpoint == 'pocketTranslate/limits') {
          return <String, Object?>{
            'available': true,
            'maxTexts': 2,
            'maxTotalChars': 40000,
            'maxTextChars': 4000,
          };
        }
        final texts = (args['texts'] as List).cast<String>();
        wire.batches.add(texts);
        await wire.gateOf(wire.batches.length)?.future;
        return [for (final text in texts) '译：$text'];
      }

      return HostPocketTranslateApi(call);
    }

    testWidgets('paragraphs the host has already sent are on screen while the rest is still translating', (
      tester,
    ) async {
      // 真机上卡在这一帧：进度走到 32/60（第一批回来了），正文区一个字都没有，
      // 因为阅读器只认「整篇翻完」那一个结果。这里断言已经回来的两段能读到。
      SharedPreferences.setMockInitialValues({DigestReaderPage.noticeKey: true});
      final wire = FakeTranslateWire()..hold = Completer<void>();
      await tester.pumpWidget(
        _app(
          DigestReaderPage(
            item: _item(),
            translateApi: twoPerBatch(wire),
            bodyTextProvider: () async => '第一段\n\n第二段\n\n第三段',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text(zh.digestTranslate));
      for (var frame = 0; frame < 8; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      // 第一批（两段）已经回到手机上：这两段必须已经能读到，进度说 2/3。
      expect(inView(find.text(zh.digestTranslateProgress(2, 3))), findsOneWidget);
      expect(find.textContaining('译：第一段'), findsOneWidget);
      expect(find.textContaining('译：第二段'), findsOneWidget);
      expect(find.textContaining('译：第三段'), findsNothing, reason: '第三段还在路上，不能先拿原文冒充译文');
      // 不是「有字但布局成 0 高」：那和空白是同一个画面。
      final first = tester.getRect(find.textContaining('译：第一段'));
      expect(first.width, greaterThan(0));
      expect(first.height, greaterThan(0));

      wire.hold!.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('译：第三段'), findsOneWidget);
      expect(
        inView(find.text(zh.digestTranslateProgress(3, 3))),
        findsNothing,
        reason: '翻完了就不必一直占着进度那一行',
      );
    });

    testWidgets('switching to 原文 and back mid-run still shows the translated paragraphs', (tester) async {
      // 翻译还在跑时回网页看一眼再切回来：译文层是重新建的一层，不能只有第一次
      // 进入时有字。
      SharedPreferences.setMockInitialValues({DigestReaderPage.noticeKey: true});
      final wire = FakeTranslateWire()..hold = Completer<void>();
      final api = twoPerBatch(wire);
      await tester.pumpWidget(
        _app(
          DigestReaderPage(
            item: _item(),
            translateApi: api,
            bodyTextProvider: () async => '第一段\n\n第二段\n\n第三段',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text(zh.digestTranslate));
      // 翻译跑着的时候顶栏的转圈一直在排帧，pumpAndSettle 会把假时钟推到通话
      // 超时，只能按帧推。
      for (var frame = 0; frame < 8; frame++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.textContaining('译：第一段'), findsOneWidget);

      await tester.tap(inView(find.text(zh.digestTranslateOriginal)));
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.byType(DigestTranslationView), findsNothing);

      await tester.tap(find.text(zh.digestTranslate));
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.byType(DigestTranslationView), findsOneWidget);
      expect(find.textContaining('译：第一段'), findsOneWidget);
      expect(find.textContaining('译：第二段'), findsOneWidget, reason: '切回来是重新建的一层，也要有字');
      expect(wire.batches, hasLength(2), reason: '切回原文不该把翻译再发一遍');

      wire.hold!.complete();
      for (var frame = 0; frame < 8; frame++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.textContaining('译：第三段'), findsOneWidget);
    });

    testWidgets('the first tap runs the block-extraction script in the page itself', (tester) async {
      SharedPreferences.setMockInitialValues({DigestReaderPage.noticeKey: true});
      final api = _FakeTranslateApi();
      await tester.pumpWidget(_app(DigestReaderPage(item: _item(), translateApi: api)));
      await tester.pumpAndSettle();
      fake.controller!.jsResult = jsonEncode([
        {'kind': 'h2', 'level': 2, 'text': '标题'},
        {'kind': 'p', 'text': '正文一'},
      ]);

      await tester.tap(find.text(zh.digestTranslate));
      await tester.pumpAndSettle();

      // 注入的是按块抽取的那段脚本，不是一坨 innerText。
      expect(fake.controller!.scripts, contains(digestBlocksScript));
      // 抽取脚本自己有 innerText 兜底，但「整页只读 innerText」那条路不该再跑了。
      expect(fake.controller!.scripts.where((script) => script == 'document.body.innerText'), isEmpty,
          reason: '纯文本那条路已经换掉了');
      expect(find.text('译：正文一'), findsOneWidget);
      expect(find.text('译：标题'), findsOneWidget);
      expect(find.text(zh.digestTranslateNotice), findsNothing, reason: '提示看过就不再问');
    });

    testWidgets('the fixed 原文 / 译文 switch goes back to the page and returns without a request', (tester) async {
      SharedPreferences.setMockInitialValues({DigestReaderPage.noticeKey: true});
      final api = _FakeTranslateApi();
      await tester.pumpWidget(
        _app(
          DigestReaderPage(item: _item(), translateApi: api, bodyTextProvider: () async => '段落一'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text(zh.digestTranslate));
      await tester.pumpAndSettle();
      expect(find.byType(DigestTranslationView), findsOneWidget);
      expect(api.calls, hasLength(1));

      // 顶部固定的「原文」：回到网页。
      await tester.tap(inView(find.text(zh.digestTranslateOriginal)));
      await tester.pumpAndSettle();
      expect(find.byType(DigestTranslationView), findsNothing);
      expect(find.text('译：段落一'), findsNothing);

      // 顶栏再点「译」：译文已经在手里，不重新请求主机。
      await tester.tap(find.text(zh.digestTranslate));
      await tester.pumpAndSettle();
      expect(find.text('译：段落一'), findsOneWidget);
      expect(api.calls, hasLength(1), reason: '译过一次就不再发请求');
    });

    testWidgets('a paragraph that fails keeps its source and is marked 未译', (tester) async {
      SharedPreferences.setMockInitialValues({DigestReaderPage.noticeKey: true});
      final api = _FakeTranslateApi(bad: {'第二段'});
      await tester.pumpWidget(
        _app(
          DigestReaderPage(
            item: _item(),
            translateApi: api,
            bodyTextProvider: () async => '第一段\n第二段',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text(zh.digestTranslate));
      await tester.pumpAndSettle();

      expect(find.text('译：第一段'), findsOneWidget);
      expect(find.text('第二段'), findsOneWidget, reason: '失败那段保留原文');
      expect(find.text(zh.digestTranslateUntranslated), findsOneWidget);
      expect(find.text(zh.digestTranslatePartial(1)), findsWidgets);
      expect(find.text(zh.digestTranslateRetry), findsWidgets);
    });

    testWidgets('a whole-page failure offers a retry that then works', (tester) async {
      SharedPreferences.setMockInitialValues({DigestReaderPage.noticeKey: true});
      final api = _FakeTranslateApi(failEverything: true);
      await tester.pumpWidget(
        _app(
          DigestReaderPage(item: _item(), translateApi: api, bodyTextProvider: () async => '段落一'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text(zh.digestTranslate));
      await tester.pumpAndSettle();
      expect(find.text(zh.digestTranslateRejected), findsWidgets, reason: '整页失败给一句能读的原因');
      expect(find.text(zh.digestTranslateRetry), findsWidgets);

      api.failEverything = false;
      await tester.tap(find.text(zh.digestTranslateRetry).last);
      await tester.pumpAndSettle();
      expect(find.text('译：段落一'), findsOneWidget);
      expect(find.text(zh.digestTranslateRejected), findsNothing);
    });

    testWidgets('an unavailable plugin greys the action and sends nothing', (tester) async {
      final api = _FakeTranslateApi(available: false);
      await tester.pumpWidget(
        _app(
          DigestReaderPage(item: _item(), translateApi: api, bodyTextProvider: () async => '段落一'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip(zh.digestTranslateUnavailable), findsOneWidget, reason: '按钮置灰并说清原因');
      await tester.tap(find.byTooltip(zh.digestTranslateUnavailable));
      await tester.pumpAndSettle();

      expect(find.text(zh.digestTranslateNotice), findsNothing);
      expect(find.byType(DigestTranslationView), findsNothing);
      expect(api.calls, isEmpty);
    });

    testWidgets('the same article opened again is translated from the cache, not the host', (tester) async {
      SharedPreferences.setMockInitialValues({DigestReaderPage.noticeKey: true});
      final first = _FakeTranslateApi();
      await tester.pumpWidget(
        _app(
          DigestReaderPage(item: _item(), translateApi: first, bodyTextProvider: () async => '段落一'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(zh.digestTranslate));
      await tester.pumpAndSettle();
      expect(first.calls, hasLength(1));

      // 关掉再开：新的阅读器、新的假主机，只有 SharedPreferences 里的缓存还在。
      await tester.pumpWidget(_app(const SizedBox()));
      await tester.pumpAndSettle();
      final second = _FakeTranslateApi();
      await tester.pumpWidget(
        _app(
          DigestReaderPage(item: _item(), translateApi: second, bodyTextProvider: () async => '段落一'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(zh.digestTranslate));
      await tester.pumpAndSettle();

      expect(second.calls, isEmpty, reason: '命中缓存，一段都没发出去');
      expect(find.text('译：段落一'), findsOneWidget);
    });

    group('结构化译文', () {
      /// 真机上的正文形状：一个 h2、一段正文、两个列表项、一个代码块。
      final body = <Map<String, Object?>>[
        {'kind': 'h2', 'level': 2, 'text': '章节标题'},
        {'kind': 'p', 'text': '第一段正文'},
        {'kind': 'li', 'level': 1, 'text': '列表甲'},
        {'kind': 'li', 'level': 1, 'text': '列表乙'},
        {'kind': 'pre', 'text': 'void main() {\n  print("hi");\n}'},
      ];

      /// 长块切块发送：每块最多 8 个字符，译文原样大写（拼回去要逐字符对得上）。
      /// [sent] 记下主机实际收到的每一批，用来证明长块真的被切开了。
      HostPocketTranslateApi tinyPieces(List<List<String>> sent) {
        Future<Object?> call(String endpoint, Map<String, Object?> args, [Duration? timeout]) async {
          if (endpoint == 'pocketTranslate/limits') {
            return <String, Object?>{
              'available': true,
              'maxTexts': 32,
              'maxTotalChars': 40000,
              'maxTextChars': 8,
            };
          }
          final texts = (args['texts'] as List).cast<String>();
          sent.add(texts);
          return [for (final text in texts) text.toUpperCase()];
        }

        return HostPocketTranslateApi(call);
      }

      /// 打开阅读器、让假 WebView 交出 [blocks]、按一次「译」。
      Future<void> open(WidgetTester tester, List<Map<String, Object?>> blocks, {PocketTranslateApi? api}) async {
        SharedPreferences.setMockInitialValues({DigestReaderPage.noticeKey: true});
        // 一屏放下五块：顺序断言要每一块都真的挂上来。
        tester.view.physicalSize = const Size(1200, 3600);
        tester.view.devicePixelRatio = 3;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(_app(DigestReaderPage(item: _item(), translateApi: api ?? _FakeTranslateApi())));
        await tester.pumpAndSettle();
        fake.controller!.jsResult = jsonEncode(blocks);
        await tester.tap(find.text(zh.digestTranslate));
        await tester.pumpAndSettle();
      }

      Finder inBlock(int index, Finder finder) =>
          find.descendant(of: find.byKey(DigestTranslationView.blockKey(index)), matching: finder);

      testWidgets('a heading keeps the heading style: bold and larger than the body', (tester) async {
        await open(tester, body);

        final heading = tester.widget<SelectableText>(inBlock(0, find.byType(SelectableText)));
        final paragraph = tester.widget<SelectableText>(inBlock(1, find.byType(SelectableText)));
        expect(find.text('译：章节标题'), findsOneWidget);
        expect(heading.style?.fontWeight, FontWeight.bold);
        expect(heading.style!.fontSize!, greaterThan(paragraph.style!.fontSize!), reason: '标题的字号来自主题，比正文大');
        expect(paragraph.style?.fontWeight, isNot(FontWeight.bold), reason: '正文不加粗');
      });

      testWidgets('both list items render, each with a bullet', (tester) async {
        await open(tester, body);

        expect(find.text('译：列表甲'), findsOneWidget);
        expect(find.text('译：列表乙'), findsOneWidget);
        expect(inBlock(2, find.text('• ')), findsOneWidget);
        expect(inBlock(3, find.text('• ')), findsOneWidget);
      });

      testWidgets('an ordered list is numbered down the list', (tester) async {
        await open(tester, [
          {'kind': 'li', 'level': 1, 'ordered': true, 'text': '第一步'},
          {'kind': 'li', 'level': 1, 'ordered': true, 'text': '第二步'},
          {'kind': 'li', 'level': 2, 'ordered': true, 'text': '子步骤'},
        ]);

        expect(inBlock(0, find.text('1. ')), findsOneWidget);
        expect(inBlock(1, find.text('2. ')), findsOneWidget);
        expect(inBlock(2, find.text('1. ')), findsOneWidget, reason: '嵌套那层重新从 1 数');
      });

      testWidgets('the code block is set in the app monospace face, newlines kept', (tester) async {
        await open(tester, body);

        final code = tester.widget<SelectableText>(inBlock(4, find.byType(SelectableText)));
        expect(code.style?.fontFamily, AppType.monoFamily);
        expect(code.data, contains('print("hi")'));
        expect(code.data, contains('\n'), reason: '块内换行还在，不是被压成一行');
      });

      testWidgets('the blocks are laid out in the order the page gave them', (tester) async {
        await open(tester, body);

        final tops = [
          for (var index = 0; index < body.length; index++) tester.getTopLeft(find.byKey(DigestTranslationView.blockKey(index))).dy,
        ];
        for (var index = 1; index < tops.length; index++) {
          expect(tops[index], greaterThan(tops[index - 1]), reason: '第 $index 块在第 ${index - 1} 块下面');
        }
      });

      testWidgets('a long block is split for the host but stays one block on screen', (tester) async {
        final sent = <List<String>>[];
        await open(tester, [
          {'kind': 'p', 'text': 'alpha beta gamma delta'},
        ], api: tinyPieces(sent));

        final pieces = sent.expand((batch) => batch).toList();
        expect(pieces.length, greaterThan(1), reason: '22 个字符按 8 切，确实分几块发出去');
        expect(pieces.every((piece) => piece.length <= 8), isTrue);
        expect(find.text('ALPHA BETA GAMMA DELTA'), findsOneWidget, reason: '切块拼回同一块');
        expect(
          find.descendant(of: find.byType(DigestTranslationView), matching: find.byType(SelectableText)),
          findsOneWidget,
          reason: '切块发送不等于切成多段',
        );
      });

      testWidgets('a block that fails keeps its source, its kind and the 未译 mark', (tester) async {
        await open(tester, [
          {'kind': 'h2', 'level': 2, 'text': '会失败的标题'},
          {'kind': 'p', 'text': '好的正文'},
        ], api: _FakeTranslateApi(bad: {'会失败的标题'}));

        expect(find.text('会失败的标题'), findsOneWidget, reason: '失败那块保留原文');
        expect(find.text(zh.digestTranslateUntranslated), findsOneWidget);
        final heading = tester.widget<SelectableText>(inBlock(0, find.byType(SelectableText)));
        expect(heading.style?.fontWeight, FontWeight.bold, reason: '没译出来也还是标题的样子');
        expect(find.text('译：好的正文'), findsOneWidget);
      });
    });
  });
}
