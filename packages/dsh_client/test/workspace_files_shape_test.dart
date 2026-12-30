import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

/// A Host that accepts exactly one `workspaceFiles` argument shape.
class _ShapeCarrier extends DshCarrier {
  _ShapeCarrier({required this.locations, this.failFlatStatOnce = false});

  final bool locations;
  bool failFlatStatOnce;
  final List<(String, Map<String, Object?>)> calls = [];

  @override
  String get kind => 'memory';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    calls.add((endpoint, args));
    if (args.containsKey('location') != locations) {
      return const RpcError(DshRemoteException('gateway/arguments-invalid', 'args fields do not match the descriptor'));
    }
    final path = switch (args['location']) {
      final Map<Object?, Object?> location when location['path'] is String => location['path'] as String,
      _ => args['path'] as String?,
    };
    if (locations && (path == null || !path.startsWith('/'))) {
      return const RpcError(DshRemoteException('gateway/bad-request', 'path must be an absolute path'));
    }
    if (endpoint == 'workspaceFiles/stat' && !locations && !args.containsKey('location') && failFlatStatOnce) {
      failFlatStatOnce = false;
      return const RpcError(DshRemoteException('workspace-file/not-found', 'missing'));
    }
    switch (endpoint) {
      case 'workspaceFiles/stat':
        return RpcOk({'absolutePath': path, 'version': 'v1', 'bytes': 4});
      case 'workspaceFiles/read':
        return RpcOk({
          'text': 'hello',
          'lines': 1,
          'eof': true,
          'offset': 1,
          'absolutePath': path,
          'version': 'v1',
          'bytes': 5,
        });
      case 'workspaceFiles/list':
        return const RpcOk({'path': '', 'entries': <Object?>[], 'truncated': false});
      case 'workspaceFiles/readBytes':
        final offset = ((args['options'] as Map)['range'] as Map)['offset'] as int;
        return RpcOk({
          'data': offset == 0 ? [1, 2] : [3, 4],
          'eof': offset >= 2,
          'offset': offset,
          'absolutePath': path,
          'version': 'v1',
          'bytes': 4,
        });
    }
    return RpcError(DshRemoteException('gateway/not-found', 'missing $endpoint'));
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) => throw UnsupportedError('no streams');

  @override
  Future<void> close() async {}
}

/// A Host that accepts one `workspaceFiles/changes` argument shape over a
/// memory link, so the stream fallback can be exercised without a socket.
class _ChangesCarrier extends DshCarrier {
  _ChangesCarrier({required this.locations});

  final bool locations;
  final List<(String, Map<String, Object?>)> opened = [];
  int _clientIds = 0;

  @override
  String get kind => 'memory';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async =>
      RpcError(DshRemoteException('gateway/not-found', 'missing $endpoint'));

  @override
  Future<DshMuxLink> openLink(MuxOptions options) async => _ChangesLink(this);

  @override
  Future<void> close() async {}
}

class _ChangesLink implements DshMuxLink {
  _ChangesLink(this.carrier);

  final _ChangesCarrier carrier;
  late DshMuxFrameHandler _onFrame;

  void _item(String streamId, Object? value) => _onFrame({'type': 'item', 'streamId': streamId, 'value': value});

  void _error(String streamId, String code, String message) => _onFrame({
    'type': 'error',
    'streamId': streamId,
    'error': {'code': code, 'message': message, 'details': <String, Object?>{}},
  });

  @override
  void start({required DshMuxFrameHandler onFrame, required DshMuxLossHandler onLost}) {
    _onFrame = onFrame;
  }

  @override
  void open(String streamId, String endpoint, Map<String, Object?> payload) {
    if (endpoint == r'$events') {
      scheduleMicrotask(
        () => _item(streamId, {
          'type': 'ready',
          'clientId': 'memory-${++carrier._clientIds}',
          'host': {'home': '/h'},
        }),
      );
      return;
    }
    if (endpoint != 'workspaceFiles/changes') return;
    final args = Map<String, Object?>.from(payload['args']! as Map);
    carrier.opened.add((endpoint, args));
    scheduleMicrotask(() {
      if (args.containsKey('location') != carrier.locations) {
        _error(streamId, 'gateway/arguments-invalid', 'args fields do not match the descriptor');
        return;
      }
      _item(streamId, {'kind': 'ready'});
    });
  }

  @override
  void sendItem(String streamId, Object? value) {}

  @override
  void endUplink(String streamId) {}

  @override
  void cancel(String streamId) {}

  @override
  Future<void> close(int code, String reason) async {}

  @override
  void setPingInterval(Duration interval) {}
}

const _fastMux = MuxOptions(readyTimeout: Duration(seconds: 2), retryCaps: [Duration(milliseconds: 10)]);

void main() {
  test('DSH 0.4 location arguments are used and remembered', () async {
    final carrier = _ShapeCarrier(locations: true);
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);

    final stat = await client.statFile('s', '/root/file');
    expect(stat.absolutePath, '/root/file');
    expect(carrier.calls.last.$2['location'], {'path': '/root/file'});
    expect(carrier.calls.last.$2.containsKey('path'), isFalse);
    expect(client.workspaceFilesUseLocations, isTrue);

    final read = await client.readWorkspaceText('s', '/root/file');
    expect(read.text, 'hello');
    expect((carrier.calls.last.$2['range'] as Map)['limit'], 500);

    final list = await client.listWorkspace('s', '/root');
    expect(list.entries, isEmpty);
    expect(carrier.calls.last.$2['location'], {'path': '/root'});

    final window = await client.readWorkspaceWindow('s', '/root/file', length: 2);
    expect(window.data, [1, 2]);
    expect(carrier.calls.last.$2.containsKey('location'), isTrue);
  });

  test('an older Host falls back to the flat path and remembers it', () async {
    final carrier = _ShapeCarrier(locations: false);
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);

    await client.statFile('s', '/root/file');
    expect(carrier.calls.map((call) => call.$1), ['workspaceFiles/stat', 'workspaceFiles/stat']);
    expect(carrier.calls.first.$2['location'], {'path': '/root/file'});
    expect(carrier.calls.last.$2['path'], '/root/file');
    expect(client.workspaceFilesUseLocations, isFalse);

    await client.readWorkspaceText('s', '/root/file');
    expect(carrier.calls.last.$2['path'], '/root/file');
    expect(carrier.calls, hasLength(3), reason: 'the fallback shape is remembered');
  });

  test('older Hosts can still read byte windows through the fallback', () async {
    final carrier = _ShapeCarrier(locations: false);
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);

    expect(await client.readFileBytes('s', '/root/file'), [1, 2, 3, 4]);
    expect(carrier.calls.where((call) => call.$1 == 'workspaceFiles/readBytes'), hasLength(2));
    expect(
      carrier.calls.where((call) => call.$1 == 'workspaceFiles/readBytes').every((call) => call.$2.containsKey('path')),
      isTrue,
    );
  });

  test('an older Host remembers the flat shape when the fallback call itself fails', () async {
    final carrier = _ShapeCarrier(locations: false, failFlatStatOnce: true);
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);

    await expectLater(
      client.statFile('s', '/root/file'),
      throwsA(isA<DshRemoteException>().having((error) => error.code, 'code', 'workspace-file/not-found')),
    );
    expect(carrier.calls, hasLength(2));
    expect(client.workspaceFilesUseLocations, isFalse);

    final stat = await client.statFile('s', '/root/file');
    expect(stat.bytes, 4);
    expect(carrier.calls, hasLength(3), reason: 'the fallback shape is remembered even after a business error');
    expect(carrier.calls.last.$2['path'], '/root/file');
    expect(carrier.calls.last.$2.containsKey('location'), isFalse);
  });

  test('a relative path on DSH 0.4 is not retried as an argument-shape fallback', () async {
    final carrier = _ShapeCarrier(locations: true);
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);

    await expectLater(
      client.statFile('s', 'relative/file'),
      throwsA(isA<DshRemoteException>().having((error) => error.code, 'code', 'gateway/bad-request')),
    );
    expect(carrier.calls, hasLength(1));
    expect(carrier.calls.single.$2.containsKey('location'), isTrue);
  });

  test('DSH 0.4 file changes open with a location and emit ready', () async {
    final carrier = _ChangesCarrier(locations: true);
    final client = await DshClient.connectCarrier(carrier, muxOptions: _fastMux);
    addTearDown(client.close);

    final frame = await client.watchWorkspace('s', '/root/file').first.timeout(const Duration(seconds: 2));
    expect(frame, isA<DshWorkspaceWatchReady>());
    expect(carrier.opened, hasLength(1));
    expect(carrier.opened.single.$2['location'], {'path': '/root/file'});
    expect(client.workspaceFilesUseLocations, isTrue);
  });

  test('an older Host reopens file changes with the flat path after arguments are rejected', () async {
    final carrier = _ChangesCarrier(locations: false);
    final client = await DshClient.connectCarrier(carrier, muxOptions: _fastMux);
    addTearDown(client.close);

    final frame = await client.watchWorkspace('s', '/root/file').first.timeout(const Duration(seconds: 2));
    expect(frame, isA<DshWorkspaceWatchReady>());
    expect(carrier.opened, hasLength(2));
    expect(carrier.opened.first.$2['location'], {'path': '/root/file'});
    expect(carrier.opened.last.$2['path'], '/root/file');
    expect(client.workspaceFilesUseLocations, isFalse);
  });
}
