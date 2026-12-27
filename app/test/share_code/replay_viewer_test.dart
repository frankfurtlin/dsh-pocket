// 导出的对话网页是用户直接打开的页面：品牌必须是 DSH Pocket，内联脚本的
// CSP 哈希也必须和脚本正文一致（改了页面文案却忘更新哈希，浏览器会拒绝执行）。

import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dsh_app/share_code/replay_viewer.g.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the offline conversation viewer carries DSH Pocket branding and a matching CSP hash', () {
    final page = replayViewerPage;
    for (final label in ['用 DSH Pocket 打开', '下载 DSH Pocket', '查看对话 · DSH Pocket', 'Open in DSH Pocket']) {
      expect(page, contains(label));
    }
    final csp = RegExp(r"script-src 'sha256-([^']+)'").firstMatch(page)?.group(1);
    final script = RegExp(r'<script>(.*?)</script>', dotAll: true).firstMatch(page)?.group(1);
    expect(csp, isNotNull);
    expect(script, isNotNull);
    final actual = base64Encode(crypto.sha256.convert(utf8.encode(script!)).bytes);
    expect(actual, csp, reason: 'CSP 哈希必须对应实际内联脚本');
    // 新的分享格式标识。
    expect(page, contains('.dshpocket'));
    expect(page, contains('dshpocket://'));
  });
}
