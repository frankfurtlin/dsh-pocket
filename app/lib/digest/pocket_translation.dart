// 阅读器翻译的「编排」层：正文 → 段落 → 缓存 → 分批 → 逐段落位。
//
// 它与 [PocketTranslateApi] 分开，是为了让缓存和失败归类可以被单独测：API 只
// 负责线上调用（切块 / 分批也在那里，因为限流参数来自 `limits`），这一层决定
// 「哪些段要发出去、发出去的结果放哪、哪一段保留了原文」。
//
// 缓存键 = sha256(url + targetLanguage + 段文本)。同一篇文章、同一种目标语言、
// 同一段文字，译文永远一样，所以没有 TTL；失效靠三件事：
//   * 键前缀带版本号（`digest.translate.v1.`），换模型 / 换提示词时改版本；
//   * 超过 [PocketTranslationCache.maxEntries] 条时整批清掉（宁可重译，也不要
//     让 preferences 无限膨胀）；
//   * [PocketTranslationCache.clear] 供测试和「清空缓存」用。

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pocket_translate_api.dart';

/// 译文缓存：SharedPreferences 里的一堆 key，外加一层内存，避免一页里反复读盘。
class PocketTranslationCache {
  PocketTranslationCache({SharedPreferences? prefs}) : _prefs = prefs;

  /// 键前缀；改模型或改提示词时把 `v1` 往上加，旧译文自然不再命中。
  static const prefix = 'digest.translate.v1.';

  /// 超过这么多条就整批清掉。
  static const maxEntries = 512;

  SharedPreferences? _prefs;
  final Map<String, String> _hot = {};

  /// 键 = sha256(url + targetLanguage + 段文本)。
  ///
  /// 三段之间用 `\u0000` 隔开，免得 `("ab", "c")` 与 `("a", "bc")` 撞在一起
  /// ——它仍然是这三样东西的摘要，只是没有拼接歧义。
  static String keyOf(String url, String targetLanguage, String text) {
    final digest = sha256.convert(utf8.encode('$url\u0000$targetLanguage\u0000$text'));
    return '$prefix$digest';
  }

  /// 一次取一串（与 [texts] 等长，未命中是 null）。
  Future<List<String?>> readMany(String url, String targetLanguage, List<String> texts) async {
    final out = <String?>[];
    SharedPreferences? prefs;
    for (final text in texts) {
      final key = keyOf(url, targetLanguage, text);
      final hot = _hot[key];
      if (hot != null) {
        out.add(hot);
        continue;
      }
      prefs ??= await _store();
      final stored = prefs.getString(key);
      if (stored != null) _hot[key] = stored;
      out.add(stored);
    }
    return out;
  }

  /// 读一条；没有就是 null。
  Future<String?> read(String url, String targetLanguage, String text) async {
    final key = keyOf(url, targetLanguage, text);
    final hot = _hot[key];
    if (hot != null) return hot;
    final prefs = await _store();
    final stored = prefs.getString(key);
    if (stored != null) _hot[key] = stored;
    return stored;
  }

  /// 写一条。
  Future<void> write(String url, String targetLanguage, String text, String translation) async {
    if (translation.trim().isEmpty) return;
    final key = keyOf(url, targetLanguage, text);
    if (_hot[key] == translation) return;
    final prefs = await _store();
    await prefs.setString(key, translation);
    _hot[key] = translation;
    await _prune(prefs);
  }

  /// 清空本 App 的所有译文缓存。
  Future<void> clear() async {
    _hot.clear();
    final prefs = await _store();
    for (final key in prefs.getKeys().where((key) => key.startsWith(prefix)).toList()) {
      await prefs.remove(key);
    }
  }

  Future<SharedPreferences> _store() async => _prefs ??= await SharedPreferences.getInstance();

  /// 条目太多时整批清掉：读一次键列表，比给每条记时间戳便宜得多。
  Future<void> _prune(SharedPreferences prefs) async {
    final keys = prefs.getKeys().where((key) => key.startsWith(prefix)).toList();
    if (keys.length <= maxEntries) return;
    for (final key in keys) {
      await prefs.remove(key);
    }
    _hot.clear();
  }
}

/// 一次翻译的完整结果，直接给阅读器渲染。
class PocketTranslationRun {
  const PocketTranslationRun({
    required this.paragraphs,
    required this.texts,
    this.failed = const {},
    this.cached = 0,
    this.failure,
    this.truncated = false,
  });

  /// 原文段落（与 [texts] 等长）。
  final List<String> paragraphs;

  /// 译文；失败的那段是原文。
  final List<String> texts;

  /// 没译出来的段落下标。
  final Set<int> failed;

  /// 有多少段直接命中了缓存（没发请求）。
  final int cached;

  /// 见过的最严重的失败种类。
  final PocketTranslateFailure? failure;

  /// 原文段落超过上限、只译了前面一部分。
  final bool truncated;

  bool get isEmpty => paragraphs.isEmpty;

  /// 一段都没译出来（整页失败，给「重试」）。
  bool get allFailed => paragraphs.isNotEmpty && failed.length == paragraphs.length;

  /// 有没有失败（整页或部分）。
  bool get partial => failed.isNotEmpty && !allFailed;
}

/// 把一页正文翻成译文：先读缓存，只把没命中的段落发出去。
class PocketTranslation {
  const PocketTranslation({
    required this.api,
    required this.cache,
    required this.url,
    required this.targetLanguage,
    this.maxParagraphs = 60,
  });

  final PocketTranslateApi api;
  final PocketTranslationCache cache;
  final String url;
  final String targetLanguage;

  /// 一页最多译多少段（见 [splitBodyParagraphs]）。
  final int maxParagraphs;

  /// 翻一页正文；[onProgress] 报「已译 done / 共 total 段」。
  ///
  /// [onPartial] 是「翻到一半能给屏的东西」：每有一批结果回来，就把已经译出来的
  /// 那几段按原文顺序拼成一份 [PocketTranslationRun] 交出去（还没回来的段不在
  /// 里面——别拿原文冒充译文）。一篇 60 段的文章第一批回来就有字可读，不用等
  /// 第二批跑完；否则真机上就是「进度 32/60、正文一片空白」。
  Future<PocketTranslationRun> run(
    String body, {
    void Function(int done, int total)? onProgress,
    void Function(PocketTranslationRun run)? onPartial,
  }) async {
    final split = splitBodyParagraphs(body, maxParagraphs: maxParagraphs);
    final paragraphs = split.paragraphs;
    if (paragraphs.isEmpty) {
      return PocketTranslationRun(paragraphs: const [], texts: const [], truncated: split.truncated);
    }

    final cached = await cache.readMany(url, targetLanguage, paragraphs);
    final texts = [for (var index = 0; index < paragraphs.length; index++) cached[index] ?? paragraphs[index]];
    final missing = [
      for (var index = 0; index < paragraphs.length; index++)
        if (cached[index] == null) index,
    ];
    final hits = paragraphs.length - missing.length;
    // 已经有译文（缓存命中或这一批刚回来）的段。
    final ready = <int>{
      for (var index = 0; index < paragraphs.length; index++)
        if (cached[index] != null) index,
    };

    /// 把「已经有译文的段」按原文顺序拼成一份能直接渲染的结果。
    void publish() {
      if (onPartial == null || ready.isEmpty) return;
      final order = [for (var index = 0; index < paragraphs.length; index++) if (ready.contains(index)) index];
      onPartial(
        PocketTranslationRun(
          paragraphs: [for (final index in order) paragraphs[index]],
          texts: [for (final index in order) texts[index]],
          cached: order.where((index) => cached[index] != null).length,
          // 截断与否由整次调用结束时的那份结果来说：半路上说「只译了前 N 段」，
          // 读起来像已经放弃了。
        ),
      );
    }

    onProgress?.call(hits, paragraphs.length);
    publish();
    if (missing.isEmpty) {
      return PocketTranslationRun(paragraphs: paragraphs, texts: texts, cached: hits, truncated: split.truncated);
    }

    final PocketTranslateResult result;
    try {
      result = await api.translate(
        [for (final index in missing) paragraphs[index]],
        targetLanguage: targetLanguage,
        onProgress: (done, _) => onProgress?.call(hits + done, paragraphs.length),
        // 主机逐条回来的译文先落进 texts，再把「到现在为止能读的」交出去。
        onPartial: (partial) {
          for (var at = 0; at < missing.length && at < partial.length; at++) {
            final text = partial[at];
            if (text == null) continue;
            ready.add(missing[at]);
            texts[missing[at]] = text;
          }
          publish();
        },
      );
    } on PocketTranslateException catch (error) {
      // 插件不可用（或压根连不上）：整页失败，一段都没译。已经靠缓存 / 中途结果
      // 拿到译文的段不算失败——它们本来就是能读的。
      return PocketTranslationRun(
        paragraphs: paragraphs,
        texts: texts,
        failed: {for (final index in missing) if (!ready.contains(index)) index},
        cached: hits,
        failure: error.failure,
        truncated: split.truncated,
      );
    }

    final failed = <int>{};
    for (var at = 0; at < missing.length; at++) {
      final index = missing[at];
      if (result.failed.contains(at)) {
        failed.add(index);
        continue;
      }
      final translated = result.texts[at];
      texts[index] = translated;
      await cache.write(url, targetLanguage, paragraphs[index], translated);
    }
    onProgress?.call(paragraphs.length - failed.length, paragraphs.length);
    return PocketTranslationRun(
      paragraphs: paragraphs,
      texts: texts,
      failed: failed,
      cached: hits,
      failure: result.failure,
      truncated: split.truncated,
    );
  }
}
