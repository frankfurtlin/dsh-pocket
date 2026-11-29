// 翻译 RPC 的线形与切段策略：端点名、线上参数、批量 / 切块、错误归类。
//
// 这些都对着主机插件 `dsh-pocket-translate` 的源码（`lib/service.js` 里
// `translate(text, texts, targetLanguage, sourceLanguage, signal)` 与
// `markRemoteMethods(...)`）写：参数是平铺的形参名，返回值与入参等长。

import 'dart:async';

import 'package:dsh_app/digest/pocket_translate_api.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

/// 一次被记下来的线上调用。
class _Call {
  _Call(this.endpoint, this.args, this.timeout);

  final String endpoint;
  final Map<String, Object?> args;
  final Duration? timeout;
}

/// 用闭包装的假 RPC：记录调用，按 endpoint 回话。
class _Wire {
  final calls = <_Call>[];

  /// endpoint → 回话（可以 throw）。
  final answers = <String, Future<Object?> Function(_Call)>{};

  HostPocketTranslateApi api({
    Duration callTimeout = const Duration(seconds: 5),
    Duration limitsTimeout = const Duration(seconds: 5),
  }) => HostPocketTranslateApi(
    (endpoint, args, [timeout]) {
      final call = _Call(endpoint, args, timeout);
      calls.add(call);
      final answer = answers[endpoint];
      if (answer == null) return Future.error(const DshHttpException(404, 'not found'));
      return answer(call);
    },
    callTimeout: callTimeout,
    limitsTimeout: limitsTimeout,
  );

  /// 可用的主机：给上限 + echo 译文。
  void usable({int maxTextChars = 4000, int maxTexts = 32, int maxTotalChars = 40000, String Function(String)? echo}) {
    answers['pocketTranslate/limits'] = (_) => Future.value({
      'available': true,
      'maxTextChars': maxTextChars,
      'maxTexts': maxTexts,
      'maxTotalChars': maxTotalChars,
      'provider': 'opencode-go',
      'model': 'qwen3.8-flash',
    });
    answers['pocketTranslate/translate'] = (call) {
      final texts = (call.args['texts'] as List).cast<String>();
      final result = echo?.call(texts.join('\u0000'));
      if (result != null) return Future.value(result.split('\u0000'));
      return Future.value([for (final text in texts) text.toUpperCase()]);
    };
  }
}

void main() {
  group('limits', () {
    test('reads the limits and probes once', () async {
      final wire = _Wire()..usable(maxTextChars: 1200, maxTexts: 8);
      final api = wire.api();

      final limits = await api.limits();
      expect(limits.available, isTrue);
      expect(limits.maxTextChars, 1200);
      expect(limits.maxTexts, 8);
      expect(limits.provider, 'opencode-go');
      expect(limits.model, 'qwen3.8-flash');

      await api.limits();
      expect(wire.calls, hasLength(1), reason: '第二次读的是缓存');
      expect(wire.calls.single.endpoint, 'pocketTranslate/limits');
      expect(wire.calls.single.args, isEmpty, reason: 'limits 没有参数');
    });

    test('a missing plugin (HTTP 404) is unavailable, never an exception', () async {
      final wire = _Wire();
      final limits = await wire.api().limits();
      expect(limits.available, isFalse);
      expect(limits.reason, 'unavailable');
      // 切段仍然有一组能用的默认值，不会按 0 切。
      expect(limits.maxTextChars, greaterThan(0));
    });

    test('a gateway error is unavailable too', () async {
      final wire = _Wire()
        ..answers['pocketTranslate/limits'] = (_) =>
            Future.error(const DshRemoteException('gateway/internal', 'boom'));
      final limits = await wire.api().limits();
      expect(limits.available, isFalse);
    });

    test('a host that says it cannot translate stays unavailable', () async {
      final wire = _Wire()
        ..answers['pocketTranslate/limits'] = (_) => Future.value({
          'available': false,
          'reason': 'provider-not-registered:opencode-go',
          'maxTextChars': 4000,
        });
      final limits = await wire.api().limits();
      expect(limits.available, isFalse);
      expect(limits.reason, 'provider-not-registered:opencode-go');
    });
  });

  group('translate', () {
    test('sends flat named args, batches by maxTexts, one call after another', () async {
      // 5 段，每批最多 2 条。
      final wire = _Wire()..usable(maxTexts: 2);
      final result = await wire.api().translate(['a', 'b', 'c', 'd', 'e'], targetLanguage: 'zh');

      expect(result.texts, ['A', 'B', 'C', 'D', 'E']);
      expect(result.failed, isEmpty);

      final translateCalls = wire.calls.where((call) => call.endpoint == 'pocketTranslate/translate').toList();
      expect(translateCalls, hasLength(3), reason: '2 + 2 + 1，逐批串行');
      for (final call in translateCalls) {
        // 平铺的 texts / targetLanguage —— 和 cotTranslation 的 {request: {...}} 不同。
        expect(call.args.keys, unorderedEquals(['texts', 'targetLanguage']));
        expect(call.args['targetLanguage'], 'zh');
        expect(call.timeout, isNotNull, reason: '每次调用都带时限');
      }
      expect([for (final call in translateCalls) call.args['texts']], [
        ['a', 'b'],
        ['c', 'd'],
        ['e'],
      ]);
    });

    test('splits a long paragraph by maxTextChars at whitespace and joins it back', () async {
      final wire = _Wire()..usable(maxTextChars: 10);
      const long = 'alpha beta gamma delta';
      final result = await wire.api().translate([long], targetLanguage: 'en');

      final sent = [for (final call in wire.calls.where((c) => c.endpoint.endsWith('/translate'))) ...(call.args['texts'] as List).cast<String>()];
      expect(sent.length, greaterThan(1), reason: '22 个字符按 10 切');
      for (final piece in sent) {
        expect(piece.length, lessThanOrEqualTo(10));
      }
      expect(sent.every((piece) => piece.trim().isNotEmpty), isTrue);
      // 切块拼回去要和原文逐字符对齐（大小写由假 CLI 改掉）。
      expect(result.texts.single, 'ALPHA BETA GAMMA DELTA');
    });

    test('a long run without whitespace is cut without losing or splitting code units', () async {
      final wire = _Wire()..usable(maxTextChars: 8);
      final text = '😀' * 6; // 12 个 UTF-16 码元
      final result = await wire.api().translate([text], targetLanguage: 'en');

      final sent = [for (final call in wire.calls.where((c) => c.endpoint.endsWith('/translate'))) ...(call.args['texts'] as List).cast<String>()];
      expect(sent.join(), text, reason: '切块不丢字符');
      for (final piece in sent) {
        expect(piece.length, lessThanOrEqualTo(8));
        // 没有落单的代理项。
        expect(piece.runes.length * 2, piece.length);
      }
      expect(result.texts.single.toUpperCase(), text.toUpperCase());
    });

    test('respects maxTotalChars per call as well', () async {
      final wire = _Wire()..usable(maxTextChars: 8, maxTexts: 32, maxTotalChars: 10);
      final result = await wire.api().translate(['12345', '67890', 'abcde'], targetLanguage: 'zh');

      final calls = wire.calls.where((call) => call.endpoint.endsWith('/translate')).toList();
      expect(calls.length, greaterThan(1), reason: '每批最多 10 个字符');
      for (final call in calls) {
        final texts = (call.args['texts'] as List).cast<String>();
        expect(texts.fold<int>(0, (sum, text) => sum + text.length), lessThanOrEqualTo(10));
      }
      expect(result.texts, ['12345', '67890', 'ABCDE']);
    });

    test('a single failing piece keeps its source and marks only that one', () async {
      // 批量调用整批被拒 → 退成逐条，定位到坏的那一段。
      final wire = _Wire()..usable(maxTexts: 3);
      wire.answers['pocketTranslate/translate'] = (call) {
        final texts = (call.args['texts'] as List).cast<String>();
        if (texts.length > 1) {
          return Future.error(const DshRemoteException('pocket-translate/model-failed', 'batch refused'));
        }
        if (texts.single == 'bad') {
          return Future.error(const DshRemoteException('pocket-translate/model-failed', 'nope'));
        }
        return Future.value([texts.single.toUpperCase()]);
      };

      final result = await wire.api().translate(['one', 'bad', 'three'], targetLanguage: 'zh');
      expect(result.failed, {1});
      expect(result.texts, ['ONE', 'bad', 'THREE'], reason: '失败那段保留原文');
      expect(result.failure, PocketTranslateFailure.rejected);

      final sentSingle = [
        for (final call in wire.calls.where((c) => c.endpoint.endsWith('/translate')))
          (call.args['texts'] as List).cast<String>(),
      ];
      expect(sentSingle.first, hasLength(3), reason: '先批量');
      expect(sentSingle.skip(1).every((texts) => texts.length == 1), isTrue, reason: '然后逐条定位');
    });

    test('a batch failure that the single retries fix leaves no failure behind', () async {
      final wire = _Wire()..usable(maxTexts: 2);
      wire.answers['pocketTranslate/translate'] = (call) {
        final texts = (call.args['texts'] as List).cast<String>();
        if (texts.length > 1) {
          return Future.error(const DshRemoteException('pocket-translate/truncated', 'cut'));
        }
        return Future.value([texts.single.toUpperCase()]);
      };

      final result = await wire.api().translate(['a', 'b'], targetLanguage: 'zh');
      expect(result.failed, isEmpty);
      expect(result.failure, isNull, reason: '全救回来了就不该再报失败');
      expect(result.texts, ['A', 'B']);
    });

    test('a timeout is classified as a timeout and leaves every paragraph original', () async {
      final wire = _Wire()..usable(maxTexts: 3);
      wire.answers['pocketTranslate/translate'] = (_) => Completer<Object?>().future;
      final api = wire.api(callTimeout: const Duration(milliseconds: 30));

      final result = await api.translate(['a', 'b'], targetLanguage: 'zh');
      expect(result.failed, {0, 1});
      expect(result.texts, ['a', 'b']);
      expect(result.failure, PocketTranslateFailure.timeout);
    });

    test('an unreachable host fails the whole call without hammering it per paragraph', () async {
      final wire = _Wire()..usable(maxTexts: 2);
      wire.answers['pocketTranslate/translate'] = (_) =>
          Future.error(const DshTransportException('connection refused'));

      final result = await wire.api().translate(['a', 'b', 'c', 'd'], targetLanguage: 'zh');
      expect(result.failed, {0, 1, 2, 3});
      expect(result.failure, PocketTranslateFailure.unreachable);
      final translateCalls = wire.calls.where((call) => call.endpoint.endsWith('/translate')).toList();
      expect(translateCalls, hasLength(1), reason: '连不上就别把整篇文章都打一遍');
    });

    test('a malformed result (wrong length) is rejected, not silently accepted', () async {
      final wire = _Wire()..usable();
      // 一段发出去、回来两条：形状不对，不能拿第一条当译文。
      wire.answers['pocketTranslate/translate'] = (_) => Future.value(['x', 'y']);

      final result = await wire.api().translate(['a'], targetLanguage: 'zh');
      expect(result.failed, {0});
      expect(result.texts, ['a']);
      expect(result.failure, PocketTranslateFailure.rejected);
    });

    test('a non-string translation is rejected', () async {
      final wire = _Wire()..usable();
      wire.answers['pocketTranslate/translate'] = (_) => Future.value([42]);

      final result = await wire.api().translate(['a'], targetLanguage: 'zh');
      expect(result.failed, {0});
      expect(result.texts, ['a']);
      expect(result.failure, PocketTranslateFailure.rejected);
    });

    test('an unavailable plugin throws before any text is sent', () async {
      final wire = _Wire()
        ..answers['pocketTranslate/limits'] = (_) => Future.value({'available': false, 'reason': 'llm-service-missing'});
      final api = wire.api();

      await expectLater(
        api.translate(['secret article text'], targetLanguage: 'zh'),
        throwsA(
          isA<PocketTranslateException>().having(
            (error) => error.failure,
            'failure',
            PocketTranslateFailure.unavailable,
          ),
        ),
      );
      expect(wire.calls.where((call) => call.endpoint.endsWith('/translate')), isEmpty);
    });

    test('reports progress per paragraph', () async {
      final wire = _Wire()..usable(maxTexts: 2);
      final progress = <(int, int)>[];
      await wire.api().translate(
        ['a', 'b', 'c', 'd'],
        targetLanguage: 'zh',
        onProgress: (done, total) => progress.add((done, total)),
      );

      expect(progress, containsAllInOrder([(2, 4), (4, 4)]));
      expect(progress.last, (4, 4));
    });

    test('blank paragraphs are not sent and come back unchanged', () async {
      final wire = _Wire()..usable();
      final result = await wire.api().translate(['a', '   '], targetLanguage: 'zh');
      expect(result.texts, ['A', '   ']);
      final sent = [
        for (final call in wire.calls.where((c) => c.endpoint.endsWith('/translate')))
          ...(call.args['texts'] as List).cast<String>(),
      ];
      expect(sent, ['a']);
    });
  });

  group('splitting', () {
    test('paragraphs are lines, blank lines dropped, extras truncated', () {
      final body = splitBodyParagraphs('标题\n\n第一段\n \n第二段\n第三段', maxParagraphs: 3);
      expect(body.paragraphs, ['标题', '第一段', '第二段']);
      expect(body.truncated, isTrue);

      final all = splitBodyParagraphs('标题\n\n第一段\n', maxParagraphs: 10);
      expect(all.paragraphs, ['标题', '第一段']);
      expect(all.truncated, isFalse);
      expect(splitBodyParagraphs('   \n\n  ').isEmpty, isTrue);
    });

    test('a short text is one piece', () {
      final pieces = splitTranslationPieces('short', 100);
      expect(pieces, hasLength(1));
      expect(pieces.single.text, 'short');
      expect(pieces.single.suffix, isEmpty);
    });

    test('pieces keep the whitespace between them so the join is exact', () {
      const text = 'one two three four';
      final pieces = splitTranslationPieces(text, 8);
      expect([for (final piece in pieces) '${piece.text}${piece.suffix}'].join(), text);
    });
  });
}
