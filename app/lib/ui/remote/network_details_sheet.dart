import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../common/app_sheet.dart';
import '../theme/theme.dart';

Future<void> showRemoteNetworkDetails(BuildContext context, HostRef host) => showAppSheet<void>(
  context,
  dismissal: SheetDismissal.button,
  isScrollControlled: true,
  builder: (_) => RemoteNetworkDetailsSheet(host: host),
);

/// Only route names and timings reach this surface. Candidate addresses,
/// credentials and raw errors never belong in this sheet.
class RemoteNetworkDetailsSheet extends ConsumerWidget {
  const RemoteNetworkDetailsSheet({super.key, required this.host});

  final HostRef host;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final colors = DshColors.of(context);
    final status = ref.watch(hostLinkStatusProvider(host)).value ?? HostLinkStatus.idle;
    final name = ref.watch(hostNameProvider(host)) ?? l10n.commonRemoteHost;
    final relay = host.kind == HostKind.relay;
    final connected = status.isConnected;
    final network = connected && relay ? status.network : null;
    final path = connected && relay ? network?.path ?? status.path : null;
    final observedAt = network?.observedAt?.toLocal();
    final material = MaterialLocalizations.of(context);
    final observedLabel = observedAt == null
        ? null
        : '${material.formatCompactDate(observedAt)} ${material.formatTimeOfDay(TimeOfDay.fromDateTime(observedAt), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context))}';
    String timing(Duration? value) =>
        value == null ? l10n.remoteNetworkUnmeasured : l10n.remoteNetworkMilliseconds(value.inMilliseconds);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(l10n.remoteNetworkDetails),
            Padding(
              padding: const EdgeInsets.fromLTRB(kSheetGutter, 0, kSheetGutter, 12),
              child: Text(
                relay ? l10n.harmonyNetworkRelayOnly : l10n.hostDetailsSshNetworkHint,
                style: TextStyle(color: colors.textTertiary),
              ),
            ),
            SheetGroup(
              children: [
                _NetworkValue(label: l10n.remoteHost, value: name),
                _NetworkValue(label: l10n.hostDetailsConnectionType, value: relay ? 'DSH Remote' : 'SSH'),
                _NetworkValue(label: l10n.commonStatus, value: status.summary),
                _NetworkValue(
                  label: l10n.remoteNetworkCurrentPath,
                  value: connected && host.kind == HostKind.ssh ? 'SSH' : path?.label ?? l10n.remoteNetworkUnknownPath,
                ),
                _NetworkValue(label: l10n.remoteNetworkConnectDuration, value: timing(network?.connectDuration)),
                if (observedLabel != null) _NetworkValue(label: l10n.remoteNetworkObservedAt, value: observedLabel),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _NetworkValue extends StatelessWidget {
  const _NetworkValue({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(label, style: TextStyle(color: DshColors.of(context).textTertiary)),
        ),
        const SizedBox(width: 16),
        Expanded(child: Text(value, textAlign: TextAlign.end)),
      ],
    ),
  );
}
