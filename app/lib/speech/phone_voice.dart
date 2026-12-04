// 朗读: the phone's own text-to-speech. The native side is the device plugin
// (android CompanionVoicePlugin.kt, channel `dsh/companion_voice`); the app
// keeps no audio, and nothing here leaves the phone.
//
// One speaker for the whole app: lines are queued behind each other, each after
// the engine is up, so a reply is read without gaps between its sentences.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum SpeechVoiceEventType {
  start,
  range,
  done,
  stopped,
  error,
}

class SpeechVoiceEvent {
  const SpeechVoiceEvent(this.type, this.id);

  final SpeechVoiceEventType type;
  final String id;
}

/// The native side, as it is.
class PhoneVoice {
  PhoneVoice([MethodChannel? channel]) : _channel = channel ?? const MethodChannel('dsh/companion_voice') {
    _channel.setMethodCallHandler(_heard);
  }

  final MethodChannel _channel;
  final _events = StreamController<SpeechVoiceEvent>.broadcast();

  /// A touch higher and a touch slower than the engine's default: the app's own
  /// reading voice in every place it speaks.
  static const pitch = 1.12;
  static const rate = 1.0;

  Stream<SpeechVoiceEvent> get events => _events.stream;

  Future<void> _heard(MethodCall call) async {
    if (call.method != 'event') return;
    final args = call.arguments;
    if (args is! Map) return;
    final type = SpeechVoiceEventType.values.asNameMap()[args['type']];
    final id = args['id'];
    if (type == null || id is! String) return;
    _events.add(SpeechVoiceEvent(type, id));
  }

  /// Whether the phone's engine can speak [language] (starting it the first time).
  Future<bool> ready({String language = 'zh-CN'}) async {
    try {
      return await _channel.invokeMethod<bool>('ready', {'language': language}) ?? false;
    } on Object {
      return false;
    }
  }

  /// Queues [text] under [id] in the phone's voice, or replaces what it is saying with [flush].
  Future<bool> speak(String id, String text, {bool flush = false}) async {
    try {
      return await _channel.invokeMethod<bool>('speak', {
            'id': id,
            'text': text,
            'flush': flush,
            'pitch': pitch,
            'rate': rate,
          }) ??
          false;
    } on Object {
      return false;
    }
  }

  Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } on Object {
      // Nothing was speaking, or there is no engine.
    }
  }

  void dispose() => unawaited(_events.close());
}

final phoneVoiceProvider = Provider<PhoneVoice>((ref) {
  final voice = PhoneVoice();
  ref.onDispose(voice.dispose);
  return voice;
});

/// Lines in the phone's voice, in order, each after the engine is up; the next
/// is queued while one plays. A line the engine won't take ends as an error,
/// or whoever waits for its end would wait for good.
class SpeechSpeaker {
  SpeechSpeaker(this._voice) {
    _native = _voice.events.listen(_forward);
  }

  final PhoneVoice _voice;
  late final StreamSubscription<SpeechVoiceEvent> _native;
  final _events = StreamController<SpeechVoiceEvent>.broadcast();

  bool _phoneReady = false;
  Future<void> _phoneLines = Future.value();
  int _generation = 0;

  Stream<SpeechVoiceEvent> get events => _events.stream;

  /// Whether the phone's engine can speak now (starting it the first time).
  Future<bool> ready() async => _phoneReady = await _voice.ready();

  /// Queues [text] under [id]; [flush] first drops what is being said.
  void speak(String id, String text, {bool flush = false}) {
    if (flush) stop();
    final generation = _generation;
    _phoneLines = _phoneLines.then((_) async {
      if (!_phoneReady) await ready();
      if (generation != _generation || await _voice.speak(id, text, flush: flush)) return;
      if (!_events.isClosed) _events.add(SpeechVoiceEvent(SpeechVoiceEventType.error, id));
    });
  }

  /// Silence now: nothing queued plays, nothing on its way is waited for.
  void stop() {
    _generation++;
    unawaited(_voice.stop());
  }

  void _forward(SpeechVoiceEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  void dispose() {
    stop();
    unawaited(_native.cancel());
    unawaited(_events.close());
  }
}

final speechSpeakerProvider = Provider<SpeechSpeaker>((ref) {
  final speaker = SpeechSpeaker(ref.watch(phoneVoiceProvider));
  ref.onDispose(speaker.dispose);
  return speaker;
});
