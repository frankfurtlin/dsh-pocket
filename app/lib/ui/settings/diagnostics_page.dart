// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../diagnostics/diagnostics_ai.dart';
import '../../diagnostics/perf_trace.dart';
import '../../diagnostics/resource_probe.dart';
import '../../diagnostics/redact.dart';
import '../../diagnostics/system_ime_diagnostics.dart';
import '../../state/android_features.dart';
import '../../state/app_info.dart';
import '../../state/compose_inbox.dart';
import '../../state/connection_state.dart';
import '../../state/home_tab_state.dart';
import '../../state/sessions_state.dart' show currentSessionProvider;
import '../../state/settings_state.dart';
import '../../state/ui_mode_state.dart';
import '../common/expand_reveal.dart';
import '../common/list_page_row.dart';
import '../common/row_marks.dart';
import 'diagnostics_export_card.dart';
import '../shell/page_frame.dart';
import '../phone/phone_control_screen.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart' show AppType, DshColors;
import 'settings_widgets.dart';
import '../common/brief_notice.dart';

/// Self-service diagnostics: what the app knows about the runtime and the
/// connection, plus a copyable report with every secret redacted.
class DiagnosticsPage extends ConsumerWidget {
  const DiagnosticsPage({super.key});

  static Map<String, Object?> report({required AppSettings settings, required String connection}) => {
    'app': AppInfo.version,
    'connection': connection,
    'settings': {'hasApiKey': settings.hasApiKey, 'themeMode': settings.themeMode.name},
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final settings = ref.watch(settingsProvider);
    final conn = ref.watch(activeConnectionProvider);
    final web = ref.watch(uiModeProvider.select((s) => s.web));
    final connection = switch (conn) {
      AsyncData(:final value) => value == null ? l10n.commonNotConnected : l10n.pluginsConnectedHost(value.label),
      AsyncError(:final error) => l10n.pluginsConnectionError('$error'),
      _ => l10n.pluginsConnecting,
    };
    Future<void> copyReport() async {
      final json = const JsonEncoder.withIndent('  ')
          .convert(redactJson(report(settings: settings, connection: connection)));
      await Clipboard.setData(ClipboardData(text: json));
      if (context.mounted) {
        showBriefNotice(context, l10n.pluginsDiagnosticsCopied);
      }
    }

    return AppPage.list(
      title: l10n.pluginsDiagnostics,
      subtitle: Text(l10n.pluginsDiagnosticsDescription),
      children: [
        SettingsSection(
          title: l10n.pluginsConnection,
          children: [InfoRow(label: l10n.pluginsClient, value: connection)],
        ),
        // 本次启动各阶段等了多久：复制给我，就能说清是建链、列表还是会话内容慢。
        const PerfSection(),
        // Android reads the system log through a privileged channel; HarmonyOS, this app's own window.
        const SystemImeDiagnosticsSection(),
        DiagnosticsExportCard(
          title: l10n.pluginsExport,
          extra: [
            if (!web) const DiagnosticsOneTapRow(),
            ListPageRow(
              icon: AppIcons.copy,
              title: l10n.pluginsCopyDiagnostics,
              subtitle: l10n.pluginsDiagnosticsContents,
              onTap: copyReport,
            ),
          ],
        ),
        // The note belongs to the export card; the next group starts 24 below
        // it, as groups do.
        const DiagnosticsBundleNote(),
      ],
    );
  }
}

/// 「一键诊断」: collects the manual snapshot and opens a new chat with the
/// report and this launch's ledgers in the composer. Not sent — the person
/// reads it before paying for a turn.
class DiagnosticsOneTapRow extends ConsumerStatefulWidget {
  const DiagnosticsOneTapRow({super.key});

  @override
  ConsumerState<DiagnosticsOneTapRow> createState() => _DiagnosticsOneTapRowState();
}

class _DiagnosticsOneTapRowState extends ConsumerState<DiagnosticsOneTapRow> {
  bool _busy = false;

  Future<void> _run() async {
    if (_busy) return;
    final l10n = context.l10n;
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _busy = true);
    try {
      final snapshot = await container.read(diagnosticsAiSnapshotProvider)(DateTime.now());
      if (!mounted) return;
      final prompt = diagnosticsAiPrompt(
        snapshot: snapshot,
        intro: l10n.diagnosticsOneTapPrompt,
        performance: PerfTrace.text(),
        resources: formatResourceSamples(container.read(resourceProbeProvider).samples),
      );
      Navigator.of(context, rootNavigator: true).popUntil((route) => route.isFirst);
      container.read(homeTabProvider.notifier).showChats();
      container.read(currentSessionProvider.notifier).select(null);
      container.read(composeInboxProvider.notifier).push(ComposeRequest(text: prompt));
    } catch (_) {
      if (mounted) showBriefNotice(context, l10n.diagnosticsOneTapFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ListPageRow(
      key: const ValueKey('diagnostics-one-tap'),
      icon: AppIcons.askAi,
      title: l10n.diagnosticsOneTap,
      subtitle: _busy ? l10n.diagnosticsOneTapWorking : l10n.diagnosticsOneTapSubtitle,
      trailing: _busy
          ? SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                strokeCap: StrokeCap.round,
                color: DshColors.of(context).textTertiary,
              ),
            )
          : null,
      chevron: !_busy,
      onTap: _busy ? null : _run,
    );
  }
}

/// 本次启动的性能账本（diagnostics/perf_trace.dart）：一行一个阶段，可复制。
/// 不写入磁盘、不含会话内容；进程重开后重新记。
class PerfSection extends ConsumerStatefulWidget {
  const PerfSection({super.key});

  @override
  ConsumerState<PerfSection> createState() => _PerfSectionState();
}

class _PerfSectionState extends ConsumerState<PerfSection> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final resources = formatResourceSamples(ref.watch(resourceProbeProvider).samples);
    final text = [
      PerfTrace.text(),
      if (resources.isNotEmpty) ...['', resources],
    ].where((line) => line.isNotEmpty).join('\n');
    Future<void> copy() async {
      await Clipboard.setData(ClipboardData(text: text));
      if (context.mounted) showBriefNotice(context, l10n.perfCopied);
    }

    return SettingsSection(
      title: l10n.performanceTitle,
      footer: Text(l10n.perfHint),
      children: [
        if (text.isEmpty)
          InfoRow(label: l10n.performanceTitle, value: l10n.perfEmpty)
        else ...[
          Semantics(
            expanded: _open,
            child: ListPageRow(
              key: const ValueKey('perf-data-toggle'),
              icon: AppIcons.chart,
              title: l10n.perfData,
              trailing: RowExpandArrow(open: _open),
              onTap: () => setState(() => _open = !_open),
            ),
          ),
          ExpandReveal(
            open: _open,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: SelectableText(
                text,
                style: AppType.monoLabel(color: theme.colorScheme.onSurfaceVariant).copyWith(height: 1.6),
              ),
            ),
          ),
          ListPageRow(icon: AppIcons.copy, title: l10n.perfCopy, onTap: copy),
        ],
      ],
    );
  }
}

/// Only this visible, user-owned section can start a native consent request.
class SystemImeDiagnosticsSection extends ConsumerStatefulWidget {
  const SystemImeDiagnosticsSection({super.key});

  @override
  ConsumerState<SystemImeDiagnosticsSection> createState() => _SystemImeDiagnosticsSectionState();
}

class _SystemImeDiagnosticsSectionState extends ConsumerState<SystemImeDiagnosticsSection> with WidgetsBindingObserver {
  late final SystemImeDiagnostics _diagnostics;
  ModalRoute<dynamic>? _route;

  @override
  void initState() {
    super.initState();
    _diagnostics = ref.read(systemImeDiagnosticsProvider);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    if (_route?.isCurrent == false) _diagnostics.cancelPending(notify: false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A native consent dialog makes Flutter inactive without leaving the Activity.
    // Native onActivityPaused also revokes consent when the user actually leaves.
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      _diagnostics.cancelPending();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _diagnostics.cancelPending(notify: false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _diagnostics,
    builder: (context, _) {
      final l10n = context.l10n;
      final evidence = _diagnostics.evidence;
      // HarmonyOS records this app's own window geometry: no privileged log, nothing to grant.
      final ohos = ref.watch(operatingSystemProvider) == 'ohos';
      final status = _diagnostics.collecting
          ? l10n.systemImeCollecting
          : switch (evidence?.code) {
              null => l10n.systemImeNotCollected,
              'ok' => l10n.systemImeRetained,
              'noEvents' => l10n.systemImeNoEvents,
              'unavailable' => ohos ? l10n.systemImeOhosUnavailable : l10n.systemImeUnavailable,
              'unsupported' => l10n.systemImeUnsupported,
              'denied' => l10n.systemImeDenied,
              'cancelled' => l10n.systemImeCancelled,
              'busy' => l10n.systemImeBusy,
              'timeout' => l10n.systemImeTimeout,
              'limitExceeded' => l10n.systemImeLimitExceeded,
              _ => l10n.systemImeFailed,
            };
      return SettingsSection(
        title: ohos ? l10n.systemImeOhosTitle : l10n.systemImeTitle,
        children: [
          SettingsTile(
            icon: AppIcons.exportLog,
            title: ohos ? l10n.systemImeOhosCollect : l10n.systemImeCollect,
            subtitle: ohos ? l10n.systemImeOhosPrivacy : l10n.systemImePrivacy,
            onTap: _diagnostics.collecting
                ? null
                : () => _diagnostics.collect(isCurrent: () => mounted && (_route?.isCurrent ?? true)),
            tinted: false,
          ),
          SettingsTile(title: status, subtitle: l10n.systemImeEvidenceLimits),
          InfoRow(label: l10n.systemImeEventCount, value: '${evidence?.events.length ?? 0} / 64'),
          if (evidence != null)
            InfoRow(
              label: l10n.systemImeCapturedAt,
              value: DateTime.fromMillisecondsSinceEpoch(evidence.capturedAt).toString().split('.').first,
            ),
          if (evidence?.code == 'unavailable' && !ohos)
            SettingsTile(
              icon: AppIcons.permissions,
              title: l10n.systemImePermissions,
              subtitle: l10n.systemImePermissionsHint,
              onTap: () {
                _diagnostics.cancelPending();
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PhoneControlScreen()));
              },
              tinted: false,
            ),
          SettingsTile(
            icon: AppIcons.clearAll,
            title: l10n.systemImeClear,
            subtitle: l10n.systemImeMemory,
            onTap: evidence != null || _diagnostics.collecting ? _diagnostics.clear : null,
            tinted: false,
          ),
        ],
      );
    },
  );
}
