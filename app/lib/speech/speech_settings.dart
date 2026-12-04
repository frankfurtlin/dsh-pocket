// 朗读: whose voice reads replies aloud (the phone's own since 1.2.0: the
// DeepSeek account it could also use was removed).
//
// 语音输入与语音通话已在 1.2.2 移除（本地识别模型、通话页、麦克风与云端识别），
// 所以这里原来的「云端识别」（CloudAsrSettings）与「通话」（CallSettings）两节
// 一并删掉了：没有界面再写它们，留着只会让设置里出现读不到的东西。

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../companion/companion_voice_source.dart';
import '../state/android_features.dart';

const speechVoiceKeys = VoiceSettingsKeys(
  on: 'speech_voice_enabled',
  plain: 'speech_voice_v1',
  openaiKey: 'speech_voice_openai_key',
  headers: 'speech_voice_custom_headers',
  presetKeys: 'speech_voice_preset_keys',
);

/// The 朗读 voice: the phone's own text-to-speech, always. Its `on` is unused
/// (reading aloud is a button, not a switch).
///
/// The cloud branches of [CompanionVoiceSettings] (preset / OpenAI-compatible /
/// custom) are kept: since 1.2.1 no 朗读 page offers them, and only 伙伴小屋's
/// full voice page can still choose one.
class SpeechVoiceSettingsController extends VoiceOutputSettingsController {
  @override
  VoiceSettingsKeys get keys => speechVoiceKeys;

  @override
  CompanionVoiceSettings get defaults => const CompanionVoiceSettings(source: CompanionVoiceSource.system);

  /// DeepSeek 账号已于 1.2.0 移除，朗读统一走手机自己的 TTS：旧存的 DeepSeek
  /// 海星 / 暗潮（或别的云端音色）在读到时静默归一到系统，不再报「没有凭据」。
  @override
  CompanionVoiceSettings migrate(CompanionVoiceSettings saved) =>
      saved.source == CompanionVoiceSource.system ? saved : saved.copyWith(source: CompanionVoiceSource.system);
}

final speechVoiceSettingsProvider = NotifierProvider<SpeechVoiceSettingsController, CompanionVoiceSettings?>(
  SpeechVoiceSettingsController.new,
);

/// Her voice as it is used: her own settings, or 朗读's when she follows them
/// (still only when she is switched on, and never cloned). On HarmonyOS the
/// room's speaker plays only the phone's own voice: an external one would be
/// fetched (and paid for) and then have no player.
final companionEffectiveVoiceProvider = Provider<CompanionVoiceSettings?>((ref) {
  final own = ref.watch(companionVoiceSettingsProvider);
  if (own != null && ref.watch(operatingSystemProvider) == 'ohos') {
    return own.copyWith(source: CompanionVoiceSource.system, follow: false, cloneOn: false);
  }
  if (own == null || !own.follow) return own;
  final shared = ref.watch(speechVoiceSettingsProvider);
  if (shared == null) return null;
  return shared.copyWith(on: own.on, follow: true, cloneOn: false);
});
