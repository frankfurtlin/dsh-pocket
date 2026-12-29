import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

import 'support/fake_dsh.dart';

const _fastMux = MuxOptions(readyTimeout: Duration(seconds: 2), retryCaps: [Duration(milliseconds: 20)]);

class _LegacyOnlyCarrier extends DshHttpCarrier {
  _LegacyOnlyCarrier(super.connection);

  final called = <String>[];

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    called.add(endpoint);
    if (endpoint == 'session/events') {
      return RpcError(DshRemoteException('gateway/method-unavailable', 'endpoint is not served'));
    }
    if (endpoint == 'session/page') return const RpcOk({'records': <Object?>[], 'hasMore': false});
    return const RpcOk(null);
  }
}

void main() {
  late FakeDsh host;

  setUp(() async => host = await FakeDsh.start());
  tearDown(() async => host.close());

  Future<DshClient> connect() async {
    final client = await DshClient.connect(
      baseUri: host.baseUri,
      token: FakeDsh.token,
      muxOptions: _fastMux,
      startMux: false,
    );
    addTearDown(client.close);
    return client;
  }

  test('history uses the DSH 0.4 session/events RPC', () async {
    host.handlers['session/events'] = (args) {
      final request = (args['request']! as Map).cast<String, Object?>();
      expect(request['address'], {'kind': 'session', 'sessionId': 's'});
      expect(request['throughSeq'], 7);
      expect(request['beforeSeq'], 3);
      expect(request['maxMessages'], 50);
      expect(request['turnWindow'], {'minMessages': 25, 'minTurns': 1});
      return {
        'ok': true,
        'value': {'records': <Object?>[], 'hasMore': true},
      };
    };
    final client = await connect();

    final page = await client.history(
      's',
      throughSeq: 7,
      beforeSeq: 3,
      maxMessages: 50,
      turnWindow: const TurnWindow(25, 1),
    );

    expect(page.hasMore, isTrue);
    expect(host.rpcCalls.map((call) => call['method']), ['session/events']);
  });

  test('older Hosts fall back to session/page', () async {
    host.handlers['session/page'] = (args) => {
      'ok': true,
      'value': {'records': <Object?>[], 'hasMore': false},
    };
    final client = await connect();

    final page = await client.history('s', throughSeq: 7);

    expect(page.hasMore, isFalse);
    expect(host.rpcCalls.map((call) => call['method']), ['session/events', 'session/page']);
  });

  test('history failures other than a missing endpoint do not fall back', () async {
    host.handlers['session/events'] = (args) => {
      'ok': false,
      'error': {'code': 'gateway/internal', 'message': 'boom', 'details': <String, Object?>{}},
    };
    host.handlers['session/page'] = (args) => {
      'ok': true,
      'value': {'records': <Object?>[], 'hasMore': false},
    };
    final client = await connect();

    await expectLater(
      client.history('s', throughSeq: 7),
      throwsA(isA<DshRemoteException>().having((error) => error.code, 'code', 'gateway/internal')),
    );
    expect(host.rpcCalls.map((call) => call['method']), ['session/events']);
  });

  test('remote Hosts missing session/events fall back to session/page', () async {
    final connection = DshConnection(Uri.parse('http://127.0.0.1:1'));
    final carrier = _LegacyOnlyCarrier(connection);
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);

    final page = await client.history('s', throughSeq: 7);

    expect(page.hasMore, isFalse);
    expect(carrier.called, ['session/events', 'session/page']);
  });
}
