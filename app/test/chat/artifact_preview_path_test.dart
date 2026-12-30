import 'dart:async';
import 'dart:typed_data';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/artifacts.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/workspace_state.dart';
import 'package:dsh_app/ui/chat/artifact_preview.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _session = 'preview-session';

class _PreviewRoot extends Notifier<String?> {
  @override
  String? build() => null;

  void update(String value) => state = value;
}

final _previewRoot = NotifierProvider<_PreviewRoot, String?>(_PreviewRoot.new);

/// A Host that accepts exactly one `workspaceFiles` argument shape.
class _ShapeCarrier extends DshCarrier {
  _ShapeCarrier({required this.locations});

  final bool locations;

  @override
  String get kind => 'memory';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    if (args.containsKey('location') != locations) {
      return const RpcError(DshRemoteException('gateway/arguments-invalid', 'args fields do not match the descriptor'));
    }
    if (endpoint == 'workspaceFiles/stat') {
      final path = switch (args['location']) {
        final Map<Object?, Object?> location => location['path'] as String?,
        _ => args['path'] as String?,
      };
      return RpcOk({'absolutePath': path, 'version': 'v1', 'bytes': 4});
    }
    return RpcError(DshRemoteException('gateway/not-found', 'missing $endpoint'));
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) => throw UnsupportedError('no streams');

  @override
  Future<void> close() async {}
}

class _RecordingSource implements WorkspaceSource {
  final reads = <String>[];
  final watches = <String>[];

  @override
  Future<DshWorkspaceText> read(String path, {int offset = 1, int limit = 500}) async {
    reads.add(path);
    return DshWorkspaceText(text: 'hello', lines: 1, eof: true, offset: 1, absolutePath: path, version: 'v1', bytes: 5);
  }

  @override
  Stream<DshWorkspaceWatchFrame> watch(String path) {
    watches.add(path);
    return const Stream<DshWorkspaceWatchFrame>.empty();
  }

  @override
  Future<DshFileStat> stat(String path) async => DshFileStat(absolutePath: path, version: 'v1', bytes: 5);

  @override
  Future<DshWorkspaceListing> list(String path) async =>
      DshWorkspaceListing(path: '', entries: const [], truncated: false);

  @override
  Future<DshWorkspaceBytes> readWindow(String path, {int offset = 0, required int length}) async =>
      DshWorkspaceBytes(data: Uint8List(0), eof: true);

  @override
  Future<List<FileReferenceCandidate>> search(String query) async => const [];
}

Future<void> _pumpPreview(
  WidgetTester tester, {
  required bool locations,
  required _RecordingSource source,
  bool delayedRoot = false,
}) async {
  final carrier = _ShapeCarrier(locations: locations);
  final client = DshClient.withCarrier(carrier);
  addTearDown(client.close);
  // Confirm the wire shape on this link, like the app's first file call does.
  await client.statFile(_session, locations ? '/root/seed' : 'seed');
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        activeConnectionProvider.overrideWithValue(
          AsyncData<HostConnection?>(HostConnection(client: client, kind: HostKind.web, hostId: 'h')),
        ),
        workspaceRootProvider.overrideWith((ref, _) => delayedRoot ? ref.watch(_previewRoot) : '/root'),
        workspaceSourceProvider.overrideWith((ref, _) => source),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildLightTheme(),
        locale: AppLocale.zhCN,
        supportedLocales: AppLocale.supported,
        localizationsDelegates: appLocalizationsDelegates,
        home: const ArtifactPreviewPage(
          sessionId: _session,
          artifact: Artifact(path: 'docs/note.txt', origin: ArtifactOrigin.linked, turn: 0),
        ),
      ),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    AppLocale.use(AppLocale.zhCN);
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('DSH 0.4 previews resolve a relative file path to the session root', (tester) async {
    final source = _RecordingSource();
    await _pumpPreview(tester, locations: true, source: source);

    expect(source.reads, ['/root/docs/note.txt']);
    expect(source.watches, contains('/root/docs/note.txt'));
  });

  testWidgets('an older Host keeps the relative preview path', (tester) async {
    final source = _RecordingSource();
    await _pumpPreview(tester, locations: false, source: source);

    expect(source.reads, ['docs/note.txt']);
    expect(source.watches, contains('docs/note.txt'));
  });

  testWidgets('a session root that arrives later reloads the preview with an absolute path', (tester) async {
    final source = _RecordingSource();
    await _pumpPreview(tester, locations: true, source: source, delayedRoot: true);
    expect(source.reads, ['docs/note.txt']);

    final container = ProviderScope.containerOf(tester.element(find.byType(ArtifactPreviewPage)));
    container.read(_previewRoot.notifier).update('/root');
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(source.reads, ['docs/note.txt', '/root/docs/note.txt']);
    expect(source.watches, contains('/root/docs/note.txt'));
  });
}
