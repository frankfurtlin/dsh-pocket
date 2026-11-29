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
import 'package:dsh_app/digest/digest_history_page.dart';
import 'package:dsh_app/digest/digest_reader_page.dart';
import 'package:dsh_app/digest/digest_tile.dart';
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
    // 主框架加载完成：页面收起加载条，测试里的 pumpAndSettle 也停得下来。
    scheduleMicrotask(() => delegate?.finished?.call(params.uri.toString()));
  }

  @override
  Future<void> reload() async {}

  @override
  Future<void> runJavaScript(String javaScript) async {}

  @override
  Future<Object> runJavaScriptReturningResult(String javaScript) async => '';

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
  WebResourceErrorCallback? failed;

  @override
  Future<void> setOnNavigationRequest(NavigationRequestCallback onNavigationRequest) async {}

  @override
  Future<void> setOnPageStarted(PageEventCallback onPageStarted) async {}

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

    expect(DigestReaderPage.subtitleOf(_item()), 'arXiv · 2026-11-29');
    expect(DigestReaderPage.subtitleOf(_item(source: '')), '2026-11-29');
    expect(DigestReaderPage.subtitleOf(_item(source: '', publishedAt: '')), isEmpty);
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

    // 错误页只盖住页面本身；顶栏的「在浏览器打开」还在，且仍然可用。
    await tester.tap(find.byTooltip(zh.webOpenInBrowser));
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
}
