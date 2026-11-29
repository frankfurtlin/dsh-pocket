// 缓存的真实性与编排：命中不重复请求、失败逐段落位、进度按「已译 n/m 段」。
//
// 证明缓存生效的三处证据，缺一不可：
//   1. 第二次跑完之后，假主机的 `calls` 是空的 —— 请求确实没发出去；
//   2. 换一个**新的** `PocketTranslationCache` 实例还是命中 —— 命中的是
//      SharedPreferences，不是进程里的那个内存 Map；
//   3. SharedPreferences 里真的躺着 `sha256(url + 语言 + 段文本)` 那个键。

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dsh_app/digest/pocket_translate_api.dart';
import 'package:dsh_app/digest/pocket_translation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 假主机：记下每次要翻的原文，按 [prefix] 造译文。
class _FakeApi implements PocketTranslateApi {
  _FakeApi({
    this.bad = const {},
    this.failure,
    this.failEverything = false,
    this.throwUnavailable = false,
  });

  /// 这些原文会被「主机拒绝」（落在 failed 里，保留原文）。
  final Set<String> bad;

  /// 有失败时报告的种类。
  final PocketTranslateFailure? failure;

  /// 整批都失败。
  final bool failEverything;

  /// 调用直接抛「插件不可用」（limits 说能用、真发的时候发现没有）。
  final bool throwUnavailable;

  final calls = <List<String>>[];
  final targets = <String>[];

  @override
  Future<PocketTranslateLimits> limits() async => const PocketTranslateLimits(available: true);

  @override
  Future<PocketTranslateResult> translate(
    List<String> texts, {
    required String targetLanguage,
    void Function(int done, int total)? onProgress,
  }) async {
    calls.add(List.of(texts));
    targets.add(targetLanguage);
    onProgress?.call(0, texts.length);
    if (throwUnavailable) {
      throw const PocketTranslateException(PocketTranslateFailure.unavailable, 'not installed');
    }
    final failed = <int>{};
    final out = <String>[];
    for (var index = 0; index < texts.length; index++) {
      if (failEverything || bad.contains(texts[index])) {
        failed.add(index);
        out.add(texts[index]);
      } else {
        out.add('译:${texts[index]}');
      }
    }
    onProgress?.call(texts.length - failed.length, texts.length);
    return PocketTranslateResult(
      texts: out,
      failed: failed,
      failure: failed.isEmpty ? null : (failure ?? PocketTranslateFailure.rejected),
    );
  }
}

const _url = 'https://example.com/pocket/a';
const _lang = 'zh';

PocketTranslation _translation({
  required PocketTranslateApi api,
  required PocketTranslationCache cache,
  int maxParagraphs = 60,
}) => PocketTranslation(api: api, cache: cache, url: _url, targetLanguage: _lang, maxParagraphs: maxParagraphs);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('translates every paragraph and writes the cache under sha256(url, language, text)', () async {
    final api = _FakeApi();
    final cache = PocketTranslationCache();
    final run = await _translation(api: api, cache: cache).run('one\ntwo');

    expect(run.paragraphs, ['one', 'two']);
    expect(run.texts, ['译:one', '译:two']);
    expect(run.failed, isEmpty);
    expect(run.cached, 0);
    expect(api.calls, [
      ['one', 'two'],
    ]);

    final prefs = await SharedPreferences.getInstance();
    final key = PocketTranslationCache.keyOf(_url, _lang, 'one');
    expect(prefs.getString(key), '译:one', reason: '键就是 sha256(url + 语言 + 段文本)');
    expect(prefs.getString(PocketTranslationCache.keyOf(_url, _lang, 'two')), '译:two');
  });

  test('a second run reads the cache: no request leaves the phone, even from a fresh cache object', () async {
    await _translation(api: _FakeApi(), cache: PocketTranslationCache()).run('one\ntwo');

    // 新实例 + 新假主机：内存里那份不在了，只剩 SharedPreferences。
    final api = _FakeApi();
    final run = await _translation(api: api, cache: PocketTranslationCache()).run('one\ntwo');

    expect(api.calls, isEmpty, reason: '命中缓存就不再请求主机');
    expect(run.cached, 2);
    expect(run.texts, ['译:one', '译:two']);
    expect(run.failed, isEmpty);
  });

  test('only the paragraph that failed is sent again, and it keeps its source', () async {
    final first = await _translation(api: _FakeApi(bad: {'two'}), cache: PocketTranslationCache()).run('one\ntwo');
    expect(first.failed, {1});
    expect(first.texts, ['译:one', 'two'], reason: '失败那段保留原文');
    expect(first.partial, isTrue);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(PocketTranslationCache.keyOf(_url, _lang, 'two')), isNull, reason: '失败的不进缓存');

    // 重试：第一段直接命中缓存，只有失败那段发出去；这次主机答应了。
    final api = _FakeApi();
    final second = await _translation(api: api, cache: PocketTranslationCache()).run('one\ntwo');
    expect(api.calls, [
      ['two'],
    ]);
    expect(second.failed, isEmpty);
    expect(second.texts, ['译:one', '译:two']);
    expect(second.cached, 1);
  });

  test('a whole-page failure keeps every paragraph and reports why', () async {
    final run = await _translation(
      api: _FakeApi(failEverything: true, failure: PocketTranslateFailure.unreachable),
      cache: PocketTranslationCache(),
    ).run('one\ntwo');

    expect(run.allFailed, isTrue);
    expect(run.texts, ['one', 'two']);
    expect(run.failure, PocketTranslateFailure.unreachable);
  });

  test('an unavailable plugin makes the whole page fail as unavailable', () async {
    final run = await _translation(
      api: _FakeApi(throwUnavailable: true),
      cache: PocketTranslationCache(),
    ).run('one');

    expect(run.allFailed, isTrue);
    expect(run.failure, PocketTranslateFailure.unavailable);
    expect(run.texts, ['one']);
  });

  test('progress counts cached paragraphs at once and the rest as they land', () async {
    final cache = PocketTranslationCache();
    await cache.write(_url, _lang, 'one', '译:one');

    final progress = <(int, int)>[];
    await _translation(api: _FakeApi(), cache: cache).run(
      'one\ntwo\nthree',
      onProgress: (done, total) => progress.add((done, total)),
    );

    expect(progress.first, (1, 3), reason: '开始就把缓存命中算进去');
    expect(progress.last, (3, 3));
    expect(progress, containsAllInOrder([(1, 3), (3, 3)]));
  });

  test('an empty page asks the host for nothing', () async {
    final api = _FakeApi();
    final run = await _translation(api: api, cache: PocketTranslationCache()).run('  \n\n ');
    expect(run.isEmpty, isTrue);
    expect(api.calls, isEmpty);
  });

  test('extra paragraphs are cut off and the run says so', () async {
    final run = await _translation(
      api: _FakeApi(),
      cache: PocketTranslationCache(),
      maxParagraphs: 2,
    ).run('one\ntwo\nthree');

    expect(run.paragraphs, ['one', 'two']);
    expect(run.truncated, isTrue);
  });

  test('cache keys are stable per url, language and paragraph, and clear() wipes them', () async {
    final key = PocketTranslationCache.keyOf(_url, _lang, '段落');
    expect(key, '$prefix${sha256.convert(utf8.encode('$_url\u0000$_lang\u0000段落'))}');

    final cache = PocketTranslationCache();
    await cache.write(_url, _lang, '段落', '段落译文');
    expect(await PocketTranslationCache().read(_url, _lang, '段落'), '段落译文');
    // 换 url 或换语言都不是同一段。
    expect(await cache.read('https://example.com/other', _lang, '段落'), isNull);
    expect(await cache.read(_url, 'en', '段落'), isNull);

    await cache.clear();
    expect(await PocketTranslationCache().read(_url, _lang, '段落'), isNull);
  });
}

/// 键都带同一个前缀（缓存清理与版本失效都靠它）。
const prefix = PocketTranslationCache.prefix;
