// 打开会话时，第一屏只带最新 50 条；如果长回合把上一句用户提问截在窗口外，
// 要自动往前补页，直到读到最后一条人工提问。大快照的头部也必须补回。

import 'dart:async';
import 'dart:io';

import 'package:dsh_app/diagnostics/resource_probe.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/transcript_cache.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Host extends ActiveHostController {
  @override
  HostRef build() => const HostRef.web('h');
}

class _NoopCarrier extends DshCarrier {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeClient extends DshClient {
  _FakeClient() : super.withCarrier(_NoopCarrier());

  final streams = <StreamController<DshEvent>>[];
  final historyCalls = <int?>[];
  final pages = <HistoryPage>[];

  @override
  Stream<DshEvent> watch(String sessionId, {WatchOptions options = const WatchOptions()}) {
    final stream = StreamController<DshEvent>.broadcast();
    streams.add(stream);
    return stream.stream;
  }

  @override
  Future<HistoryPage> history(
    String sessionId, {
    required int throughSeq,
    int? beforeSeq,
    int? maxMessages,
    TurnWindow? turnWindow,
  }) async {
    historyCalls.add(beforeSeq);
    if (pages.isEmpty) return const HistoryPage([], false);
    return pages.removeAt(0);
  }

  Future<void> closeStreams() async {
    for (final stream in streams) {
      await stream.close();
    }
  }
}

SessionLogEvent _title(int seq) => SessionLogEvent.fromJson({
  'seq': seq,
  'time': 1000 + seq,
  'type': 'session/title',
  'data': {'title': '标题 $seq'},
});

SessionLogEvent _user(int seq, String text) => SessionLogEvent.fromJson({
  'seq': seq,
  'time': 1000 + seq,
  'type': 'user/message',
  'data': {
    'id': 'm$seq',
    'role': 'user',
    'content': [
      {'type': 'text', 'text': text},
    ],
    'source': {'kind': 'user', 'rpcId': 'r$seq'},
  },
});

SessionSnapshotEvent _snapshot(List<SessionLogEvent> events, {required bool hasMore}) => SessionSnapshotEvent(
  sessionId: 's',
  header: SessionHeader.fromJson({'id': 's', 'version': 4, 'createdAt': 1000}),
  cursor: events.isEmpty ? -1 : events.last.seq,
  events: events,
  hasMore: hasMore,
  projections: SessionProjections.empty,
  assistantRevision: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(_FakeClient, ProviderContainer)> harness(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('dsh-chat-prompt-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final client = _FakeClient();
    addTearDown(client.closeStreams);
    final container = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Host.new),
        activeConnectionProvider.overrideWithValue(
          AsyncData<HostConnection?>(HostConnection(client: client, kind: HostKind.web, hostId: 'h')),
        ),
        transcriptCacheProvider.overrideWithValue(TranscriptCache(directory: () async => dir)),
        resourceProbeProvider.overrideWithValue(ResourceProbe(read: () async => null)),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(chatProvider('s'), (_, _) {});
    addTearDown(sub.close);
    await tester.pump();
    expect(client.streams, hasLength(1));
    return (client, container);
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.pump();
    }
  }

  testWidgets('第一屏截断时自动补页到上一句用户提问', (tester) async {
    final (client, container) = await harness(tester);
    client.pages.addAll([
      HistoryPage([for (var seq = 51; seq <= 100; seq++) _title(seq)], true),
      HistoryPage([_user(1, '上一次的问题'), for (var seq = 2; seq <= 50; seq++) _title(seq)], false),
    ]);

    client.streams.single.add(_snapshot([for (var seq = 101; seq <= 150; seq++) _title(seq)], hasMore: true));
    await settle(tester);

    expect(client.historyCalls, [101, 51]);
    final state = container.read(chatProvider('s'));
    expect(state.items.whereType<UserChatItem>().map((item) => item.text), contains('上一次的问题'));
    expect(state.hasMoreHistory, isFalse);
    expect(state.loadingOlder, isFalse);
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('第一屏已包含上次提问时不多读历史', (tester) async {
    final (client, container) = await harness(tester);

    client.streams.single.add(_snapshot([_user(1, '已经在窗口里'), _title(2)], hasMore: true));
    await settle(tester);

    expect(client.historyCalls, isEmpty);
    final state = container.read(chatProvider('s'));
    expect(state.items.whereType<UserChatItem>().map((item) => item.text), contains('已经在窗口里'));
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('超过首屏阈值的大快照会补回被先省略的旧半段', (tester) async {
    final (client, container) = await harness(tester);
    final events = [_user(1, '大快照里的旧问题'), for (var seq = 2; seq <= 450; seq++) _title(seq)];

    client.streams.single.add(_snapshot(events, hasMore: false));
    await settle(tester);

    expect(client.historyCalls, isEmpty, reason: '完整快照不该再向 Host 补页');
    final state = container.read(chatProvider('s'));
    expect(state.items.whereType<UserChatItem>().map((item) => item.text), contains('大快照里的旧问题'));
    await tester.pump(const Duration(milliseconds: 500));
  });
}
