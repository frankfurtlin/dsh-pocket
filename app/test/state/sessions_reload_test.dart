// 拉抽屉触发的重读如果在返回前被新的 build 取代，不能把「更新中」的
// refresh 标记永久留在 read-list cache 里。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/diagnostics/perf_trace.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/read_list_cache.dart';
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
  final events = StreamController<HostEvent>.broadcast(sync: true);
  Completer<void>? gate;
  bool failNext = false;
  int transportFailures = 0;
  int listCalls = 0;
  int activeListCalls = 0;
  int maxActiveListCalls = 0;

  @override
  Stream<HostEvent> get hostEvents => events.stream;

  @override
  Stream<WorkspaceUpdate> watchWorkspaces() => const Stream<WorkspaceUpdate>.empty();

  @override
  Future<List<SessionSummary>> listSessions({Duration? timeout}) async {
    listCalls++;
    activeListCalls++;
    if (activeListCalls > maxActiveListCalls) maxActiveListCalls = activeListCalls;
    try {
      final gate = this.gate;
      if (gate != null) {
        this.gate = null;
        await gate.future;
      }
      if (transportFailures > 0) {
        transportFailures--;
        throw const DshTransportException('session/list: background HTTP read timed out');
      }
      if (failNext) {
        failNext = false;
        throw StateError('list failed');
      }
      return List<SessionSummary>.of(rows);
    } finally {
      activeListCalls--;
    }
  }
}

class _TestLive extends Notifier<HostConnection?> {
  @override
  HostConnection? build() => null;

  void set(HostConnection? value) => state = value;
}

final _testLiveProvider = NotifierProvider<_TestLive, HostConnection?>(_TestLive.new);
final _testIdentity = ReadListIdentity('test-identity');

SessionSummary _summary(String id) => SessionSummary(
  sessionId: id,
  updatedAt: DateTime.now(),
  running: false,
  blank: false,
  agentAvailable: false,
  cwd: '/root/workspace',
  projections: const SessionProjections(1, {}),
  projectionsKind: 'sequenced',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('被新 build 取代的 reload 不留下「更新中」', () async {
    SharedPreferences.setMockInitialValues({});
    final client = _FakeClient([_summary('old')]);
    final connection = HostConnection(client: client, kind: HostKind.ssh, hostId: 'h');
    final directory = Directory.systemTemp.createTempSync('dsh-sessions-reload-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final container = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Host.new),
        readListLiveConnectionProvider.overrideWith((ref) => ref.watch(_testLiveProvider)),
        readListIdentityProvider.overrideWithValue(_testIdentity),
        sessionRowSnapshotProvider.overrideWithValue(SessionRowSnapshot(directory: () async => directory)),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(client.events.close);
    container.read(_testLiveProvider.notifier).set(connection);

    await container.read(sessionsProvider.future);
    expect(client.listCalls, 1);
    final gate = Completer<void>();
    client.gate = gate;
    final reload = container.read(sessionsProvider.notifier).reload();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(client.listCalls, 2, reason: 'reload 正在等主机返回');

    // 重读返回前连接对象换成同一 client 的新实例，让 build 重新跑一遍。
    container.read(_testLiveProvider.notifier).set(HostConnection(client: client, kind: HostKind.ssh, hostId: 'h'));
    await container.read(sessionsProvider.future);
    expect(client.listCalls, 2, reason: '新 build 命中新鲜快照，不再发全量读');

    gate.complete();
    await reload;
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final cache = container.read(readListCacheProvider);
    final refresh = cache.refresh(ReadListKind.sessions, _testIdentity, container.read(sessionsProvider).value);
    expect(refresh?.pending, isNot(true), reason: '被取代的 reload 结束后不能还显示更新中');
  });

  test('首读失败时 reload 仍会再要一份新鲜列表', () async {
    SharedPreferences.setMockInitialValues({});
    final client = _FakeClient([_summary('old')]);
    final directory = Directory.systemTemp.createTempSync('dsh-sessions-reload-failed-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final container = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Host.new),
        readListLiveConnectionProvider.overrideWith((ref) => ref.watch(_testLiveProvider)),
        readListIdentityProvider.overrideWithValue(_testIdentity),
        sessionRowSnapshotProvider.overrideWithValue(SessionRowSnapshot(directory: () async => directory)),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(client.events.close);
    container.read(_testLiveProvider.notifier).set(HostConnection(client: client, kind: HostKind.ssh, hostId: 'h'));

    final gate = Completer<void>();
    client.gate = gate;
    client.failNext = true;
    final first = expectLater(container.read(sessionsProvider.future), throwsA(isA<StateError>()));
    for (var i = 0; i < 100 && client.listCalls == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(client.listCalls, 1, reason: '首读已经发到主机，还在等返回');

    final reload = container.read(sessionsProvider.notifier).reload();
    gate.complete();
    await first;
    await reload;

    expect(client.listCalls, 2, reason: '用户重读不能被首读的失败吞掉');
    expect(container.read(sessionsProvider).value?.map((s) => s.sessionId), ['old']);
  });

  test('缓存已画出时，首读进行中的 refresh 不并发也不作废首读', () async {
    SharedPreferences.setMockInitialValues({});
    final client = _FakeClient([_summary('old')]);
    final connection = HostConnection(client: client, kind: HostKind.ssh, hostId: 'h');
    final directory = Directory.systemTemp.createTempSync('dsh-sessions-cached-refresh-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final snapshotDir = Directory('${directory.path}/session_list')..createSync(recursive: true);
    final cached = _summary('old');
    File('${snapshotDir.path}/ssh-h.json').writeAsStringSync(
      jsonEncode({
        'version': 1,
        // Older than freshSnapshotWindow: the cold build still reads the list,
        // but the cached rows paint first as AsyncData.
        'savedAt': DateTime.now().subtract(const Duration(hours: 8)).toUtc().toIso8601String(),
        'total': 1,
        'rows': [
          {
            'id': cached.sessionId,
            'updated': cached.updatedAt.millisecondsSinceEpoch,
            'running': cached.running,
            'blank': cached.blank,
            'agent': cached.agentAvailable,
            'cwd': cached.cwd,
            'origin': cached.origin,
            'kind': cached.projectionsKind,
            'title': cached.title,
          },
        ],
      }),
    );
    final container = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Host.new),
        readListLiveConnectionProvider.overrideWithValue(connection),
        readListIdentityProvider.overrideWithValue(_testIdentity),
        sessionRowSnapshotProvider.overrideWithValue(SessionRowSnapshot(directory: () async => directory)),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(client.events.close);

    final gate = Completer<void>();
    client.gate = gate;
    final first = container.read(sessionsProvider.future);
    for (var i = 0; i < 100 && client.listCalls == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(client.listCalls, 1, reason: '冷启动首读已经发出');
    // The disk snapshot lands as a value while the first read is still out.
    for (var i = 0; i < 100 && !container.read(sessionsProvider).hasValue; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(container.read(sessionsProvider).value?.map((s) => s.sessionId), ['old']);

    // A plain refresh (drawer open) arrives while the cold read is in flight.
    final refresh = container.read(sessionsProvider.notifier).refresh();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(client.listCalls, 1, reason: '不能和首读并发再打一发 session/list');

    gate.complete();
    await first;
    await refresh;
    expect(client.listCalls, 1, reason: '首读刚返回的结果足够回答这次 refresh');
    expect(client.maxActiveListCalls, 1);
  });

  test('换了 client 以后，新鲜快照不能把列表留在上一来源的只读态', () async {
    SharedPreferences.setMockInitialValues({});
    final clientA = _FakeClient([_summary('a')]);
    final clientB = _FakeClient([_summary('b'), _summary('c')]);
    final directory = Directory.systemTemp.createTempSync('dsh-sessions-source-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final container = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Host.new),
        readListLiveConnectionProvider.overrideWith((ref) => ref.watch(_testLiveProvider)),
        readListIdentityProvider.overrideWithValue(_testIdentity),
        sessionRowSnapshotProvider.overrideWithValue(SessionRowSnapshot(directory: () async => directory)),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(clientA.events.close);
    addTearDown(clientB.events.close);
    container.read(_testLiveProvider.notifier).set(HostConnection(client: clientA, kind: HostKind.ssh, hostId: 'h'));

    await container.read(sessionsProvider.future);
    expect(clientA.listCalls, 1);

    // 同一 Host 上重新连了一条新的 client；内存里还有新鲜快照。
    container.read(_testLiveProvider.notifier).set(HostConnection(client: clientB, kind: HostKind.ssh, hostId: 'h'));
    await container.read(sessionsProvider.future);

    expect(clientB.listCalls, 1, reason: '新 client 不是快照来源，必须重新读列表，不能直接沿用旧 origin');
    final cache = container.read(readListCacheProvider);
    final all = container.read(sessionsProvider).requireValue;
    expect(cache.current(all, _testIdentity, clientB), isTrue, reason: '读完以后来源要对上当前 client，抽屉才不再是只读「更新中」');
  });

  test('列表读取遇到传输失败后自动重试一次', () async {
    SharedPreferences.setMockInitialValues({});
    final client = _FakeClient([_summary('old')]);
    final directory = Directory.systemTemp.createTempSync('dsh-sessions-retry-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final container = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Host.new),
        readListLiveConnectionProvider.overrideWith((ref) => ref.watch(_testLiveProvider)),
        readListIdentityProvider.overrideWithValue(_testIdentity),
        sessionRowSnapshotProvider.overrideWithValue(SessionRowSnapshot(directory: () async => directory)),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(client.events.close);
    container.read(_testLiveProvider.notifier).set(HostConnection(client: client, kind: HostKind.ssh, hostId: 'h'));

    await container.read(sessionsProvider.future);
    expect(client.listCalls, 1);
    PerfTrace.reset();
    client.transportFailures = 1;
    await container.read(sessionsProvider.notifier).reload();

    expect(client.listCalls, 3, reason: '第一次读超时后应自动再读一次');
    final cache = container.read(readListCacheProvider);
    final all = container.read(sessionsProvider).requireValue;
    expect(all.map((s) => s.sessionId), ['old']);
    expect(cache.refresh(ReadListKind.sessions, _testIdentity, all)?.failed, isNot(true));
    expect(container.read(sessionsProvider).hasError, isFalse);
    final error = PerfTrace.spans.singleWhere((s) => s.name == 'session_list_error');
    expect(error.fields['attempt'], 1);
    expect(error.fields['error'], contains('timed out'));
    expect(PerfTrace.spans.where((s) => s.name == 'session_list_recovered'), hasLength(1));
  });

  test('列表读取连续两次传输失败后保留旧结果并标记失败', () async {
    SharedPreferences.setMockInitialValues({});
    final client = _FakeClient([_summary('old')]);
    final directory = Directory.systemTemp.createTempSync('dsh-sessions-retry-failed-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final container = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Host.new),
        readListLiveConnectionProvider.overrideWith((ref) => ref.watch(_testLiveProvider)),
        readListIdentityProvider.overrideWithValue(_testIdentity),
        sessionRowSnapshotProvider.overrideWithValue(SessionRowSnapshot(directory: () async => directory)),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(client.events.close);
    container.read(_testLiveProvider.notifier).set(HostConnection(client: client, kind: HostKind.ssh, hostId: 'h'));

    await container.read(sessionsProvider.future);
    PerfTrace.reset();
    client.transportFailures = 2;
    await container.read(sessionsProvider.notifier).reload();

    expect(client.listCalls, 3, reason: '总共只重试一次，不无限重试');
    final cache = container.read(readListCacheProvider);
    final all = container.read(sessionsProvider).requireValue;
    expect(all.map((s) => s.sessionId), ['old']);
    expect(cache.refresh(ReadListKind.sessions, _testIdentity, all)?.failed, isTrue);
    expect(container.read(sessionsProvider).hasError, isFalse);
    expect(PerfTrace.spans.where((s) => s.name == 'session_list_error'), hasLength(2));
    expect(PerfTrace.spans.where((s) => s.name == 'session_list_recovered'), isEmpty);
  });

  test('非传输错误不会触发列表读取重试', () async {
    SharedPreferences.setMockInitialValues({});
    final client = _FakeClient([_summary('old')]);
    final directory = Directory.systemTemp.createTempSync('dsh-sessions-no-retry-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final container = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Host.new),
        readListLiveConnectionProvider.overrideWith((ref) => ref.watch(_testLiveProvider)),
        readListIdentityProvider.overrideWithValue(_testIdentity),
        sessionRowSnapshotProvider.overrideWithValue(SessionRowSnapshot(directory: () async => directory)),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(client.events.close);
    container.read(_testLiveProvider.notifier).set(HostConnection(client: client, kind: HostKind.ssh, hostId: 'h'));

    await container.read(sessionsProvider.future);
    client.failNext = true;
    await container.read(sessionsProvider.notifier).reload();

    expect(client.listCalls, 2, reason: '非传输错误按原样失败，不重试');
    final cache = container.read(readListCacheProvider);
    final all = container.read(sessionsProvider).requireValue;
    expect(cache.refresh(ReadListKind.sessions, _testIdentity, all)?.failed, isTrue);
  });

  test('session_list 记录触发来源，便于下次诊断区分是谁发起的', () async {
    SharedPreferences.setMockInitialValues({});
    PerfTrace.reset();
    final client = _FakeClient([_summary('old')]);
    final connection = HostConnection(client: client, kind: HostKind.ssh, hostId: 'h');
    final directory = Directory.systemTemp.createTempSync('dsh-sessions-trigger-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final container = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Host.new),
        readListLiveConnectionProvider.overrideWithValue(connection),
        readListIdentityProvider.overrideWithValue(_testIdentity),
        sessionRowSnapshotProvider.overrideWithValue(SessionRowSnapshot(directory: () async => directory)),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(client.events.close);

    await container.read(sessionsProvider.future);
    final buildSpan = PerfTrace.spans.singleWhere((s) => s.name == 'session_list');
    expect(buildSpan.fields['trigger'], 'build');

    PerfTrace.reset();
    await container.read(sessionsProvider.notifier).reload(trigger: 'drawer-error');
    final reloadSpan = PerfTrace.spans.singleWhere((s) => s.name == 'session_list');
    expect(reloadSpan.fields['trigger'], 'drawer-error');
  });
}
