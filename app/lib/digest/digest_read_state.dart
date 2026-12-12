// Which pushed items the person has opened, kept on this phone.
//
// 2026-12-11 the feed got a read/unread distinction: the page marks an item read
// when its reader opens, and draws the unread dot / the batch's unread count from
// this set. Only ids are stored — a few thousand strings — and the newest wins
// when the list is trimmed, so a phone used for years does not grow without bound.

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class DigestReadStore {
  const DigestReadStore();

  static const key = 'digest.read.ids';

  /// Ids marked in this process. A page can be rebuilt (tab switch, back from the
  /// reader) before the disk write lands; loading then must not resurrect the dot
  /// for something just read. Disk stays the source of truth across restarts.
  static final Set<String> _pending = {};

  /// Tests: forget this process's marks between cases.
  @visibleForTesting
  static void forgetPending() => _pending.clear();

  /// How many ids are kept. One batch is ~12 items, every 6 hours, so this is
  /// roughly a year of history; older reads are dropped oldest-first.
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
}
