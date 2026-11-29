// 缓存的真实性与编排：命中不重复请求、失败逐段落位、进度按「已译 n/m 段」。
//
// 证明缓存生效的三处证据，缺一不可：
//   1. 第二次跑完之后，假主机的 `calls` 是空的 —— 请求确实没发出去；
//   2. 换一个**新的** `PocketTranslationCache` 实例还是命中 —— 命中的是
//      SharedPreferences，不是进程里的那个内存 Map；
//   3. SharedPreferences 里真的躺着 `sha256(url + 语言 + 段文本)` 那个键。

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dsh_app/digest/digest_blocks.dart';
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
    PocketTranslatePartial? onPartial,
  }) async {
    calls.add(List.of(texts));
    targets.add(targetLanguage);
    onProgress?.call(0, texts.length);
    if (throwUnavailable) {
      throw const PocketTranslateException(PocketTranslateFailure.unavailable, 'not installed');
    }
    final failed = <int>{};
    final out = List<String>.of(texts);
    final partial = List<String?>.filled(texts.length, null);
    for (var index = 0; index < texts.length; index++) {
      if (failEverything || bad.contains(texts[index])) {
        failed.add(index);
        continue;
      }
      out[index] = '译:${texts[index]}';
      // 逐条回来：真实主机也是一批一批给，这里一条一条给，看得更细。
      partial[index] = out[index];
      onPartial?.call(List.of(partial));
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
  int maxBlocks = 60,
}) => PocketTranslation(api: api, cache: cache, url: _url, targetLanguage: _lang, maxBlocks: maxBlocks);

/// 旧的测试都拿纯文本当正文：一段一行，换成段落块。
DigestBody _body(String text) => DigestBody.fromText(text);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('translates every paragraph and writes the cache under sha256(url, language, text)', () async {
    final api = _FakeApi();
    final cache = PocketTranslationCache();
    final run = await _translation(api: api, cache: cache).run(_body('one\ntwo'));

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
    await _translation(api: _FakeApi(), cache: PocketTranslationCache()).run(_body('one\ntwo'));

    // 新实例 + 新假主机：内存里那份不在了，只剩 SharedPreferences。
    final api = _FakeApi();
    final run = await _translation(api: api, cache: PocketTranslationCache()).run(_body('one\ntwo'));

    expect(api.calls, isEmpty, reason: '命中缓存就不再请求主机');
    expect(run.cached, 2);
    expect(run.texts, ['译:one', '译:two']);
    expect(run.failed, isEmpty);
  });

  test('only the paragraph that failed is sent again, and it keeps its source', () async {
    final first = await _translation(api: _FakeApi(bad: {'two'}), cache: PocketTranslationCache()).run(_body('one\ntwo'));
    expect(first.failed, {1});
    expect(first.texts, ['译:one', 'two'], reason: '失败那段保留原文');
    expect(first.partial, isTrue);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(PocketTranslationCache.keyOf(_url, _lang, 'two')), isNull, reason: '失败的不进缓存');

    // 重试：第一段直接命中缓存，只有失败那段发出去；这次主机答应了。
    final api = _FakeApi();
    final second = await _translation(api: api, cache: PocketTranslationCache()).run(_body('one\ntwo'));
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
    ).run(_body('one\ntwo'));

    expect(run.allFailed, isTrue);
    expect(run.texts, ['one', 'two']);
    expect(run.failure, PocketTranslateFailure.unreachable);
  });

  test('an unavailable plugin makes the whole page fail as unavailable', () async {
    final run = await _translation(
      api: _FakeApi(throwUnavailable: true),
      cache: PocketTranslationCache(),
    ).run(_body('one'));

    expect(run.allFailed, isTrue);
    expect(run.failure, PocketTranslateFailure.unavailable);
    expect(run.texts, ['one']);
  });

  test('progress counts cached paragraphs at once and the rest as they land', () async {
    final cache = PocketTranslationCache();
    await cache.write(_url, _lang, 'one', '译:one');

    final progress = <(int, int)>[];
    await _translation(api: _FakeApi(), cache: cache).run(
      _body('one\ntwo\nthree'),
      onProgress: (done, total) => progress.add((done, total)),
    );

    expect(progress.first, (1, 3), reason: '开始就把缓存命中算进去');
    expect(progress.last, (3, 3));
    expect(progress, containsAllInOrder([(1, 3), (3, 3)]));
  });

  test('a partial run carries only the paragraphs already translated, in page order', () async {
    // 真机那次：一页 60 段分两批发，第一批回来时进度已经动了，屏上却没有字。
    // 这里锁住「翻到一半能交给屏的东西」：只有已经拿到译文的段，按原文顺序，
    // 且绝不拿原文冒充译文。
    final cache = PocketTranslationCache();
    await cache.write(_url, _lang, 'two', '译:two');

    final partials = <PocketTranslationRun>[];
    final run = await _translation(api: _FakeApi(), cache: cache).run(
      _body('one\ntwo\nthree'),
      onPartial: partials.add,
    );

    expect(partials.first.paragraphs, ['two'], reason: '开跑先给出缓存里那一段');
    expect(partials.first.texts, ['译:two']);
    expect(partials.last.paragraphs, ['one', 'two', 'three']);
    expect(partials.last.texts, ['译:one', '译:two', '译:three']);
    expect(
      partials.expand((partial) => partial.texts),
      everyElement(startsWith('译:')),
      reason: '还没回来的段不进快照：原文不是译文',
    );
    expect(partials.every((partial) => partial.paragraphs.isNotEmpty), isTrue);
    expect(partials.every((partial) => partial.truncated), isFalse, reason: '半路不提截断，那会读成已经放弃了');

    // 整次调用的结果仍然是完整的三段。
    expect(run.texts, ['译:one', '译:two', '译:three']);
  });

  test('the block structure rides along: kinds and levels stay, a failure keeps its kind', () async {
    const body = DigestBody([
      DigestBlock(kind: DigestBlockKind.heading, text: '章节', level: 2),
      DigestBlock(kind: DigestBlockKind.paragraph, text: '正文一'),
      DigestBlock(kind: DigestBlockKind.listItem, text: '列表项', level: 1, ordered: true),
      DigestBlock(kind: DigestBlockKind.code, text: 'void main() {}'),
      DigestBlock(kind: DigestBlockKind.paragraph, text: '会失败的一段'),
    ]);

    final run = await _translation(
      api: _FakeApi(bad: {'会失败的一段'}),
      cache: PocketTranslationCache(),
    ).run(body);

    expect([for (final block in run.blocks) block.kind], [
      DigestBlockKind.heading,
      DigestBlockKind.paragraph,
      DigestBlockKind.listItem,
      DigestBlockKind.code,
      DigestBlockKind.paragraph,
    ]);
    expect(run.blocks.first.level, 2);
    expect(run.blocks[2].ordered, isTrue);
    expect(run.failed, {4});
    expect(run.texts[4], '会失败的一段', reason: '失败那块保留原文');
    expect(run.blocks[4].kind, DigestBlockKind.paragraph, reason: '失败不改结构');
    expect(run.texts[0], '译:章节');
  });

  test('the cache keys on text only: a heading with a cached text still renders as a heading', () async {
    // 结构不进缓存：第一次是段落，第二次是标题，文字一样就直接命中缓存。
    await _translation(api: _FakeApi(), cache: PocketTranslationCache()).run(_body('标题'));

    final api = _FakeApi();
    final run = await _translation(api: api, cache: PocketTranslationCache()).run(
      const DigestBody([DigestBlock(kind: DigestBlockKind.heading, text: '标题', level: 2)]),
    );

    expect(api.calls, isEmpty, reason: '缓存只认 url + 语言 + 块文本');
    expect(run.blocks.single.kind, DigestBlockKind.heading);
    expect(run.blocks.single.level, 2);
    expect(run.texts.single, '译:标题');
  });

  test('an empty page asks the host for nothing', () async {
    final api = _FakeApi();
    final run = await _translation(api: api, cache: PocketTranslationCache()).run(_body('  \n\n '));
    expect(run.isEmpty, isTrue);
    expect(api.calls, isEmpty);
  });

  test('extra paragraphs are cut off and the run says so', () async {
    final run = await _translation(
      api: _FakeApi(),
      cache: PocketTranslationCache(),
      maxBlocks: 2,
    ).run(_body('one\ntwo\nthree'));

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
