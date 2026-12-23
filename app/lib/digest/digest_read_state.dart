// Read state for 消息, kept on this phone.
//
// 2026-12-11 the feed got a read/unread distinction: a card is marked when its
// reader opens. 2026-12-22 (每日简报收件箱) that exact-id set only backs the current
// brief and newer P0 items; the rest of the history is covered by a read
// watermark, so old items no longer turn unread again once the four-thousand-id
// list is trimmed. The watermark and the completed brief id live in their own
// SharedPreferences entries.

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class DigestReadStore {
  const DigestReadStore();

  static const key = 'digest.read.ids';

  /// 最新一份已经按下「今天看完了」的简报版本号（`20261222-18`）。
  static const doneKey = 'digest.read.summary';

  /// 已读水位线（ISO 8601，UTC）。早于它的条目不参与未读；存档和搜索按它
  /// 判断，不再依赖 4000 个 id 记住多年历史。
  static const throughKey = 'digest.read.through';

  /// Ids marked in this process. A page can be rebuilt (tab switch, back from the
  /// reader) before the disk write lands; loading then must not resurrect the dot
  /// for something just read. Disk stays the source of truth across restarts.
  static final Set<String> _pending = {};

  /// Tests: forget this process's marks between cases.
  @visibleForTesting
  static void forgetPending() => _pending.clear();

  /// How many exact ids are kept for items newer than the watermark. Older
  /// history is read by [throughKey], so trimming the oldest ids no longer
  /// resurrects it as unread. Only brief/P0 exceptions stay in this list.
  static const maxIds = 4000;

  /// The ids read so far, oldest first.
  Future<List<String>> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getStringList(key) ?? const <String>[];
      if (_pending.isEmpty) return stored;
      return <String>{...stored, ..._pending}.toList();
    } catch (_) {
      return const [];
    }
  }

  /// Marks [id]. Returns the new list (oldest first), even if the write failed —
  /// the in-memory page keeps working, only a restart would forget it.
  Future<List<String>> mark(String id, Iterable<String> current) async {
    _pending.add(id);
    final ids = [...current];
    if (!ids.contains(id)) ids.add(id);
    final trimmed = ids.length > maxIds ? ids.sublist(ids.length - maxIds) : ids;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(key, trimmed);
    } catch (_) {
      // Unsaved: the item is unread again after a restart, which is the safe side.
    }
    return trimmed;
  }

  /// 已经按下「今天看完了」的那一份简报；没有就是 null。
  Future<String?> loadDoneSummary() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final done = (prefs.getString(doneKey) ?? '').trim();
      return done.isEmpty ? null : done;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveDoneSummary(String? id) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (id == null || id.isEmpty) {
        await prefs.remove(doneKey);
      } else {
        await prefs.setString(doneKey, id);
      }
    } catch (_) {
      // The page keeps working in memory; a restart may ask again.
    }
  }

  /// 已读水位线；坏字符串当作没有。
  Future<DateTime?> loadThrough() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = (prefs.getString(throughKey) ?? '').trim();
      return raw.isEmpty ? null : DateTime.tryParse(raw);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveThrough(DateTime? through) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (through == null) {
        await prefs.remove(throughKey);
      } else {
        await prefs.setString(throughKey, through.toUtc().toIso8601String());
      }
    } catch (_) {
      // Same as above: best effort.
    }
  }
}

/// 早于水位线的条目算已经归档/读过。没有 `feedAt` 的旧条目不自动算。
bool digestReadByThrough(String feedAt, DateTime? through) {
  if (through == null) return false;
  final at = DateTime.tryParse(feedAt);
  return at != null && !at.isAfter(through);
}
