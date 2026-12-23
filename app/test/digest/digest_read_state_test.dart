// 已读状态：精确条目的 id 列表（最新在后，超过上限从最旧的开始丢）之外，
// 还有「最后一版已完成的简报」和「已读水位线」。历史内容由水位线覆盖，
// 不再依赖 4000 个 id；界面行为在 digest_brief_page_test.dart 里。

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

  test('marking an item survives a new store instance', () async {
    const store = DigestReadStore();
    final afterFirst = await store.mark('a', const []);
    expect(afterFirst, ['a']);
    final afterSecond = await store.mark('b', afterFirst);
    expect(afterSecond, ['a', 'b']);
    expect(await const DigestReadStore().load(), ['a', 'b']);
  });

  test('marking the same item twice keeps one entry', () async {
    const store = DigestReadStore();
    final ids = await store.mark('a', const []);
    expect(await store.mark('a', ids), ['a']);
    expect(await const DigestReadStore().load(), ['a']);
  });

  test('the list is trimmed from the oldest end', () async {
    // 直接铺满，别真循环四千次 —— 每次 mark 都会重写整份列表。
    final full = [for (var i = 0; i < DigestReadStore.maxIds; i++) 'id-$i'];
    SharedPreferences.setMockInitialValues({DigestReadStore.key: full});
    const store = DigestReadStore();

    final ids = await store.mark('newest', await store.load());
    expect(ids.length, DigestReadStore.maxIds);
    expect(ids.first, 'id-1');
    expect(ids.last, 'newest');
    expect(await store.load(), ids);
  });

  test('a broken read behaves like no reads', () async {
    SharedPreferences.setMockInitialValues({'digest.read.ids': 'not a list'});
    expect(await const DigestReadStore().load(), isEmpty);
  });

  test('done summary and read watermark survive a new store instance', () async {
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

  test('the watermark covers older items and leaves newer ones unread', () {
    final through = DateTime.utc(2026, 12, 22, 10, 30);
    expect(digestReadByThrough('2026-12-22T10:00:00Z', through), isTrue);
    expect(digestReadByThrough('2026-12-22T11:00:00Z', through), isFalse);
    expect(digestReadByThrough('', through), isFalse, reason: 'no feedAt cannot be proven old');
    expect(digestReadByThrough('not-a-time', through), isFalse);
    expect(digestReadByThrough('2026-12-22T09:00:00Z', null), isFalse, reason: 'no watermark, no coverage');
  });
}
