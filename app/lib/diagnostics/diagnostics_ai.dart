// 「一键诊断」: a new conversation seeded with the manual diagnostics report
// plus this launch's performance and resource ledgers. Nothing is sent until
// the person taps send.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'diagnostics_bundle.dart';
import 'diagnostics_markdown.dart';
import 'redact.dart';

/// Hard cap for the composer text (characters), below the share text limit
/// that would otherwise turn the prompt into an attachment.
const diagnosticsAiPromptLimit = 16000;

/// The manual snapshot (system IME evidence included) and this-launch ledgers
/// as one redacted prompt. [intro] is the localized question.
String diagnosticsAiPrompt({
  required DiagnosticsSnapshot snapshot,
  required String intro,
  String performance = '',
  String resources = '',
  int maxChars = diagnosticsAiPromptLimit,
}) {
  assert(maxChars > 0);
  final b = StringBuffer()
    ..writeln(intro.trim())
    ..writeln()
    ..write(diagnosticsMarkdown(snapshot).trimRight())
    ..writeln();
  if (performance.trim().isNotEmpty) {
    b
      ..writeln()
      ..writeln('## 本次启动性能账本')
      ..writeln('```')
      ..writeln(performance.trimRight())
      ..writeln('```');
  }
  if (resources.trim().isNotEmpty) {
    b
      ..writeln()
      ..writeln('## 本次资源账本')
      ..writeln('```')
      ..writeln(resources.trimRight())
      ..writeln('```');
  }
  return _limit(redactDiagnostics(b.toString().trimRight()), maxChars);
}

/// Collects the manual snapshot for the one-tap prompt; tests swap in a fake.
final diagnosticsAiSnapshotProvider = Provider<Future<DiagnosticsSnapshot> Function(DateTime at)>(
  (ref) => (at) => collectDiagnostics(ref, at, includeSystemIme: true),
);

String _limit(String text, int maxChars) {
  if (text.length <= maxChars) return text;
  const note = '\n…（诊断内容过长已截断；完整内容可导出诊断包）';
  if (maxChars <= note.length) return note.substring(0, maxChars);
  var end = maxChars - note.length;
  final codes = text.codeUnits;
  // Do not split a surrogate pair.
  if (end > 0 && end < codes.length) {
    final before = codes[end - 1];
    final after = codes[end];
    if (before >= 0xd800 && before <= 0xdbff && after >= 0xdc00 && after <= 0xdfff) end--;
  }
  return '${text.substring(0, end)}$note';
}
