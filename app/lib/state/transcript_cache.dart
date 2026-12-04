// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

/// 会话正文的本地缓存。
///
/// 为什么要有：打开一个会话时 App 从来不缓存正文 —— `chatProvider` 离开 60 秒
/// 就销毁，再进来必须等主机重新下发整份首屏快照（实测长会话 1–7 MB、2000+ 事件）。
/// 这里把上一次拿到的快照事件按会话落到本地：下次打开先画出来，真正的快照随后
/// 覆盖它。只存进过界面的会话，有条数与保存期上限，按最近使用淘汰。
///
/// 只放事件本身（seq / time / type / data），和 `session/page` 的线格式完全一致，
/// 因此解码走的就是同一个 [SessionLogEvent.fromJson]；任何解码失败都当作没有缓存。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

/// 一份可回放的会话快照。
class CachedTranscript {
  const CachedTranscript({required this.cursor, required this.hasMore, required this.events});

  /// 快照切到的最新序号（与 `SessionSnapshotEvent.cursor` 同义）。
  final int cursor;

  /// 这份快照之前还有更早的历史。
  final bool hasMore;
  final List<SessionLogEvent> events;

  static const schema = 1;

  Map<String, Object?> toJson(String sessionId) => {
    'schema': schema,
    'sessionId': sessionId,
    'savedAt': DateTime.now().millisecondsSinceEpoch,
    'cursor': cursor,
    'hasMore': hasMore,
    'events': [
      for (final event in events)
        {'seq': event.seq, 'time': event.time.millisecondsSinceEpoch, 'type': event.type, 'data': event.data},
    ],
  };

  /// 解析缓存文件；结构不对、事件为空或序号不单调都返回 null。
  static CachedTranscript? fromJson(Object? json, {required String sessionId}) {
    if (json is! Map) return null;
    if (json['schema'] != schema) return null;
    if (json['sessionId'] != sessionId) return null;
    final cursor = json['cursor'];
    if (cursor is! int) return null;
    final raw = json['events'];
    if (raw is! List || raw.isEmpty) return null;
    final events = <SessionLogEvent>[];
    var last = -1;
    for (final entry in raw) {
      if (entry is! Map) return null;
      final event = SessionLogEvent.fromJson(entry);
      if (event.seq <= last) return null;
      last = event.seq;
      events.add(event);
    }
    if (events.last.seq != cursor) return null;
    return CachedTranscript(cursor: cursor, hasMore: json['hasMore'] == true, events: events);
  }

  /// 回放成一份普通快照（`header`/`projections` 留空：它们只影响标题与收件箱，
  /// 真正的快照马上就到）。
  SessionSnapshotEvent snapshotOf(String sessionId) => SessionSnapshotEvent(
    sessionId: sessionId,
    header: SessionHeader.fromJson({'id': sessionId}),
    cursor: cursor,
    events: events,
    hasMore: hasMore,
    projections: SessionProjections.empty,
    assistantRevision: null,
  );
}

/// 按会话存在 `<support>/transcripts/<sessionId>.json`。
class TranscriptCache {
  TranscriptCache({
    required Future<Directory> Function() directory,
    this.maxBytes = 512 * 1024,
    this.maxEvents = 400,
    this.maxSessions = 12,
  }) : _directory = directory;

  final Future<Directory> Function() _directory;

  /// 一个会话最多留多少字节（从最新往前留）。
  ///
  /// 为什么按字节而不是条数：一条事件的大小差 100 倍（一个工具结果是
  /// 几百字节，一轮长回答是几 KB），按条数限流等于对长会话没有上限。
  final int maxBytes;

  /// 条数兜底（字节没到但条数过多时也停），给解码留一个确定的上界。
  final int maxEvents;

  /// 最多留几个会话，超了删最久没写的。
  final int maxSessions;

  Directory? _dir;

  Future<Directory> _dirOf() async {
    final cached = _dir;
    if (cached != null) return cached;
    final base = await _directory();
    final dir = Directory('${base.path}/transcripts');
    await dir.create(recursive: true);
    return _dir = dir;
  }

  File _fileOf(Directory dir, String sessionId) =>
      File('${dir.path}/${_fileNameOf(sessionId)}.json');

  /// 会话 id 可能带路径分隔符（子 agent 的 `parent/child`），也可能是 `..`：
  /// 只留字母数字与 `-_`，压成一个安全的路径分量。
  static String _fileNameOf(String sessionId) {
    final safe = sessionId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final trimmed = safe.replaceFirst(RegExp(r'^_+'), '');
    final name = trimmed.isEmpty ? 'session' : trimmed;
    return name.length <= 120 ? name : name.substring(name.length - 120);
  }

  /// 一条事件落盘后大概多大（字节）：够用来做预算，不做逐条编码。
  ///
  /// 只数 `data` 的条目数与键名长度，对工具输出那种几百 KB 的值会低估，
  /// 但预算本来就是「大致这么多」，写盘前还有一次 `maxEvents` 兜底。
  static int _estimateBytes(SessionLogEvent event) {
    var size = 48 + event.type.length;
    for (final entry in event.data.entries) {
      size += entry.key.length + 8;
      final value = entry.value;
      size += value is String ? value.length : 24;
    }
    return size;
  }

  Future<CachedTranscript?> read(String sessionId) async {
    try {
      final file = _fileOf(await _dirOf(), sessionId);
      if (!await file.exists()) return null;
      final text = await file.readAsString();
      if (text.length > 16 * 1024 * 1024) return null;
      // jsonDecode 是同步的：几百 KB 会让主 isolate 掉一帧，而这正好发生在
      // 「点开会话」那一瞬间。解码放到后台 isolate，主 isolate 只做事件对象化。
      final decoded = await Isolate.run(() => jsonDecode(text));
      return CachedTranscript.fromJson(decoded, sessionId: sessionId);
    } on Object {
      // 缓存永远是尽力而为：坏文件、无权限、无存储都当作没有缓存。
      return null;
    }
  }

  Future<void> write(
    String sessionId, {
    required int cursor,
    required bool hasMore,
    required Iterable<SessionLogEvent> events,
  }) async {
    try {
      final list = events.where((event) => event.seq >= 0).toList(growable: false);
      if (list.isEmpty) return;
      // 从最新往前收，凑够 maxBytes / maxEvents 就停：留下的永远是最新一段。
      //
      // 先用「类型 + data 的键值条数」估个大小，只有真要留下的才编码一次 ——
      // 这里是离开会话时的同步代码（切会话会触发），不能对 2000 条事件逐条
      // `jsonEncode`。
      final kept = <SessionLogEvent>[];
      var bytes = 0;
      for (var index = list.length - 1; index >= 0; index--) {
        final event = list[index];
        final size = _estimateBytes(event);
        if (kept.isNotEmpty && (bytes + size > maxBytes || kept.length >= maxEvents)) break;
        kept.add(event);
        bytes += size;
      }
      final ordered = kept.reversed.toList(growable: false);
      final payload = CachedTranscript(cursor: cursor, hasMore: hasMore, events: ordered);
      final file = _fileOf(await _dirOf(), sessionId);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(payload.toJson(sessionId)), flush: true);
      await tmp.rename(file.path);
      await _prune(file);
    } on Object {
      // 写失败只影响下次首屏是否命中，不该影响会话本身。
    }
  }

  /// 删掉超出 [maxSessions] 的最旧缓存文件。
  Future<void> _prune(File keep) async {
    final dir = await _dirOf();
    final entries = <({File file, DateTime at})>[];
    await for (final entry in dir.list()) {
      if (entry is! File || !entry.path.endsWith('.json')) continue;
      try {
        entries.add((file: entry, at: (await entry.stat()).modified));
      } on Object {
        continue;
      }
    }
    if (entries.length <= maxSessions) return;
    entries.sort((a, b) => b.at.compareTo(a.at));
    for (final stale in entries.skip(maxSessions)) {
      if (stale.file.path == keep.path) continue;
      try {
        await stale.file.delete();
      } on Object {
        continue;
      }
    }
  }

  Future<void> clear(String sessionId) async {
    try {
      final file = _fileOf(await _dirOf(), sessionId);
      if (await file.exists()) await file.delete();
    } on Object {
      // 同上：清缓存失败不是错误。
    }
  }
}

/// 缓存目录默认在应用支持目录下；测试里覆盖这个 provider 用临时目录。
final transcriptCacheProvider = Provider<TranscriptCache>(
  (ref) => TranscriptCache(directory: getApplicationSupportDirectory),
);
