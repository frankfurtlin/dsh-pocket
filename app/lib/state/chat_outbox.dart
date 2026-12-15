// Offline outbox for chat prompts: text the person sent while the phone had no
// usable connection. Keyed by host + session; the controller puts them back on
// screen and sends them (same requestId, so the Host dedups) after the next
// snapshot lands.

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class OutboxPrompt {
  const OutboxPrompt({required this.requestId, required this.text, required this.time, this.mode = 'queue'});

  final String requestId;
  final String text;
  final DateTime time;
  final String mode;

  Map<String, Object?> toJson() => {
    'requestId': requestId,
    'text': text,
    'time': time.toIso8601String(),
    'mode': mode,
  };

  static OutboxPrompt? fromJson(Object? json) {
    if (json is! Map) return null;
    final requestId = json['requestId'];
    final text = json['text'];
    if (requestId is! String || requestId.isEmpty || text is! String || text.isEmpty) return null;
    final time = DateTime.tryParse(json['time'] as String? ?? '') ?? DateTime.now();
    final mode = json['mode'] is String ? json['mode'] as String : 'queue';
    return OutboxPrompt(requestId: requestId, text: text, time: time, mode: mode);
  }
}

class ChatOutbox {
  const ChatOutbox();

  static const key = 'chat.offline.outbox';

  String _slot(String hostId, String sessionId) => '$hostId/$sessionId';

  Future<List<OutboxPrompt>> load(String hostId, String sessionId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null || raw.isEmpty) return const [];
      final map = jsonDecode(raw);
      if (map is! Map) return const [];
      final list = map[_slot(hostId, sessionId)];
      if (list is! List) return const [];
      return [for (final entry in list) ?OutboxPrompt.fromJson(entry)];
    } catch (_) {
      return const [];
    }
  }

  Future<void> save(String hostId, String sessionId, List<OutboxPrompt> prompts) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      final map = raw == null || raw.isEmpty ? <String, Object?>{} : (jsonDecode(raw) as Map).cast<String, Object?>();
      if (prompts.isEmpty) {
        map.remove(_slot(hostId, sessionId));
      } else {
        map[_slot(hostId, sessionId)] = [for (final p in prompts) p.toJson()];
      }
      await prefs.setString(key, jsonEncode(map));
    } catch (_) {}
  }
}
