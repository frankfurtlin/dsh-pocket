// 离线 outbox：按 host+session 分开存，能清掉，坏数据当没有。

import 'package:dsh_app/state/chat_outbox.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const outbox = ChatOutbox();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('round-trips prompts per host and session', () async {
    final now = DateTime(2026, 12, 15, 13, 0);
    await outbox.save('host-a', 's1', [
      OutboxPrompt(requestId: 'r1', text: 'hello', time: now),
      OutboxPrompt(requestId: 'r2', text: 'world', time: now),
    ]);
    await outbox.save('host-b', 's2', [
      OutboxPrompt(requestId: 'r3', text: 'other', time: now),
    ]);

    final a = await outbox.load('host-a', 's1');
    expect(a.map((p) => p.requestId), ['r1', 'r2']);
    expect(a.first.text, 'hello');
    final b = await outbox.load('host-b', 's2');
    expect(b.single.requestId, 'r3');
    expect(await outbox.load('host-a', 's2'), isEmpty);
  });

  test('saving an empty list clears only that session', () async {
    final now = DateTime.now();
    await outbox.save('h', 's1', [OutboxPrompt(requestId: 'r1', text: 'x', time: now)]);
    await outbox.save('h', 's2', [OutboxPrompt(requestId: 'r2', text: 'y', time: now)]);
    await outbox.save('h', 's1', const []);
    expect(await outbox.load('h', 's1'), isEmpty);
    expect((await outbox.load('h', 's2')).single.requestId, 'r2');
  });

  test('bad JSON behaves like an empty outbox', () async {
    SharedPreferences.setMockInitialValues({ChatOutbox.key: 'not json'});
    expect(await outbox.load('h', 's'), isEmpty);
  });
}
