// 没有 Kotlin 侧时的兴趣摘要：iOS / HarmonyOS 上 DigestSync 不存在，调通道会抛
// MissingPluginException，页面只剩一行错误。所以那边同一份 JSON 由 Dart 自己用
// HttpClient 拉（`_getJson`，推送历史本来就走这条路）。
//
// 这里真的起一个本机小服务器来验证：不用 widgets binding（它会拦掉所有 HTTP），
// 只用 dart:io 的那条路。

import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/digest/digest_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 服务器上那条内容的标题。
const _item = '本机服务器上的这一条';

const _feed = {
  'generatedAt': '2026-11-29T09:00:00+08:00',
  'items': [
    {
      'id': 'a',
      'title': _item,
      'summary': '摘要',
      'source': 'X',
      'url': 'https://example.com/a',
      'publishedAt': '2026-11-29T08:00:00Z',
      'tags': ['AI'],
    },
  ],
};

/// 本机只读服务器：喂一条摘要，数一下被请求了几次。
class _FeedServer {
  _FeedServer._(this._server);

  static Future<_FeedServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final feed = _FeedServer._(server);
    server.listen((request) async {
      feed.requests++;
      request.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(_feed));
      await request.response.close();
    });
    return feed;
  }

  final HttpServer _server;
  int requests = 0;

  String get url => 'http://127.0.0.1:${_server.port}/pocket/secret/digest.json';
  String get directory => 'http://127.0.0.1:${_server.port}/pocket/secret/';

  Future<void> close() => _server.close(force: true);
}

/// 当成没有 Kotlin 侧的系统：读 [server]。
void _useHttp(_FeedServer server) {
  DigestApi.native = false;
  DigestApi.feedUrl = server.url;
}

void main() {
  final wasNative = DigestApi.native;
  late String wasUrl;

  setUp(() {
    wasUrl = DigestApi.feedUrl;
    SharedPreferences.setMockInitialValues({});
    DigestApi.forgetCached();
  });

  tearDown(() {
    DigestApi.native = wasNative;
    DigestApi.feedUrl = wasUrl;
  });

  test('without the native side the feed is fetched here, once per window', () async {
    final server = await _FeedServer.start();
    addTearDown(server.close);
    _useHttp(server);

    final snapshot = await DigestApi.load();
    expect(snapshot.items.single.title, _item);
    expect(snapshot.enabled, isTrue);
    expect(server.requests, 1);

    // 切回 tab 会再问一次：节流之内读内存，不重复打请求。
    expect((await DigestApi.load()).items.single.title, _item);
    expect(server.requests, 1);

    // 目录由同一条地址推出来（推送历史要用），不额外请求。
    expect(await DigestApi.directory(), server.directory);
    expect(server.requests, 1);

    // 没有通知可标记：不能抛 MissingPluginException。
    await expectLater(DigestApi.markSeen(), completes);
    await expectLater(DigestApi.markSummarySeen('20261223-08'), completes);
  });

  test('the switch is kept on this phone, and refresh goes to the server', () async {
    final server = await _FeedServer.start();
    addTearDown(server.close);
    _useHttp(server);

    expect(await DigestApi.setEnabled(false), isFalse);
    expect((await DigestApi.load()).enabled, isFalse);
    expect(server.requests, 1);

    // 节流之内还是那份（内存里那份的开关也跟着改了）。
    expect((await DigestApi.load()).enabled, isFalse);
    expect(server.requests, 1);

    // 下拉刷新一定去服务器，回来也还是关着的。
    final refreshed = await DigestApi.refresh();
    expect(refreshed.items.single.title, _item);
    expect(refreshed.enabled, isFalse);
    expect(server.requests, 2);
  });
}
