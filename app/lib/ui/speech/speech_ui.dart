// What 朗读 says when something goes wrong, and the one way every 朗读 button
// starts reading.
//
// 语音输入与语音通话已在 1.2.2 移除，所以这里不再有「听写/通话失败」的分支：
// 只剩朗读的失败说法。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../speech/deepseek_speech.dart';
import '../../speech/read_aloud.dart';
import '../chat/secret_mask.dart';
import '../common/brief_notice.dart';

/// Why reading aloud failed, in a sentence.
String speechErrorText(L10n l10n, Object error) => switch (error) {
  ReadAloudNotSetUp() => l10n.speechNotSetUp,
  DeepSeekSpeechError(:final failure) => switch (failure) {
    DeepSeekSpeechFailure.noCredential => l10n.speechNoCredential,
    DeepSeekSpeechFailure.accountUnusable => l10n.speechAccountUnusable,
    DeepSeekSpeechFailure.signIn => l10n.speechSignIn,
    DeepSeekSpeechFailure.unauthorized => l10n.speechUnauthorized,
    DeepSeekSpeechFailure.insufficientBalance => l10n.speechBalance,
    DeepSeekSpeechFailure.rateLimited => l10n.speechRateLimited,
    DeepSeekSpeechFailure.rejected => l10n.speechNothingToRead,
    DeepSeekSpeechFailure.tooLarge => l10n.speechTooLong,
    DeepSeekSpeechFailure.busy => l10n.speechBusy,
    DeepSeekSpeechFailure.network => l10n.speechNetwork,
    DeepSeekSpeechFailure.protocol => l10n.speechReadFailed,
    DeepSeekSpeechFailure.insecure => l10n.speechInsecure,
  },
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
