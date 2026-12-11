// What 朗读 says when something goes wrong, and the one way every 朗读 button
// starts reading.
//
// 语音输入与语音通话已在 1.2.2 移除，所以这里不再有「听写/通话失败」的分支：
// 只剩朗读的失败说法。

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../speech/read_aloud.dart';
import '../chat/secret_mask.dart';
import '../common/brief_notice.dart';

/// Why reading aloud failed, in a sentence.
String speechErrorText(L10n l10n, Object error) => switch (error) {
  ReadAloudNotSetUp() => l10n.speechNotSetUp,
  ReadAloudNothingToRead() => l10n.speechNothingToRead,
  _ => l10n.speechReadFailed,
};

/// Reads the reply [id] ([markdown]) aloud, or stops it; failures as a brief notice.
void readAloudReply(BuildContext context, String id, String markdown) {
  final l10n = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  unawaited(
    ProviderScope.containerOf(context, listen: false)
        .read(readAloudProvider.notifier)
        .toggle(
          id,
          // Keys and tokens in a reply are neither sent to a voice nor spoken.
          maskSecrets(markdown, mark: ''),
          onError: (error) => messenger?.showBriefNotice(speechErrorText(l10n, error)),
        ),
  );
}
