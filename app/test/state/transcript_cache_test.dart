// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

// 会话正文缓存的回归测试：编解码、坏数据拒收、条数上限与按最近使用淘汰。
// 只碰临时目录，不建 Flutter 绑定、不联网。

import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_app/state/transcript_cache.dart';

SessionLogEvent event(int seq, {String type = 'user/message'}) => SessionLogEvent.fromJson({
  'seq': seq,
  'time': 1700000000000 + seq,
  'type': type,
  'data': {'seq': seq},
});

Directory tempDir() {
  final dir = Directory.systemTemp.createTempSync('transcript-cache-test');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

void main() {
  group('CachedTranscript', () {
    test('round-trips through JSON with the wire shape', () {
      final original = CachedTranscript(
        cursor: 12,
        hasMore: true,
        events: [event(10), event(11, type: 'assistant/message'), event(12)],
      );
      final decoded = CachedTranscript.fromJson(
        jsonDecode(jsonEncode(original.toJson('s1'))),
        sessionId: 's1',
      );
      expect(decoded, isNotNull);
      expect(decoded!.cursor, 12);
      expect(decoded.hasMore, isTrue);
      expect(decoded.events.map((e) => e.seq), [10, 11, 12]);
      expect(decoded.events[1].type, 'assistant/message');
    });

    test('rejects a cache written for another session or schema', () {
      final payload = CachedTranscript(cursor: 3, hasMore: false, events: [event(3)]).toJson('s1');
      expect(CachedTranscript.fromJson(payload, sessionId: 's2'), isNull);
      expect(CachedTranscript.fromJson({...payload, 'schema': 99}, sessionId: 's1'), isNull);
    });

    test('rejects an empty, non-monotonic or cursor-mismatched event list', () {
      expect(CachedTranscript.fromJson({'schema': 1, 'sessionId': 's', 'cursor': 1, 'events': []}, sessionId: 's'), isNull);
      expect(
        CachedTranscript.fromJson({
          'schema': 1,
          'sessionId': 's',
          'cursor': 5,
          'events': [event(5), event(4)],
        }, sessionId: 's'),
        isNull,
      );
      expect(
        CachedTranscript.fromJson({
          'schema': 1,
          'sessionId': 's',
          'cursor': 9,
          'events': [event(5)],
        }, sessionId: 's'),
        isNull,
      );
      expect(CachedTranscript.fromJson('nope', sessionId: 's'), isNull);
    });

    test('a cached transcript replays as an ordinary snapshot', () {
      final cached = CachedTranscript(cursor: 7, hasMore: true, events: [event(6), event(7)]);
      final snapshot = cached.snapshotOf('session-1');
      expect(snapshot.sessionId, 'session-1');
      expect(snapshot.cursor, 7);
      expect(snapshot.hasMore, isTrue);
      expect(snapshot.isResync, isFalse);
      expect(snapshot.events.length, 2);
      expect(snapshot.header.id, 'session-1');
      expect(snapshot.projections.values, isEmpty);
    });
  });

  group('TranscriptCache', () {
    test('writes and reads one session back', () async {
      final dir = tempDir();
      final cache = TranscriptCache(directory: () async => dir);
      await cache.write('s1', cursor: 4, hasMore: false, events: [event(2), event(3), event(4)]);
      final read = await cache.read('s1');
      expect(read, isNotNull);
      expect(read!.cursor, 4);
      expect(read.events.map((e) => e.seq), [2, 3, 4]);
      expect(await cache.read('missing'), isNull);
    });

    test('keeps only the newest maxEvents', () async {
      final dir = tempDir();
      final cache = TranscriptCache(directory: () async => dir, maxEvents: 3);
      await cache.write(
        's1',
        cursor: 10,
        hasMore: true,
        events: [for (var seq = 1; seq <= 10; seq++) event(seq)],
      );
      final read = await cache.read('s1');
      expect(read, isNotNull);
      expect(read!.events.map((e) => e.seq), [8, 9, 10]);
    });

    test('a session id that looks like a path stays inside the cache dir', () async {
      final dir = tempDir();
      final cache = TranscriptCache(directory: () async => dir);
      await cache.write('../escape', cursor: 1, hasMore: false, events: [event(1)]);
      final files = Directory('${dir.path}/transcripts').listSync().whereType<File>().toList();
      expect(files, hasLength(1));
      expect(files.single.path, isNot(contains('..')));
      expect(await cache.read('../escape'), isNotNull);
    });

    test('prunes the least recently written sessions', () async {
      final dir = tempDir();
      final cache = TranscriptCache(directory: () async => dir, maxSessions: 2);
      for (final id in ['a', 'b', 'c']) {
        await cache.write(id, cursor: 1, hasMore: false, events: [event(1)]);
        // Give each file a distinct mtime so the ordering is deterministic.
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final kept = Directory('${dir.path}/transcripts').listSync().whereType<File>();
      expect(kept, hasLength(2));
      expect(await cache.read('c'), isNotNull);
      expect(await cache.read('a'), isNull);
    });

    test('corrupt or unreadable files behave like a miss', () async {
      final dir = tempDir();
      final cache = TranscriptCache(directory: () async => dir);
      final transcripts = Directory('${dir.path}/transcripts')..createSync(recursive: true);
      File('${transcripts.path}/s1.json').writeAsStringSync('{not json');
      expect(await cache.read('s1'), isNull);
    });
  });
}
