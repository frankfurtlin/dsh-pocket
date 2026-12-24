// Read state for 消息, kept on this phone.
//
// 2026-12-11 the feed got a read/unread distinction: a card is marked when its
// reader opens. 2026-12-23 (date-grouped messages) only an explicit open or
// "今天看完了" marks an item read; loading, generating or archiving never does.
// 2026-12-24 explicit "取消已读" overrides live in digest.unread.item.<id> and
// take precedence over read markers, the done brief and the legacy watermark.
// Each read id now has its own preference key (plus the old single list), so
// opening one card neither rewrites nor trims the others. The legacy read
// watermark is still consulted for history that was already auto-read before
// that change, but nothing writes it anymore; the completed brief id lives
// beside it.

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class DigestReadStore {
  const DigestReadStore();

  /// Legacy single list (still read; no longer appended to).
  static const key = 'digest.read.ids';

  /// One key per exact id: `digest.read.item.<id>` = true. Individual writes
  /// never overwrite another card's read marker and there is no length cap.
  static const itemPrefix = 'digest.read.item.';

  /// Explicit "取消已读" override for an item that would otherwise be read by
  /// 「今天看完了」 or the legacy watermark: `digest.unread.item.<id>` = true.
  static const unreadPrefix = 'digest.unread.item.';

  /// 最新一份已经按下「今天看完了」的简报版本号（`20261222-18`）。
  static const doneKey = 'digest.read.summary';

  /// Legacy read watermark (ISO 8601, UTC). It covers history auto-archived by
  /// versions before 1.7.41; the page no longer moves it. 早于它的条目不参与未读。
  static const throughKey = 'digest.read.through';

  /// Ids marked in this process. A page can be rebuilt (tab switch, back from the
  /// reader) before the disk write lands; loading then must not resurrect the dot
  /// for something just read. Disk stays the source of truth across restarts.
  static final Set<String> _pending = {};

  /// Explicit unread overrides in this process, for the same in-flight reason.
  static final Set<String> _pendingUnread = {};

  /// Tests: forget this process's marks between cases.
  @visibleForTesting
  static void forgetPending() {
    _pending.clear();
    _pendingUnread.clear();
  }

  /// The ids read so far (legacy list + per-id keys + in-process marks).
  Future<List<String>> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ids = <String>{};
      try {
        ids.addAll(prefs.getStringList(key) ?? const <String>[]);
      } catch (_) {
        // A corrupt legacy list must not hide the per-item markers.
      }
      final keys = prefs.getKeys().where((name) => name.startsWith(itemPrefix)).toList()..sort();
      for (final name in keys) {
        final id = name.substring(itemPrefix.length);
        if (id.isNotEmpty) ids.add(id);
      }
      ids.addAll(_pending);
      return ids.toList();
    } catch (_) {
      return const [];
    }
  }

  /// Marks [ids] read with one key each. Best effort: the in-memory page keeps
  /// working if a write fails, only a restart would forget it.
  Future<void> addAll(Iterable<String> ids) async {
    final incoming = {
      for (final id in ids)
        if (id.isNotEmpty) id,
    };
    if (incoming.isEmpty) return;
    _pending.addAll(incoming);
    try {
      final prefs = await SharedPreferences.getInstance();
      await Future.wait([for (final id in incoming) prefs.setBool('$itemPrefix$id', true)]);
    } catch (_) {
      // Unsaved: a restart would forget it, which is the safe side.
    }
  }

  /// Ids explicitly marked unread with 「取消已读」.
  Future<List<String>> loadUnread() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ids = <String>{
        for (final name in prefs.getKeys())
          if (name.startsWith(unreadPrefix) && name.length > unreadPrefix.length) name.substring(unreadPrefix.length),
      }..addAll(_pendingUnread);
      return ids.toList();
    } catch (_) {
      return const [];
    }
  }

  /// Marks [ids] explicitly unread: overrides 「今天看完了」 / old watermark.
  Future<void> addUnread(Iterable<String> ids) async {
    final incoming = {
      for (final id in ids)
        if (id.isNotEmpty) id,
    };
    if (incoming.isEmpty) return;
    _pendingUnread.addAll(incoming);
    try {
      final prefs = await SharedPreferences.getInstance();
      await Future.wait([for (final id in incoming) prefs.setBool('$unreadPrefix$id', true)]);
    } catch (_) {
      // Best effort like the read markers.
    }
  }

  /// Clears unread overrides (marking read again / 「今天看完了」).
  Future<void> removeUnread(Iterable<String> ids) async {
    final outgoing = {
      for (final id in ids)
        if (id.isNotEmpty) id,
    };
    if (outgoing.isEmpty) return;
    _pendingUnread.removeAll(outgoing);
    try {
      final prefs = await SharedPreferences.getInstance();
      await Future.wait([for (final id in outgoing) prefs.remove('$unreadPrefix$id')]);
    } catch (_) {
      // Best effort.
    }
  }

  /// Removes [ids] again (used by «今天看完了» undo); best effort.
  Future<void> removeAll(Iterable<String> ids) async {
    final outgoing = {
      for (final id in ids)
        if (id.isNotEmpty) id,
    };
    if (outgoing.isEmpty) return;
    _pending.removeAll(outgoing);
    try {
      final prefs = await SharedPreferences.getInstance();
      await Future.wait([for (final id in outgoing) prefs.remove('$itemPrefix$id')]);
    } catch (_) {
      // Best effort.
    }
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

  /// Legacy read watermark; bad strings count as no watermark.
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

/// 早于旧水位线的条目算已经归档/读过。没有 `feedAt` 的旧条目不自动算。
bool digestReadByThrough(String feedAt, DateTime? through) {
  if (through == null) return false;
  final at = DateTime.tryParse(feedAt);
  return at != null && !at.isAfter(through);
}
