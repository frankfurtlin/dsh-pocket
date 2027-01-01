// 切换会话后，即使它的 ChatController 仍在内存里（保活），也要重新向 Host
// 要一份最新的 follow 快照；不能只把旧的 ChatState 重新显示出来。

import 'dart:async';
import 'dart:io';

import 'package:dsh_app/diagnostics/resource_probe.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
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

  final watches = <String, int>{};
  final _streams = <StreamController<DshEvent>>[];

  @override
  Stream<DshEvent> watch(String sessionId, {WatchOptions options = const WatchOptions()}) {
    watches[sessionId] = (watches[sessionId] ?? 0) + 1;
    final stream = StreamController<DshEvent>.broadcast();
    _streams.add(stream);
    return stream.stream;
  }

  Future<void> closeStreams() async {
    for (final stream in _streams) {
      await stream.close();
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('selecting a conversation again refreshes a live controller', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('dsh-chat-select-');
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

    final sub = container.listen(chatProvider('a'), (_, _) {});
    addTearDown(sub.close);
    await tester.pump();
    expect(client.watches['a'], 1);
    expect(client.watches['b'], isNull);

    // 离开 a 去选 b；a 的 provider 还被测试里的监听保活（真实页面上是正在跑的
    // 回合或尚未释放的保活链接），然后切回 a。
    container.read(currentSessionProvider.notifier).select('b');
    await tester.pump();
    expect(client.watches['a'], 1, reason: '选择别的会话不应打扰还开着的 a');
    container.read(currentSessionProvider.notifier).select('a');
    await tester.pump(const Duration(milliseconds: 100));

    expect(client.watches['a'], 2, reason: '切回仍活着的会话时必须重新拉一份最新快照');
    // Let the local-cache read's timeout settle before the test binding checks
    // for pending timers.
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('opening a conversation records a resource baseline before the snapshot', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('dsh-chat-open-baseline-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final client = _FakeClient();
    addTearDown(client.closeStreams);
    final probe = ResourceProbe(
      read: () async => {'cpuMs': 100, 'pssKb': 50 * 1024},
    );
    addTearDown(probe.dispose);
    final container = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Host.new),
        activeConnectionProvider.overrideWithValue(
          AsyncData<HostConnection?>(HostConnection(client: client, kind: HostKind.web, hostId: 'h')),
        ),
        transcriptCacheProvider.overrideWithValue(TranscriptCache(directory: () async => dir)),
        resourceProbeProvider.overrideWithValue(probe),
      ],
    );
    addTearDown(container.dispose);

    final sub = container.listen(chatProvider('a'), (_, _) {});
    addTearDown(sub.close);
    await tester.pump(const Duration(milliseconds: 50));

    expect(client.watches['a'], 1);
    expect(
      probe.samples.map((sample) => sample.label),
      contains('open-start'),
      reason: '打开会话前先取一次基线，才能把打开后的内存涨幅归到这一段',
    );
    // Let the local-cache read's timeout settle before the test binding checks
    // for pending timers.
    await tester.pump(const Duration(milliseconds: 500));
  });
}
