// 阅读器里的翻译：主机插件 `dsh-pocket-translate` 暴露的 Typert Remote 命名
// 空间 `pocketTranslate`（自研插件，模型 qwen3.8-flash，一次性调用、不建会话、
// 不带 agent 历史）。**不是** DSH 自带的 `cotTranslation`：那条是「已展开的思考
// 过程」的机器翻译，与阅读器无关。
//
// 现状（2026-11-30）：阅读器改成「先看中文 AI 摘要、再点阅读原文」之后，这一套
// 不再被界面接进来（`digest_translation_view.dart` 已删）。文件与它的单测保留，
// 等主机侧的翻译真的要用时再接回去。
//
// 两条线上调用（就是 `DshRpc.call`，形状见
// `packages/dsh_client/lib/src/cot_translation_api.dart`）：
//
//   POST /api/pocketTranslate/limits     无参数
//   POST /api/pocketTranslate/translate  { texts: string[], targetLanguage?: string }
//
// 参数是**平铺**的 `texts` / `targetLanguage`，不是 `{request: {...}}`：网关的
// SRC 发现按原型方法的形参名生成线上参数（插件的 `translate(text, texts,
// targetLanguage, sourceLanguage, signal)`），和 `cotTranslation/translate` 那种
// 单个 `request` 形参不同。
//
// `translate` 返回与入参等长的数组（插件把每段切块、逐块过模型，再把切块拼回
// 对应那一条）。失败时主机回 `{ok:false, error:{code, message, details}}`，代码形
// 如 `pocket-translate/timeout`、`pocket-translate/model-failed`。
//
// 这一层只做「切段 + 分批 + 串行 + 分类错误」，不碰 UI，也不抛不该抛的异常：
// `limits()` 失败一律折成 unavailable，`translate()` 把逐段结果连同失败下标一起
// 交回去，让阅读器能保留原文并标出是哪一段。

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';

/// 一次 Remote 调用：endpoint + 线上参数 → 解码后的值。
///
/// 第三个参数是这次调用的时限（[DshRpc.call] 的原样签名），生产实现就是
/// `client.rpc.call`；测试换成记录调用的假函数。
typedef PocketTranslateRpc = Future<Object?> Function(String endpoint, Map<String, Object?> args, [Duration? timeout]);

/// 翻译失败的种类；UI 只按这个分支给一句人话。
enum PocketTranslateFailure {
  /// 主机没装 / 没开这个插件，或网关不认这个命名空间（404、`gateway/*`）。
  unavailable,

  /// 连不上主机（socket、DNS、TLS、连接被拒）。
  unreachable,

  /// 主机或模型超时（本地等待超时，或 `pocket-translate/timeout`）。
  timeout,

  /// 主机明确拒绝：文本超限、模型失败、空输出、参数不认识。
  rejected,
}

/// 一次翻译失败，带不可变的种类与诊断信息。
class PocketTranslateException implements Exception {
  const PocketTranslateException(this.failure, this.message);

  final PocketTranslateFailure failure;

  /// 给日志和调试看的原文；UI 不上屏。
  final String message;

  @override
  String toString() => 'PocketTranslateException(${failure.name}): $message';
}

/// `pocketTranslate/limits` 的结果：可用性、单段上限、批量上限。
class PocketTranslateLimits {
  const PocketTranslateLimits({
    required this.available,
    this.maxTextChars = 4000,
    this.maxTexts = 32,
    this.maxTotalChars = 40000,
    this.provider = '',
    this.model = '',
    this.reason,
  });

  /// 插件的默认值（`lib/config.js` 的 `DEFAULTS`）在这里再兜一层：`limits`
  /// 拿不到或字段坏掉时，切段也不会按 0 来切。
  static const unavailable = PocketTranslateLimits(available: false);

  factory PocketTranslateLimits.fromJson(Object? json) {
    final map = json is Map ? json : const {};
    final maxTextChars = _intOf(map['maxTextChars']) ?? 4000;
    return PocketTranslateLimits(
      available: map['available'] == true,
      maxTextChars: maxTextChars > 0 ? maxTextChars : 4000,
      maxTexts: _positiveOr(_intOf(map['maxTexts']), 32),
      maxTotalChars: _positiveOr(_intOf(map['maxTotalChars']), 40000),
      provider: _stringOf(map['provider']),
      model: _stringOf(map['model']),
      reason: _stringOf(map['reason']).isEmpty ? null : _stringOf(map['reason']),
    );
  }

  /// 主机此刻能翻译（`llm` 服务在、provider 注册了、模型在目录里）。
  final bool available;

  /// 单条文本的上限（UTF-16 码元）；超了按这个切块。
  final int maxTextChars;

  /// 一次调用的 `texts` 条数上限。
  final int maxTexts;

  /// 一次调用的字符总数上限。
  final int maxTotalChars;

  final String provider;
  final String model;

  /// 不可用时插件给的原因（`provider-not-registered:*`、`model-not-listed`…），
  /// 或本地探测失败的种类名。只进日志。
  final String? reason;
}

int? _intOf(Object? value) => value is num ? value.toInt() : int.tryParse('${value ?? ''}');

int _positiveOr(int? value, int fallback) => value != null && value > 0 ? value : fallback;

String _stringOf(Object? value) => value is String ? value : '';

/// 原文切成「可以合法发出去」的块：每块的 `text` 不超过 [maxTextChars]，块之间
/// 的空格留在前一块的 `suffix` 里，拼回去时原样还原。
class TranslationPiece {
  const TranslationPiece(this.text, this.suffix);

  final String text;

  /// 这一块后面的空白（拼译文时照抄）。
  final String suffix;

  bool get blank => text.trim().isEmpty;
}

/// 把一段正文按 [maxTextChars] 切块；不超过上限时原样一块。
///
/// 在空白处断开（不把单词切两半）；没有空白可断时硬切，但不切开代理对
/// （emoji / 生僻字的两个码元）。
List<TranslationPiece> splitTranslationPieces(String text, int maxTextChars) {
  final limit = maxTextChars < 1 ? 1 : maxTextChars;
  if (text.length <= limit) return [TranslationPiece(text, '')];
  final out = <TranslationPiece>[];
  var offset = 0;
  while (text.length - offset > limit) {
    var cut = offset + limit;
    final unit = text.codeUnitAt(cut - 1);
    if (unit >= 0xD800 && unit <= 0xDBFF) cut -= 1;
    // 末段是「空白 + 最后一个词」时退到那段空白前，别把词留成孤儿。
    final head = text.substring(offset, cut);
    final ws = RegExp(r'\s+\S*$').firstMatch(head);
    if (ws != null && ws.start > 0) cut = offset + ws.start;
    if (cut <= offset) cut = offset + limit;
    final source = text.substring(offset, cut);
    final lead = RegExp(r'\s+').matchAsPrefix(text, cut);
    final suffix = lead?.group(0) ?? '';
    offset = cut + suffix.length;
    out.add(TranslationPiece(source, suffix));
  }
  out.add(TranslationPiece(text.substring(offset), ''));
  return out;
}

/// 网页正文 [body] 拆成的段落（每行一段，空行丢掉），最多 [maxParagraphs] 段。
///
/// 阅读器现在走结构化抽取（`digest_blocks.dart` 里那段注入脚本），这条路留给
/// 只有纯文本的场合：脚本一块都没认出来的老站点、测试直接喂的一段文字。
/// `innerText` 把每个块级元素放在单独一行，所以按行拆就是按自然段拆。
class BodyText {
  const BodyText({required this.paragraphs, required this.truncated});

  final List<String> paragraphs;

  /// 超过 [maxParagraphs] 被截掉了。一页 500 段就是 500 次模型调用，读一篇文章
  /// 没必要也不会有人等。
  final bool truncated;

  bool get isEmpty => paragraphs.isEmpty;
}

/// 把 [body] 拆成段落。默认最多 60 段（够一篇长文），超出的部分截掉并置
/// [BodyText.truncated]。
BodyText splitBodyParagraphs(String body, {int maxParagraphs = 60}) {
  final paragraphs = <String>[];
  for (final line in body.split(RegExp(r'\n+'))) {
    final text = line.trim();
    if (text.isEmpty) continue;
    if (paragraphs.length >= maxParagraphs) {
      return BodyText(paragraphs: paragraphs, truncated: true);
    }
    paragraphs.add(text);
  }
  return BodyText(paragraphs: paragraphs, truncated: false);
}

/// 中途结果：与入参等长，**还没译完的那条是 null**（原文不算译文，别拿它冒充）。
///
/// 一页正文常常要发两批：第一批回来、第二批还在主机上时，进度已经走到一半。
/// 阅读器靠这个把已经回来的段立刻放上屏，而不是等整篇翻完才第一次有字。
typedef PocketTranslatePartial = void Function(List<String?> texts);

/// 一次 `translate` 的结果：与入参等长的译文数组 + 失败下标。
class PocketTranslateResult {
  const PocketTranslateResult({required this.texts, this.failed = const {}, this.failure});

  /// 与入参逐条对应；失败的那条是原文。
  final List<String> texts;

  /// 没译出来的下标；阅读器据此保留原文并标出来。
  final Set<int> failed;

  /// 见过的最严重的失败种类（整页失败时给一句原因）。
  final PocketTranslateFailure? failure;

  bool get complete => failed.isEmpty;
}

/// 阅读器需要的翻译后端。
abstract interface class PocketTranslateApi {
  /// 可用性与上限。失败不抛，折成 [PocketTranslateLimits.unavailable]。
  Future<PocketTranslateLimits> limits();

  /// 把 [texts] 逐条翻成 [targetLanguage]。
  ///
  /// 优先进 `texts` 批量发；单条超长按 `maxTextChars` 切块；条目数 / 总字符超上限
  /// 时再分批，逐批串行。单条失败只影响那一条（批量失败会退成逐条重试来定位）。
  ///
  /// [onProgress] 报「已译 done / 共 total 条」；[onPartial] 在每批回来时把
  /// 「到此刻为止译完的条」交出去——两者分开，是因为进度管进度，文字管文字：
  /// 只有进度没有文字，真机上就是一屏空白加一个数字。
  ///
  /// 只有「插件不可用」会抛 [PocketTranslateException]；其余失败都落在结果的
  /// [PocketTranslateResult.failed] 里，UI 能把它们逐段标出来。
  Future<PocketTranslateResult> translate(
    List<String> texts, {
    required String targetLanguage,
    void Function(int done, int total)? onProgress,
    PocketTranslatePartial? onPartial,
  });
}

/// 走主机 `pocketTranslate` 命名空间的实现。
class HostPocketTranslateApi implements PocketTranslateApi {
  HostPocketTranslateApi(
    this._rpc, {
    this.callTimeout = const Duration(seconds: 90),
    this.limitsTimeout = const Duration(seconds: 15),
  });

  /// 绑定一个已连接的客户端（`client.rpc.call` 原样传进来）。
  HostPocketTranslateApi.on(DshClient client) : this(client.rpc.call);

  /// 一次 `translate` 的上限：插件自己的整次调用超时默认 60s，这里留够余量。
  final Duration callTimeout;

  /// 一次 `limits` 探测的上限：探不到就当没有。
  final Duration limitsTimeout;

  final PocketTranslateRpc _rpc;

  PocketTranslateLimits? _limits;

  @override
  Future<PocketTranslateLimits> limits() async => _limits ??= await _readLimits();

  Future<PocketTranslateLimits> _readLimits() async {
    try {
      final value = await _rpc('pocketTranslate/limits', const {}, limitsTimeout).timeout(limitsTimeout);
      return PocketTranslateLimits.fromJson(value);
    } on Object catch (error) {
      // 线上没有这个端点（插件没装 / 被关掉）就是 404，网关的其它错误也一样：
      // 都不该让阅读器炸掉，按钮置灰就够了。
      return PocketTranslateLimits(available: false, reason: _failureOf(error).name);
    }
  }

  @override
  Future<PocketTranslateResult> translate(
    List<String> texts, {
    required String targetLanguage,
    void Function(int done, int total)? onProgress,
    PocketTranslatePartial? onPartial,
  }) async {
    if (texts.isEmpty) return const PocketTranslateResult(texts: []);
    final limits = await this.limits();
    if (!limits.available) {
      throw PocketTranslateException(
        PocketTranslateFailure.unavailable,
        'pocketTranslate is unavailable (${limits.reason ?? 'unknown'})',
      );
    }

    // 每个入参条目切成若干块；块的顺序即发出去的顺序。
    final pieces = <(int entry, TranslationPiece piece)>[];
    for (var entry = 0; entry < texts.length; entry++) {
      for (final piece in splitTranslationPieces(texts[entry], limits.maxTextChars)) {
        pieces.add((entry, piece));
      }
    }

    final translated = List<String?>.filled(pieces.length, null);
    for (var index = 0; index < pieces.length; index++) {
      if (pieces[index].$2.blank) translated[index] = pieces[index].$2.text;
    }

    final pending = [
      for (var index = 0; index < pieces.length; index++)
        if (translated[index] == null) index,
    ];
    // 进度按「条目」算：全部块都回来的条目才算译完。
    PocketTranslateFailure? failure;
    var stop = false;
    var cursor = 0;
    // 每批（以及逐条重试的每一条）回来就报一次：进度和已经译完的文字一起给
    // 出去，阅读器才能一边翻一边显示。
    void report() {
      onProgress?.call(_entriesDone(pieces, translated, texts.length), texts.length);
      onPartial?.call(_partial(pieces, translated, texts.length));
    }

    while (cursor < pending.length && !stop) {
      final batch = <int>[];
      var chars = 0;
      while (cursor < pending.length && batch.length < limits.maxTexts) {
        final length = pieces[pending[cursor]].$2.text.length;
        if (batch.isNotEmpty && chars + length > limits.maxTotalChars) break;
        batch.add(pending[cursor]);
        chars += length;
        cursor++;
      }
      if (batch.isEmpty) break; // maxTotalChars < maxTextChars 的病态配置

      try {
        final translations = await _call(pieces, batch, targetLanguage);
        for (var at = 0; at < batch.length; at++) {
          translated[batch[at]] = translations[at];
        }
      } on PocketTranslateException catch (error) {
        failure = _worse(failure, error.failure);
        if (error.failure == PocketTranslateFailure.unavailable ||
            error.failure == PocketTranslateFailure.unreachable) {
          // 主机没装 / 连不上：后面的批次同样会失败，别把整篇文章都打一遍。
          stop = true;
          break;
        }
        if (batch.length == 1) {
          // 已经是单条，失败就是这一段。
        } else {
          // 整批被拒 / 超时：退成逐条，把失败定位到那一段。
          for (final index in batch) {
            try {
              final one = await _call(pieces, [index], targetLanguage);
              translated[index] = one.single;
              // 逐条重试每救回一条就先上屏一条：一批 28 条要跑好几分钟。
              report();
            } on PocketTranslateException catch (single) {
              failure = _worse(failure, single.failure);
              if (single.failure == PocketTranslateFailure.unavailable ||
                  single.failure == PocketTranslateFailure.unreachable) {
                stop = true;
                break;
              }
            }
          }
          if (stop) break;
        }
      }
      report();
    }

    // 拼回每个条目；任何一块失败就整条保留原文并标出来。
    final out = List<String>.of(texts);
    final failed = <int>{};
    for (var entry = 0; entry < texts.length; entry++) {
      final own = [
        for (var index = 0; index < pieces.length; index++)
          if (pieces[index].$1 == entry) index,
      ];
      if (own.any((index) => translated[index] == null)) {
        failed.add(entry);
        continue;
      }
      out[entry] = [for (final index in own) '${translated[index]}${pieces[index].$2.suffix}'].join();
    }
    report();
    // 逐条重试全救回来了就不算失败，别让 UI 以为出过事。
    return PocketTranslateResult(texts: out, failed: failed, failure: failed.isEmpty ? null : failure);
  }

  /// 一次批量调用，返回与 [batch] 等长的译文。
  Future<List<String>> _call(List<(int, TranslationPiece)> pieces, List<int> batch, String targetLanguage) async {
    final texts = [for (final index in batch) pieces[index].$2.text];
    final Object? value;
    try {
      value = await _rpc('pocketTranslate/translate', {
        'texts': texts,
        'targetLanguage': targetLanguage,
      }, callTimeout).timeout(callTimeout);
    } on PocketTranslateException {
      rethrow;
    } on Object catch (error) {
      throw PocketTranslateException(_failureOf(error), '$error');
    }
    if (value is! List || value.length != texts.length) {
      throw PocketTranslateException(
        PocketTranslateFailure.rejected,
        'pocketTranslate/translate returned ${value is List ? '${value.length}' : value.runtimeType} '
        'translation(s) for ${texts.length} text(s)',
      );
    }
    final out = <String>[];
    for (final item in value) {
      if (item is! String) {
        throw PocketTranslateException(
          PocketTranslateFailure.rejected,
          'pocketTranslate/translate returned ${item.runtimeType}, expected a string',
        );
      }
      out.add(item);
    }
    return out;
  }
}

/// 还有几个条目没译完（跨块算一个条目）。
int _entriesLeft(List<(int, TranslationPiece)> pieces, List<String?> translated) {
  final missing = <int>{};
  for (var index = 0; index < pieces.length; index++) {
    if (translated[index] == null) missing.add(pieces[index].$1);
  }
  return missing.length;
}

int _entriesDone(List<(int, TranslationPiece)> pieces, List<String?> translated, int total) =>
    total - _entriesLeft(pieces, translated);

/// 到此刻为止逐条拼好的译文：整条的每一块都回来了才给，否则是 null。
///
/// 拼一半的译文不上屏（半句话比没有更糟）；失败的那条也不在这里——失败要等
/// 整次调用结束、确定是「没译出来」而不是「还在路上」才算。
List<String?> _partial(List<(int, TranslationPiece)> pieces, List<String?> translated, int total) {
  final complete = List<bool>.filled(total, true);
  for (var index = 0; index < pieces.length; index++) {
    if (translated[index] == null) complete[pieces[index].$1] = false;
  }
  final out = List<String?>.filled(total, null);
  for (var index = 0; index < pieces.length; index++) {
    final entry = pieces[index].$1;
    if (!complete[entry]) continue;
    // 块的顺序就是原文顺序，直接往后接。
    out[entry] = '${out[entry] ?? ''}${translated[index]}${pieces[index].$2.suffix}';
  }
  return out;
}

/// [failure] 与 [next] 里更该报的那个：不可用 / 连不上优先，其次超时，再次被拒。
PocketTranslateFailure _worse(PocketTranslateFailure? failure, PocketTranslateFailure next) {
  if (failure == null) return next;
  int rank(PocketTranslateFailure value) => switch (value) {
    PocketTranslateFailure.unavailable => 0,
    PocketTranslateFailure.unreachable => 1,
    PocketTranslateFailure.timeout => 2,
    PocketTranslateFailure.rejected => 3,
  };
  return rank(next) < rank(failure) ? next : failure;
}

/// 把一次调用抛出的东西归到 [PocketTranslateFailure]。
///
/// 主机自己的失败是 `DshRemoteException`（带 `pocket-translate/*` 代码）；插件
/// 不在时是 HTTP 404 的 `DshHttpException`；网关的错误码以 `gateway/` 开头。
PocketTranslateFailure _failureOf(Object error) {
  if (error is PocketTranslateException) return error.failure;
  if (error is TimeoutException) return PocketTranslateFailure.timeout;
  if (error is DshHttpException) {
    // 401/403：登录或 Host/Origin 信任被拒；404：没有这个端点；415：不是 JSON。
    // 从阅读器看都是「主机这边没有翻译可用」。
    return PocketTranslateFailure.unavailable;
  }
  if (error is DshRemoteException) {
    if (error.isGatewayError) return PocketTranslateFailure.unavailable;
    return switch (error.code) {
      'pocket-translate/timeout' => PocketTranslateFailure.timeout,
      'pocket-translate/cancelled' => PocketTranslateFailure.timeout,
      'pocket-translate/llm-unavailable' => PocketTranslateFailure.unavailable,
      _ => PocketTranslateFailure.rejected,
    };
  }
  if (error is DshTransportException || error is DshCarrierLostException) {
    return PocketTranslateFailure.unreachable;
  }
  if (error is DshCarrierRefusedException) return PocketTranslateFailure.unavailable;
  return PocketTranslateFailure.rejected;
}
