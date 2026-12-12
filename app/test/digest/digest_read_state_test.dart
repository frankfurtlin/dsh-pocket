// 已读列表：只存条目 id，最新在后，超过上限从最旧的开始丢。
//
// 消息页的未读圆点和批次未读数都读它；这里只测「存得住、读得回、会截断」，
// 界面行为在 digest_feed_test.dart 里。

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
}
