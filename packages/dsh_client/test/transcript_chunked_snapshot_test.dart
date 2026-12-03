// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

// 大快照的「先画最新、再把旧的补到前面」必须与一次性应用整份快照等价。
// 这是 ChatController._applyFollowEvent 拆分窗口的契约测试（客户端侧，不碰 UI）。
//
// 事件来自抓包 fixture：`follow_reply_ok.jsonl` 的第一帧是快照，后面 23 帧是
// 同一会话的增量事件 —— 把两者接起来，就是「同一时刻的完整快照」。

import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

import 'support/fixtures.dart';

/// 一份完整快照：fixture 的打开快照 + 随后的增量事件。
SessionSnapshotEvent completeSnapshot(String fixture) {
  final frames = loadJsonl(fixture).map((v) => parseFollowFrame('s', v)).toList();
  final opening = frames.first as SessionSnapshotEvent;
  final events = <SessionLogEvent>[
    ...opening.events,
    ...frames.skip(1).whereType<SessionLogEvent>(),
  ]..sort((a, b) => a.seq.compareTo(b.seq));
  return opening.withEvents(events);
}

void main() {
  final snapshot = completeSnapshot('follow_reply_ok.jsonl');
  final events = snapshot.events;

  test('the fixture really is a multi-event snapshot', () {
    expect(events.length, greaterThan(6));
    expect(events.first.seq, lessThan(events.last.seq));
  });

  test('applying the tail then prepending the head equals applying the snapshot', () {
    final whole = ChatTranscript()..apply(snapshot);

    final split = events.length - 3;
    final chunked = ChatTranscript()..apply(snapshot.withEvents(events.sublist(split)));
    final tailItems = chunked.items.length;
    chunked.prependHistory(HistoryPage(events.sublist(0, split), snapshot.hasMore));

    expect(tailItems, lessThan(whole.items.length), reason: 'the tail alone is a partial view');
    expect(chunked.cursor, whole.cursor);
    expect(chunked.hasMoreHistory, whole.hasMoreHistory);
    expect(chunked.running, whole.running);
    expect(chunked.items.map((i) => i.runtimeType), whole.items.map((i) => i.runtimeType));
    expect(
      chunked.items.whereType<UserChatItem>().map((i) => i.text),
      whole.items.whereType<UserChatItem>().map((i) => i.text),
    );
    expect(
      chunked.items.whereType<AssistantChatItem>().map((i) => i.text),
      whole.items.whereType<AssistantChatItem>().map((i) => i.text),
    );
    expect(chunked.title, whole.title);
  });

  test('several chunks in newest-first order rebuild the same transcript', () {
    final whole = ChatTranscript()..apply(snapshot);
    // Newest 2 events in the first paint, then the rest in chunks of 3.
    final chunked = ChatTranscript()..apply(snapshot.withEvents(events.sublist(events.length - 2)));
    var end = events.length - 2;
    while (end > 0) {
      final start = end - 3 < 0 ? 0 : end - 3;
      chunked.prependHistory(HistoryPage(events.sublist(start, end), start == 0 && snapshot.hasMore));
      end = start;
    }
    expect(chunked.oldestSeq, whole.oldestSeq);
    expect(chunked.newestSeq, whole.newestSeq);
    expect(chunked.items.length, whole.items.length);
    expect(chunked.items.map((i) => i.runtimeType), whole.items.map((i) => i.runtimeType));
  });

  test('a single-event tail still converges to the whole snapshot', () {
    final whole = ChatTranscript()..apply(snapshot);
    final chunked = ChatTranscript()..apply(snapshot.withEvents(events.sublist(events.length - 1)));
    chunked.prependHistory(HistoryPage(events.sublist(0, events.length - 1), snapshot.hasMore));
    expect(chunked.items.length, whole.items.length);
    expect(chunked.cursor, whole.cursor);
  });
}
