import 'carrier.dart';
import 'errors.dart';
import 'rpc.dart';

/// DSH 0.4 takes workspace file coordinates as a `WorkspaceLocation`; older
/// Hosts take a flat `path`. The first call on a link records which shape the
/// Host accepted so later calls do not pay the probing round trip. A shape
/// rejected by the Host also identifies the other shape, even if the retry
/// itself fails.
final Expando<bool> _locations = Expando<bool>('workspaceFiles location args');

/// The last confirmed wire shape on [carrier]: true for location args, false
/// for the legacy path arg, or null before the first successful call.
bool? workspaceFilesLocationsHint(DshCarrier carrier) => _locations[carrier];

/// The shape to try first on [carrier]. New Hosts are the default; a legacy
/// Host switches after the first argument-shape rejection.
bool workspaceFilesPreferLocations(DshCarrier carrier) => _locations[carrier] ?? true;

void rememberWorkspaceFilesLocations(DshCarrier carrier, bool locations) => _locations[carrier] = locations;

/// Whether [error] says the Host rejected the argument names (old Host meeting
/// `location`, or new Host meeting `path`), not that the operation failed.
bool workspaceFilesArgumentsMismatch(Object error) =>
    error is DshRemoteException && error.code == 'gateway/arguments-invalid';

Map<String, Object?> workspaceFilesArgs({
  required String sessionId,
  required String path,
  required bool locations,
  Map<String, Object?> extra = const {},
}) => {
  'workspaceFileScopeId': sessionId,
  if (locations) 'location': {'path': path} else 'path': path,
  ...extra,
};

/// Calls one unary `workspaceFiles/*` RPC, trying DSH 0.4's `location` shape and
/// falling back to the legacy flat `path` when the Host rejects the arguments.
Future<Object?> workspaceFilesCall(
  DshRpc rpc,
  DshCarrier carrier,
  String endpoint,
  String sessionId,
  String path, {
  Map<String, Object?> extra = const {},
}) async {
  final first = workspaceFilesPreferLocations(carrier);
  try {
    final value = await rpc.call(
      endpoint,
      workspaceFilesArgs(sessionId: sessionId, path: path, locations: first, extra: extra),
    );
    rememberWorkspaceFilesLocations(carrier, first);
    return value;
  } on DshRemoteException catch (error) {
    if (!workspaceFilesArgumentsMismatch(error)) rethrow;
    // The Host rejected the argument names, so the other shape is the one it
    // speaks even if that retry then reports a business error.
    rememberWorkspaceFilesLocations(carrier, !first);
    final value = await rpc.call(
      endpoint,
      workspaceFilesArgs(sessionId: sessionId, path: path, locations: !first, extra: extra),
    );
    return value;
  }
}
