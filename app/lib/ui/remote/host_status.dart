import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../common/status_dot.dart';
import '../theme/app_icons.dart';

/// Dot + words for a host's state. Colour is never the only signal.
class HostStatusView {
  const HostStatusView(this.tone, this.label);

  final StatusTone tone;
  final String label;

  /// A link already holding a client is connected, even if its last status
  /// still says connecting (an event that overtook the one that finished).
  static HostStatusView ofLink(HostLinkStatus status) => switch (status.phase) {
    HostLinkPhase.connecting when status.hasClient => HostStatusView(StatusTone.ok, appL10n.remoteConnected),
    HostLinkPhase.idle => HostStatusView(StatusTone.idle, appL10n.commonNotConnected),
    HostLinkPhase.connecting => HostStatusView(
      StatusTone.busy,
      status.step == null ? appL10n.remoteConnecting : '${status.step!.label}…',
    ),
    HostLinkPhase.connected => HostStatusView(StatusTone.ok, appL10n.remoteConnected),
    HostLinkPhase.reconnecting => HostStatusView(StatusTone.warn, appL10n.remoteReconnecting),
    HostLinkPhase.failed => HostStatusView(StatusTone.error, appL10n.commonConnectionFailed),
  };

  static HostStatusView ofRelayHost(RelayHost host) => host.online
      ? HostStatusView(StatusTone.ok, appL10n.remoteOnline)
      : HostStatusView(StatusTone.idle, appL10n.remoteOffline);
}

/// Live status of [host]: its link (手机本地引擎已删除，没有本机引擎状态).
HostStatusView watchHostStatus(WidgetRef ref, HostRef host) {
  final status = ref.watch(hostLinkStatusProvider(host)).value ?? HostLinkStatus.idle;
  return HostStatusView.ofLink(status);
}

IconData hostKindIcon(HostKind kind) => switch (kind) {
  HostKind.web => AppIcons.computer,
  HostKind.ssh => AppIcons.sshHost,
  HostKind.relay => AppIcons.computer,
  // 没有主机：图标只说「去连一个」。
  HostKind.none => AppIcons.computer,
};

/// Identity tint per kind (one of the 8 fixed pairs), so rows read as a set.
int hostKindTint(HostKind kind) => switch (kind) {
  HostKind.web => 2,
  HostKind.ssh => 6,
  HostKind.relay => 1,
  HostKind.none => 2,
};
