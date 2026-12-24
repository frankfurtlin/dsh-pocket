// 已读状态：一份旧的单列表 + 每条一个 key，精确记录每次手动点开和「今天看完了」。
// 不再靠自动水位线覆盖历史，也不会在最旧 4000 个 id 后把旧内容重新变未读。
// 界面行为在 digest_brief_page_test.dart 和 digest_feed_test.dart 里。

import 'package:dsh_app/digest/digest_read_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DigestReadStore.forgetPending();
  });

  test('an empty store loads as no reads', () async {
    expect(await const DigestReadStore().load(), isEmpty);
  });

  test('marking items survives a new store instance', () async {
    const store = DigestReadStore();
    await store.addAll(['a']);
    await store.addAll(['b']);
    expect(await const DigestReadStore().load(), containsAll(['a', 'b']));
  });

  test('marking the same item twice keeps one entry', () async {
    const store = DigestReadStore();
    await store.addAll(['a']);
    await store.addAll(['a']);
    expect((await const DigestReadStore().load()).where((id) => id == 'a').length, 1);
  });

  test('legacy ids and per-item markers are read together', () async {
    SharedPreferences.setMockInitialValues({
      DigestReadStore.key: ['legacy'],
      '${DigestReadStore.itemPrefix}a': true,
      '${DigestReadStore.itemPrefix}b': true,
    });
    final ids = await const DigestReadStore().load();
    expect(ids, containsAll(['legacy', 'a', 'b']));
  });

  test('old reads are no longer trimmed at the legacy 4000 cap', () async {
    final many = [for (var i = 0; i < 5000; i++) 'old-$i'];
    SharedPreferences.setMockInitialValues({DigestReadStore.key: many});
    const store = DigestReadStore();
    await store.addAll(['newest']);
    final ids = await store.load();
    expect(ids.length, 5001);
    expect(ids, containsAll(['old-0', 'old-4999', 'newest']));
  });

  test('removeAll takes ids out of the in-memory marks and the disk markers', () async {
    const store = DigestReadStore();
    await store.addAll(['a', 'b']);
    await store.removeAll(['a']);
    expect(await const DigestReadStore().load(), ['b']);
  });

  test('unread overrides persist separately and can be removed again', () async {
    const store = DigestReadStore();
    await store.addAll(['a']);
    await store.addUnread(['a']);
    expect(await const DigestReadStore().loadUnread(), ['a']);
    expect(await const DigestReadStore().load(), ['a'], reason: '读取集合本身不改，页面先用 unread 覆盖');

    await store.removeAll(['a']);
    expect(await const DigestReadStore().load(), isEmpty);
    expect(await const DigestReadStore().loadUnread(), ['a']);

    await store.removeUnread(['a']);
    expect(await const DigestReadStore().loadUnread(), isEmpty);
  });

  test('a broken legacy read behaves like no legacy reads', () async {
    SharedPreferences.setMockInitialValues({'digest.read.ids': 'not a list'});
    expect(await const DigestReadStore().load(), isEmpty);
  });

  test('done summary and legacy read watermark survive a new store instance', () async {
    const store = DigestReadStore();
    final through = DateTime.utc(2026, 12, 22, 10, 30);
    await store.saveDoneSummary('20261222-08');
    await store.saveThrough(through);

    expect(await const DigestReadStore().loadDoneSummary(), '20261222-08');
    expect(await const DigestReadStore().loadThrough(), through);

    await store.saveDoneSummary(null);
    await store.saveThrough(null);
    expect(await const DigestReadStore().loadDoneSummary(), isNull);
    expect(await const DigestReadStore().loadThrough(), isNull);
  });

  test('a corrupt done summary or watermark reads as absent', () async {
    SharedPreferences.setMockInitialValues({DigestReadStore.doneKey: '   ', DigestReadStore.throughKey: 'not-a-time'});
    expect(await const DigestReadStore().loadDoneSummary(), isNull);
    expect(await const DigestReadStore().loadThrough(), isNull);
  });

  test('the legacy watermark covers older items and leaves newer ones unread', () {
    final through = DateTime.utc(2026, 12, 22, 10, 30);
    expect(digestReadByThrough('2026-12-22T10:00:00Z', through), isTrue);
    expect(digestReadByThrough('2026-12-22T11:00:00Z', through), isFalse);
    expect(digestReadByThrough('', through), isFalse, reason: 'no feedAt cannot be proven old');
    expect(digestReadByThrough('not-a-time', through), isFalse);
    expect(digestReadByThrough('2026-12-22T09:00:00Z', null), isFalse, reason: 'no watermark, no coverage');
  });
}
