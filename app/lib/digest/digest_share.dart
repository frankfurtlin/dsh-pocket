// 消息的分享（按钮在阅读器顶栏）：AI 摘要第一段 ＋ 换行 ＋ 原文链接。
//
// 系统分享（share_plus → Android ACTION_SEND / 选择器）会把已安装的 QQ、微信
// 等能接收文字的 App 都列出来；不发图片、不需要 QQ/微信 SDK。

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../diagnostics/pocket_log.dart';
import '../l10n/l10n.dart';
import '../ui/common/brief_notice.dart';
import 'digest_api.dart';

/// 一条消息的分享文案。
///
/// 列表里显示的就是 AI 摘要的 tldr（没有时退回原文摘要），所以这里也取它；
/// 只留第一段，后面换行接原始链接。
String digestShareText(DigestItem item) {
  final ai = item.aiSummary?.tldr.trim() ?? '';
  final summary = _firstParagraph(ai.isNotEmpty ? ai : item.summary);
  final url = item.url.trim();
  return [if (summary.isNotEmpty) summary, if (url.isNotEmpty) url].join('\n');
}

String _firstParagraph(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return '';
  final next = RegExp(r'\r?\n[ \t]*\r?\n').firstMatch(trimmed);
  return (next == null ? trimmed : trimmed.substring(0, next.start)).trim();
}

/// 复制分享文案，然后唤起系统分享面板。
///
/// 用户取消 / 系统没有分享目标时，剪贴板里仍有那份文案，所以补一句「已复制」。
Future<void> shareDigestItem(BuildContext context, DigestItem item) async {
  final text = digestShareText(item);
  if (text.isEmpty) return;

  var copied = false;
  try {
    await Clipboard.setData(ClipboardData(text: text));
    copied = true;
  } on Object catch (error) {
    PocketLog.instance.log('digest_share_copy', {'error': '$error'});
  }
  if (!context.mounted) return;

  try {
    final result = await SharePlus.instance.share(
      ShareParams(text: text, subject: item.title.trim().isEmpty ? null : item.title.trim()),
    );
    if (copied && context.mounted && result.status != ShareResultStatus.success) {
      showBriefNotice(context, context.l10n.commonCopied);
    }
  } on Object catch (error) {
    PocketLog.instance.log('digest_share', {'error': '$error'});
    if (copied && context.mounted) showBriefNotice(context, context.l10n.commonCopied);
  }
}
