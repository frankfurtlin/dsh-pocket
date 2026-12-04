// Speaking text as it comes (朗读): text is cut into short pieces at sentence
// ends, and each piece is handed to the phone's voice as soon as the one before
// it plays, so the first words are heard straight away.

import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'phone_voice.dart';

sealed class SpeechOutEvent {
  const SpeechOutEvent();
}

/// The first sound is playing.
final class SpeechOutStarted extends SpeechOutEvent {
  const SpeechOutStarted();
}

/// How loud the voice is now (0–1).
final class SpeechOutLevel extends SpeechOutEvent {
  const SpeechOutLevel(this.value);
  final double value;
}

/// Everything given was spoken (or [stop] ended it).
final class SpeechOutDone extends SpeechOutEvent {
  const SpeechOutDone();
}

final class SpeechOutFailed extends SpeechOutEvent {
  const SpeechOutFailed(this.error);
  final Object error;
}

abstract class SpeechOut {
  /// More text to say (deltas, appended in order).
  void add(String text);

  /// Nothing more is coming: what is left is said, then [SpeechOutDone].
  void finish();

  /// Silence now; [SpeechOutDone] follows.
  void stop();

  Stream<SpeechOutEvent> get events;

  /// Ended: done, stopped or failed.
  bool get ended;

  /// What has been heard of the text so far (the person may cut in midway).
  String get heard;

  /// Quieter while the person may be speaking over it ([on]), or back to full.
  void duck(bool on);

  /// [duck] turns it down (else it cannot, and stops instead).
  bool get canDuck;
}

/// [pieces] joined as they were said: a space only between two Latin ends.
String _joined(Iterable<String> pieces) {
  final out = StringBuffer();
  for (final piece in pieces) {
    if (piece.isEmpty) continue;
    if (out.isNotEmpty &&
        _latin.hasMatch(String.fromCharCode(out.toString().codeUnitAt(out.length - 1))) &&
        _latin.hasMatch(piece[0])) {
      out.write(' ');
    }
    out.write(piece);
  }
  return out.toString();
}

final _latin = RegExp(r'[A-Za-z0-9.,!?;:]');

// ── Text ───────────────────────────────────────────────────────────────────

final _fence = RegExp(r'```[\s\S]*?(```|$)');
final _displayMath = RegExp(r'\$\$[\s\S]*?(\$\$|$)');
final _image = RegExp(r'!\[[^\]]*\]\([^)]*\)');
final _link = RegExp(r'\[([^\]]+)\]\([^)]*\)');
final _bareUrl = RegExp(r'https?://\S+');
final _html = RegExp(r'<[^>\n]{1,80}>');
final _inlineCode = RegExp(r'`([^`\n]*)`');
final _emphasis = RegExp(r'(\*\*|__|\*|_|~~)(?=\S)(.+?)(?<=\S)\1');
final _lineMarks = RegExp(r'^\s{0,3}(#{1,6}\s+|>\s?|[-*+]\s+|\d{1,3}[.)]\s+)', multiLine: true);
final _tableRow = RegExp(r'^\s*\|.*\|\s*$', multiLine: true);
final _rule = RegExp(r'^\s*([-*_]\s*){3,}$', multiLine: true);

/// [markdown] as it should sound: no code blocks, tables, images, links'
/// addresses or formatting marks (a voice would read the marks out).
String speakable(String markdown) {
  var s = markdown
      .replaceAll(_fence, '\n')
      .replaceAll(_displayMath, ' ')
      .replaceAll(_image, '')
      .replaceAllMapped(_link, (m) => m[1]!)
      .replaceAll(_bareUrl, '')
      .replaceAll(_html, '')
      .replaceAll(_tableRow, '')
      .replaceAll(_rule, '')
      .replaceAllMapped(_inlineCode, (m) => m[1]!)
      .replaceAll(_lineMarks, '');
  s = s.replaceAllMapped(_emphasis, (m) => m[2]!);
  return s.replaceAll(RegExp(r'\n{2,}'), '\n').trim();
}

final _sentenceEnd = RegExp(r'[。！？!?…~～；;\n]+|[.](?=\s)');
final _pause = RegExp(r'[，,、：:）)」』]');

/// Where the first piece may end before its sentence does: a comma or a colon
/// (an ASCII one only before a space, so 1,000 and 3:30 stay whole).
final _firstPause = RegExp(r'[，、：；]|[,:](?=\s)');

/// Cuts text arriving in pieces into what can be spoken: whole sentences,
/// the first one short (to start soon: it may end at a comma once it has
/// [first] characters), later ones grouped up to [target].
class SpeechChunker {
  SpeechChunker({this.first = 8, this.target = 120, this.max = 300});

  final int first;
  final int target;
  final int max;
  final _buffer = StringBuffer();
  int _given = 0;

  void add(String text) => _buffer.write(text);

  /// The pieces ready now; with [final_], everything left.
  List<String> take({bool final_ = false}) {
    final out = <String>[];
    var rest = _buffer.toString();
    while (rest.isNotEmpty) {
      final want = _given == 0 ? first : target;
      // The first sentence end once there is enough to say.
      int? cut = _sentenceEnd.allMatches(rest).where((m) => m.end >= want).firstOrNull?.end;
      // The very first piece goes at a comma already: her voice starts sooner.
      if (_given == 0) {
        final pause = _firstPause.allMatches(rest).where((m) => m.end >= want).firstOrNull?.end;
        if (pause != null && (cut == null || pause < cut)) cut = pause;
      }
      if (cut != null && cut > max) cut = null;
      if (cut == null && rest.length >= max) {
        // Too long without an end: the last sentence end or pause before max, else max.
        final head = rest.substring(0, max);
        cut = _sentenceEnd.allMatches(head).lastOrNull?.end ?? _pause.allMatches(head).lastOrNull?.end ?? max;
      }
      if (cut == null) {
        if (!final_) break;
        cut = rest.length;
      }
      final piece = rest.substring(0, cut).trim();
      rest = rest.substring(cut);
      if (piece.isNotEmpty && RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(piece)) {
        out.add(piece);
        _given++;
      }
    }
    _buffer
      ..clear()
      ..write(rest);
    return out;
  }
}

// ── The phone's voice, sentence by sentence ────────────────────────────────

int _lines = 0;

/// The phone's own voice, through [speaker].
class SpeakerOut implements SpeechOut {
  SpeakerOut(this._speaker, {this.onPlaying}) {
    _sub = _speaker.events.listen(_heard);
  }

  final SpeechSpeaker _speaker;

  /// Told when a line starts and when the last one ends (a call listens
  /// more strictly while the voice plays).
  final void Function(bool playing)? onPlaying;
  final _chunker = SpeechChunker(first: 8, target: 60, max: 200);
  final _events = StreamController<SpeechOutEvent>.broadcast();
  late final StreamSubscription<SpeechVoiceEvent> _sub;
  final _open = <String>{};
  final _lineText = <String, String>{};
  final _saidLines = <String>[];

  /// Pieces not handed to the speaker yet: it fetches each line as soon as it
  /// is queued, so only a few go ahead of the one playing.
  final _held = Queue<String>();
  static const _ahead = 3;
  bool _finished = false;
  bool _ended = false;
  bool _started = false;
  int _failed = 0;
  int _said = 0;

  @override
  Stream<SpeechOutEvent> get events => _events.stream;

  @override
  bool get ended => _ended;

  @override
  void add(String text) {
    if (_finished || _ended) return;
    _chunker.add(text);
    _say(_chunker.take());
  }

  @override
  void finish() {
    if (_finished || _ended) return;
    _finished = true;
    _say(_chunker.take(final_: true));
    if (_open.isEmpty && _held.isEmpty) {
      _close(_said > 0 && _failed == _said ? const SpeechOutFailed('voice') : const SpeechOutDone());
    }
  }

  void _say(List<String> pieces) {
    _held.addAll(pieces);
    _release();
  }

  void _release() {
    while (_held.isNotEmpty && _open.length < _ahead && !_ended) {
      final id = 'r${++_lines}';
      final text = _held.removeFirst();
      _open.add(id);
      _lineText[id] = text;
      _said++;
      _speaker.speak(id, text);
    }
  }

  void _heard(SpeechVoiceEvent event) {
    if (!_open.contains(event.id)) return;
    switch (event.type) {
      case SpeechVoiceEventType.start:
        if (!_started) {
          _started = true;
          if (!_events.isClosed) _events.add(const SpeechOutStarted());
        }
        onPlaying?.call(true);
      case SpeechVoiceEventType.done || SpeechVoiceEventType.stopped || SpeechVoiceEventType.error:
        if (event.type == SpeechVoiceEventType.error) _failed++;
        if (event.type == SpeechVoiceEventType.done) _saidLines.add(_lineText[event.id] ?? '');
        _open.remove(event.id);
        _release();
        if (_open.isEmpty) {
          onPlaying?.call(false);
          if (_finished) {
            _close(_failed == _said ? const SpeechOutFailed('voice') : const SpeechOutDone());
          }
        }
      case SpeechVoiceEventType.range:
        // The phone's voice: a rough level while it speaks.
        if (!_events.isClosed) _events.add(SpeechOutLevel(0.4 + Random().nextDouble() * 0.4));
    }
  }

  /// Whole lines, as each finishes (the phone's voice tells no finer progress).
  @override
  String get heard => _joined(_saidLines);

  /// The phone's voice keeps its volume; the call's echo canceller copes.
  @override
  void duck(bool on) {}

  @override
  bool get canDuck => false;

  @override
  void stop() {
    if (_ended) return;
    if (_open.isNotEmpty) _speaker.stop();
    _open.clear();
    _held.clear();
    onPlaying?.call(false);
    _close(const SpeechOutDone());
  }

  void _close(SpeechOutEvent last) {
    if (_ended) return;
    _ended = true;
    if (!_events.isClosed) {
      _events.add(last);
      unawaited(_events.close());
    }
    unawaited(_sub.cancel());
  }
}
