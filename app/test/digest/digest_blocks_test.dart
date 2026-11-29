// 抽取脚本的返回值怎么变成块：kind 收成枚举、层级夹紧、认不出来的丢掉。
//
// 这段解析有两处真机形状要守：Android 的 `runJavaScriptReturningResult` 有时把
// 结果连着引号一起给回来（外层 JSON 没解），有时直接给解好的 List；老站点在
// 脚本里兜底出来的又是一串纯文本。三种都要能读。

import 'dart:convert';

import 'package:dsh_app/digest/digest_blocks.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('fromJs', () {
    const sample = [
      {'kind': 'h1', 'level': 1, 'text': '标题'},
      {'kind': 'p', 'text': '  正文一  '},
      {'kind': 'li', 'level': 2, 'text': '嵌套列表项', 'ordered': true},
      {'kind': 'pre', 'text': 'void main() {\n  print(1);\n}'},
      {'kind': 'blockquote', 'text': '引用'},
      {'kind': 'figcaption', 'text': '图注'},
      {'kind': 'td', 'text': '单元格'},
    ];

    test('a JSON string becomes blocks in page order, with levels and ordered flags', () {
      final body = DigestBody.fromJs(jsonEncode(sample))!;

      expect([for (final block in body.blocks) block.kind], [
        DigestBlockKind.heading,
        DigestBlockKind.paragraph,
        DigestBlockKind.listItem,
        DigestBlockKind.code,
        DigestBlockKind.quote,
        DigestBlockKind.caption,
        DigestBlockKind.cell,
      ]);
      expect(body.blocks.first.level, 1);
      expect(body.blocks[1].text, '正文一', reason: '两头的空白去掉');
      expect(body.blocks[2].level, 2);
      expect(body.blocks[2].ordered, isTrue);
      expect(body.blocks[3].text, contains('\n'), reason: '代码块的换行原样保留');
    });

    test('a quoted JSON string (the platform did not unwrap it) is read too', () {
      final body = DigestBody.fromJs(jsonEncode(jsonEncode(sample)))!;
      expect(body.blocks, hasLength(sample.length));
      expect(body.blocks.first.kind, DigestBlockKind.heading);
    });

    test('an already decoded list is accepted', () {
      final body = DigestBody.fromJs(sample)!;
      expect(body.blocks, hasLength(sample.length));
    });

    test('an unknown kind, a blank text and a non-map entry are dropped', () {
      final body = DigestBody.fromJs(jsonEncode([
        {'kind': 'h7', 'text': '不认识'},
        {'kind': 'p', 'text': '   '},
        {'kind': 'p', 'text': 42},
        'not a block',
        {'kind': 'p', 'text': '留下的一段'},
      ]))!;

      expect(body.blocks, hasLength(1));
      expect(body.blocks.single.text, '留下的一段');
    });

    test('levels are clamped so a broken page cannot indent the text off screen', () {
      final body = DigestBody.fromJs(jsonEncode([
        {'kind': 'h6', 'text': '深层标题'},
        {'kind': 'h1', 'level': 99, 'text': '乱给的层级'},
        {'kind': 'li', 'level': 0, 'text': '最外层'},
        {'kind': 'li', 'level': 99, 'text': '太深了'},
      ]))!;

      expect(body.blocks.first.level, 1, reason: '没给层级时标题按 h1 收起');
      expect(body.blocks[1].level, 6, reason: 'h1 的 99 夹到 6');
      expect(body.blocks[2].level, 1, reason: '列表项最浅也按 1 算');
      expect(body.blocks[3].level, 6);
    });

    test('garbage is null, not an exception', () {
      expect(DigestBody.fromJs(null), isNull);
      expect(DigestBody.fromJs(''), isNull);
      expect(DigestBody.fromJs('undefined'), isNull);
      expect(DigestBody.fromJs('{"kind":"p"}'), isNull);
      expect(DigestBody.fromJs(42), isNull);
    });

    test('an empty array is an empty body, not null', () {
      final body = DigestBody.fromJs('[]')!;
      expect(body.isEmpty, isTrue);
    });
  });

  group('fromText', () {
    test('plain text becomes paragraph blocks, one per line, blanks dropped', () {
      final body = DigestBody.fromText('标题\n\n正文一\n \n正文二');
      expect([for (final block in body.blocks) block.kind], everyElement(DigestBlockKind.paragraph));
      expect([for (final block in body.blocks) block.text], ['标题', '正文一', '正文二']);
    });

    test('no text is no blocks', () {
      expect(DigestBody.fromText('  \n\n ').isEmpty, isTrue);
    });
  });
}
