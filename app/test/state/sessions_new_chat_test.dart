// 新建对话出现在侧边栏的时点：Host 的 api-session/added 只带一条 blank 行，
// 真正开始第一轮后，列表必须跟上 session/activity，不能等下一次全量刷新。

import 'dart:async';
import 'dart:io';

import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/read_list_identity.dart';
import 'package:dsh_app/state/session_row_snapshot.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Host extends ActiveHostController {
  @override
  HostRef build() => const HostRef.ssh('h');
}

class _NoopCarrier extends DshCarrier {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeClient extends DshClient {
  _FakeClient(this.rows) : super.withCarrier(_NoopCarrier());

  final List<SessionSummary> rows;
  final StreamController<HostEvent> events = StreamController<HostEvent>.broadcast(sync: true);
  Completer<void>? firstListGate;
  int listCalls = 0;

  @override
  Stream<HostEvent> get hostEvents => events.stream;

  @override
  Stream<WorkspaceUpdate> watchWorkspaces() => const Stream<WorkspaceUpdate>.empty();

  @override
  Future<List<SessionSummary>> listSessions({Duration? timeout}) async {
    listCalls += 1;
    final snapshot = List<SessionSummary>.of(rows);
    if (listCalls == 1) await firstListGate?.future;
    return snapshot;
  }

  @override
  Future<SessionProjections?> projections(String sessionId) async => null;
}

SessionSummary _summary(String id, {bool blank = false, double minutesAgo = 0}) => SessionSummary(
  sessionId: id,
  updatedAt: DateTime.now().subtract(Duration(minutes: minutesAgo.round())),
  running: false,
  blank: blank,
  agentAvailable: false,
  cwd: '/root/workspace',
  projections: const SessionProjections(1, {}),
  projectionsKind: 'sequenced',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a new blank conversation appears once its first user message lands', () async {
    SharedPreferences.setMockInitialValues({});
    final existing = _summary('old');
    final created = _summary('new', blank: true);
    final client = _FakeClient([existing]);
    final connection = HostConnection(client: client, kind: HostKind.ssh, hostId: 'h');
    final directory = Directory.systemTemp.createTempSync('dsh-sessions-new-chat-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final container = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Host.new),
        readListLiveConnectionProvider.overrideWithValue(connection),
        readListIdentityProvider.overrideWithValue(null),
        sessionRowSnapshotProvider.overrideWithValue(SessionRowSnapshot(directory: () async => directory)),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(client.events.close);

    await container.read(sessionsProvider.future);
    expect(container.read(sessionsProvider).value!.map((s) => s.sessionId), ['old']);

    client.events.add(SessionAddedEvent(created));
    expect(container.read(sessionsProvider).value!.map((s) => s.sessionId), ['old'], reason: 'blank 行不显示');

    client.events.add(SessionActivityEvent('new', created.updatedAt.add(const Duration(seconds: 1))));
    expect(
      container.read(sessionsProvider).value!.map((s) => s.sessionId),
      contains('new'),
      reason: '第一条用户消息后，侧边栏应立刻出现新对话',
    );
  });

  test('an event that lands during the first list read schedules one more full read', () async {
    SharedPreferences.setMockInitialValues({});
    final existing = _summary('old');
    final created = _summary('new', blank: true);
    final client = _FakeClient([existing])..firstListGate = Completer<void>();
    final connection = HostConnection(client: client, kind: HostKind.ssh, hostId: 'h');
    final directory = Directory.systemTemp.createTempSync('dsh-sessions-first-read-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final container = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Host.new),
        readListLiveConnectionProvider.overrideWithValue(connection),
        readListIdentityProvider.overrideWithValue(null),
        sessionRowSnapshotProvider.overrideWithValue(SessionRowSnapshot(directory: () async => directory)),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(client.events.close);

    final first = container.read(sessionsProvider.future);
    for (var i = 0; i < 100 && client.listCalls == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(client.listCalls, 1, reason: '首个全量读取正在等待 Host');
    client.events.add(SessionAddedEvent(created));
    client.events.add(SessionActivityEvent('new', created.updatedAt.add(const Duration(seconds: 1))));
    client.rows.add(_summary('new'));
    client.firstListGate!.complete();
    await first;
    expect(container.read(sessionsProvider).value!.map((s) => s.sessionId), ['old']);

    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(client.listCalls, 2, reason: '首读期间的事件不能被 20 秒节流吞掉');
    expect(container.read(sessionsProvider).value!.map((s) => s.sessionId), contains('new'));
  });
}
