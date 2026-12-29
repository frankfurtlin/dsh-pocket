import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/android_features.dart';
import '../../state/connection_state.dart';
import '../../state/credential_recovery.dart';
import '../../state/engine_settings_state.dart';
import '../../state/features_state.dart';
import '../../digest/digest_settings_page.dart';
import '../../state/hosts_state.dart';
import '../../state/phone_state.dart';
import '../../state/plugins_state.dart';
import '../../state/sessions_state.dart';
import '../../state/settings_state.dart';
import '../../state/system_actions_state.dart';
import '../../state/ui_mode_state.dart';
import '../../state/update_state.dart';
import '../../bridge/bridge_settings_page.dart';
import '../common/overview_card.dart';
import '../common/search_capsule.dart';
import '../common/status_chip.dart';
import '../engine_settings/engine_settings_hub.dart';
import '../engine_settings/web_search_page.dart';
import 'media_settings_page.dart';
import '../features/feature_format.dart' show permissionName;
import '../features/permission_page.dart';
import '../features/schedules_page.dart';
import '../pets/pet_settings_page.dart';
import '../phone/phone_control_screen.dart';
import '../phone/system_actions_page.dart';
import '../plugins/plugins_screen.dart';
import '../plugins/seats/plugin_settings_tiles.dart';
import '../plugins/seats/seat_probe.dart';
import '../providers/providers_page.dart';
import '../remote/host_status.dart';
import '../remote/remote_screen.dart';
import '../shell/brand_mark.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import '../update/update_tiles.dart' show UpdateBadge;
import 'about_page.dart';
import 'appearance/appearance_page.dart';
import 'background_guide_page.dart';
import 'credential_recovery_dialog.dart';
import 'diagnostics_page.dart';
import 'interface_page.dart';
import 'language_tile.dart';
import 'notification_settings.dart';
import 'performance_page.dart';
import '../../device/device_bridge.dart';
import 'personalization_page.dart';
import 'search/settings_search_page.dart';
import 'settings_widgets.dart';
import 'help_page.dart';
import 'system_access_page.dart';

/// One hue per group on the hub: rows of a group share it.
abstract final class SettingsHues {
  static const ai = 0;
  static const abilities = 4;
  static const appearance = 1;
  static const general = 5;
  static const hosts = 6;
  static const help = 7;
}

/// Settings hub: search, the overview card (account, balance, engine), then
/// six groups by what people come to do — AI, 能力, 外观, 通用, 主机, 帮助与
/// 关于 (docs/design/settings-ia.md §4.2). Every row that opens a page says
/// where it stands; nothing here loosens a safeguard or deletes anything:
/// those live on their own pages.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key, this.rootTab = false});

  /// True inside the home shell's 设置 tab (a root page with no back key or
  /// reserved top-bar strip); false when pushed from 全部功能 / 搜索 / 网页版.
  final bool rootTab;

  void _push(BuildContext context, Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final settings = ref.watch(settingsProvider);
    final colors = DshColors.of(context);
    final notifier = ref.read(settingsProvider.notifier);
    final android = ref.watch(androidSystemFeaturesProvider);
    final ios = ref.watch(operatingSystemProvider) == 'ios';
    final uiMode = ref.watch(uiModeProvider.select((s) => s.mode));
    final host = ref.watch(activeHostProvider);
    Widget? text(String? value, {Color? color}) =>
        value == null ? null : Text(value, style: color == null ? null : TextStyle(color: color));

    // AI.
    final permission = _permissionValue(ref);
    // 手机本地引擎已删除：个性化页只剩 Agent 预设，没有可读的个人偏好行。
    final String? prefs = null;
    // 能力.
    final phone = android || ios ? ref.watch(phoneProvider) : null;
    final phoneValue = phone == null || !phone.loaded || !phone.status.ready
        ? null
        : !phone.status.enabled
        ? l10n.hubValueOff
        : (ios ? phone.status.bridgeListening : phone.status.a11y.ok)
        ? l10n.pluginsTurnedOn
        : l10n.hubValueOneStep;
    final plugins = ref.watch(installedPluginsProvider.select((s) => s.value?.length));
    // Read only once the host's settings are at hand: the hub asks for nothing.
    final search = ref.read(engineSettingsProvider.exists) ? ref.watch(engineSettingsProvider).value : null;
    final newApi = search == null
        ? null
        : search.valueOf(const FieldRef(WebSearchSettingsPage.webNs, ['searchProvider'])) == 'deepseek-search-api';
    // 通用. HarmonyOS has no battery exemption to report.
    final exempt = android ? ref.watch(batteryExemptProvider).value : null;
    // 主机.
    final ssh = ref.watch(hostsProvider.select((s) => s.ssh.length));
    final hostName = ref.watch(hostNameProvider(host)) ?? l10n.commonRemoteHost;
    // 帮助与关于.
    final update = ref.watch(appUpdateProvider);
    final newVersion = update.hasUpdate && !update.isSkipped;
    // Only a HarmonyOS vault that can't be read shows this; elsewhere it is
    // false and the section is absent.
    final credentialsUnreadable = ref.watch(credentialsUnreadableProvider).value ?? false;

    final page = AppPage.list(
      title: l10n.commonSettings,
      rootTab: rootTab,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: SearchCapsuleButton(
            key: const ValueKey('settings-search'),
            hint: l10n.searchSettingsHint,
            onTap: () => Navigator.of(context).push(SettingsSearchPage.route()),
          ),
        ),
        const SettingsOverview(),
        if (credentialsUnreadable)
          SettingsSection(
            title: l10n.harmonyCredentialsSection,
            children: [
              SettingsTile(
                title: l10n.harmonyCredentialsClear,
                subtitle: l10n.harmonyCredentialsUnreadable,
                danger: true,
                onTap: () => unawaited(confirmCredentialRecovery(context, ref)),
              ),
            ],
          ),
        SettingsSection(
          title: l10n.hubGroupAi,
          children: [
            // 兴趣推送：它现在是 home shell 的「消息」tab，这一行一键切过去（不是再 push
            // 一个同名页面）。行留着，索引条目也留着 —— 否则用户找不到，搜索也命中不了。
            SettingsTile(
              icon: AppIcons.readText,
              tint: SettingsHues.ai,
              spot: SettingsIndex.entry(SettingsPageId.digest),
              subtitle: l10n.digestPushSubtitle,
              onTap: () => _push(context, const DigestSettingsPage()),
            ),
            SettingsTile(
              icon: AppIcons.providers,
              tint: SettingsHues.ai,
              spot: SettingsIndex.entry(SettingsPageId.models),
              onTap: () => _push(context, const ProvidersPage()),
            ),
            SettingsTile(
              icon: AppIcons.permissions,
              tint: SettingsHues.ai,
              spot: SettingsIndex.entry(SettingsPageId.permission),
              value: text(permission?.$1, color: permission?.$2 == true ? colors.warning : null),
              onTap: () => _push(context, PermissionPage(sessionId: ref.read(currentSessionProvider))),
            ),
            SettingsTile(
              icon: AppIcons.profile,
              tint: SettingsHues.ai,
              spot: SettingsIndex.entry(SettingsPageId.personalization),
              value: text(prefs),
              onTap: () => _push(context, const PersonalizationPage()),
            ),
          ],
        ),
        SettingsSection(
          title: l10n.hubGroupCapabilities,
          children: [
            if (android || ios)
              SettingsTile(
                icon: AppIcons.phoneControl,
                tint: SettingsHues.abilities,
                spot: SettingsIndex.entry(SettingsPageId.phone),
                value: text(phoneValue, color: phoneValue == l10n.hubValueOneStep ? colors.warning : null),
                onTap: () => _push(context, const PhoneControlScreen()),
              )
            else
              SettingsTile(
                icon: AppIcons.phoneControl,
                tint: SettingsHues.abilities,
                spot: SettingsIndex.entry(SettingsPageId.systemActions),
                value: text(
                  ref.watch(systemActionsProvider.select((s) => s.enabled)) ? l10n.pluginsTurnedOn : l10n.hubValueOff,
                ),
                onTap: () => _push(context, const SystemActionsPage()),
              ),
            if (android)
              SettingsTile(
                icon: AppIcons.remoteHost,
                tint: SettingsHues.abilities,
                spot: SettingsIndex.entry(SettingsPageId.bridge),
                onTap: () => _push(context, const BridgeSettingsPage()),
              ),
            SettingsTile(
              icon: AppIcons.webSearch,
              tint: SettingsHues.abilities,
              spot: SettingsIndex.entry(SettingsPageId.webSearch),
              value: text(newApi == null ? null : (newApi ? l10n.engineSearchNewApiBadge : l10n.commonDefault)),
              onTap: () => _push(context, const WebSearchSettingsPage()),
            ),
            SettingsTile(
              icon: AppIcons.generateMedia,
              tint: SettingsHues.abilities,
              spot: SettingsIndex.entry(SettingsPageId.media),
              onTap: () => _push(context, const MediaSettingsPage()),
            ),
            SettingsTile(
              icon: AppIcons.automation,
              tint: SettingsHues.abilities,
              spot: SettingsIndex.entry(SettingsPageId.schedules),
              onTap: () => _push(context, const SchedulesPage()),
            ),
            SettingsTile(
              icon: AppIcons.plugin,
              tint: SettingsHues.abilities,
              spot: SettingsIndex.entry(SettingsPageId.plugins),
              value: plugins == null || plugins == 0
                  ? null
                  : Text(
                      l10n.hubValuePlugins(plugins),
                      style: AppType.tabular(Theme.of(context).textTheme.bodyMedium!),
                    ),
              onTap: () => _push(context, const PluginsScreen()),
            ),
            // The plugins' own settings sections, when the host has any.
            ...pluginSettingsTiles(ref, tint: SettingsHues.abilities),
          ],
        ),
        SettingsSection(
          title: l10n.hubSettingsAppearance,
          children: [
            const AppearanceEntryTile(tint: SettingsHues.appearance),
            SettingsSegmentTile<double>(
              icon: AppIcons.textSize,
              tint: SettingsHues.appearance,
              spot: Spots.chatTextSize,
              segments: [for (final (scale, label) in chatTextScales) PillSegment(scale, label)],
              selected: settings.chatTextScale,
              onChanged: (scale) => unawaited(notifier.setChatTextScale(scale)),
            ),
            SettingsSwitchTile(
              icon: AppIcons.foldTurns,
              tint: SettingsHues.appearance,
              spot: Spots.foldTurns,
              value: settings.foldCompletedTurns,
              onChanged: (v) => unawaited(notifier.setFoldCompletedTurns(v)),
            ),
            const PetEntryTile(tint: SettingsHues.appearance),
          ],
        ),
        SettingsSection(
          title: l10n.hubGroupGeneral,
          children: [
            SettingsTile(
              icon: AppIcons.swap,
              tint: SettingsHues.general,
              spot: SettingsIndex.entry(SettingsPageId.interface),
              value: Text(uiMode.label),
              onTap: () => _push(context, const InterfacePage()),
            ),
            const LanguageSettingsTile(tint: SettingsHues.general),
            const NotificationSettingsTile(tint: SettingsHues.general),
            const PerformanceSettingsTile(tint: SettingsHues.general),
            SettingsTile(
              icon: AppIcons.keepAlive,
              tint: SettingsHues.general,
              spot: SettingsIndex.entry(SettingsPageId.background),
              value: text(
                exempt == null ? null : (exempt ? l10n.hubValueAllowed : l10n.hubValueNeedsSetup),
                color: exempt == false ? colors.warning : null,
              ),
              onTap: () => _push(context, const BackgroundGuidePage()),
            ),
            SettingsTile(
              icon: AppIcons.systemAccess,
              tint: SettingsHues.general,
              spot: SettingsIndex.entry(SettingsPageId.systemAccess),
              onTap: () => _push(context, const SystemAccessPage()),
            ),
          ],
        ),
        SettingsSection(
          title: l10n.hubGroupHosts,
          children: [
            // 本机引擎已下线：原来的「本机引擎」行（打开 EngineScreen）不再出现，
            // 只留远程主机与当前主机的引擎参数。
            SettingsTile(
              icon: AppIcons.remoteHosts,
              tint: SettingsHues.hosts,
              spot: SettingsIndex.entry(SettingsPageId.remote),
              value: ssh == 0 ? null : Text(l10n.hubValueHosts(ssh)),
              onTap: () => _push(context, const RemoteScreen()),
            ),
            SettingsTile(
              icon: AppIcons.configure,
              tint: SettingsHues.hosts,
              spot: SettingsIndex.entry(SettingsPageId.engineParams),
              value: Text(hostName),
              onTap: () => _push(context, const EngineSettingsHubPage()),
            ),
          ],
        ),
        SettingsSection(
          title: l10n.hubGroupHelp,
          children: [
            SettingsTile(
              icon: AppIcons.question,
              tint: SettingsHues.help,
              spot: SettingsIndex.entry(SettingsPageId.help),
              onTap: () => _push(context, const HelpPage()),
            ),
            SettingsTile(
              icon: AppIcons.diagnostics,
              tint: SettingsHues.help,
              spot: SettingsIndex.entry(SettingsPageId.diagnostics),
              onTap: () => _push(context, const DiagnosticsPage()),
            ),
            SettingsTile(
              icon: AppIcons.info,
              tint: SettingsHues.help,
              spot: SettingsIndex.entry(SettingsPageId.about),
              value: newVersion
                  ? UpdateBadge(l10n.hubAboutNewVersion)
                  : Text(update.current.name, style: AppType.tabular(Theme.of(context).textTheme.bodyMedium!)),
              onTap: () => _push(context, const AboutPage()),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Center(child: BrandMark(size: 18, color: colors.textDisabled)),
        ),
      ],
    );
    // Reads which plugins sit where when the engine hasn't said yet; outside
    // the list, so it is built at once and never part of its layout.
    return Stack(
      fit: StackFit.expand,
      children: [
        page,
        const Positioned(left: 0, top: 0, child: SeatProbe()),
      ],
    );
  }

  /// 权限's value: the default for new conversations, and whether it is one
  /// that stops asking (shown in the warning colour).
  (String, bool)? _permissionValue(WidgetRef ref) {
    // 手机本地引擎已删除：新会话的默认权限只来自主机自己声明的预设。
    if (ref.watch(activeConnectionProvider).value == null) return null;
    final state = ref.watch(permissionStateProvider(null)).value;
    final value = state?.hostDefault;
    if (state == null || value == null || state.invalidDefault) return null;
    final name = state.options.where((o) => o.value == value).firstOrNull?.name;
    return (permissionName(value, name), value == 'danger-full-access' || value == 'auto');
  }
}

/// The hub's overview card: the host this app talks to and how its link is
/// doing; tapping it opens 远程主机. 手机本地引擎与账号都已删除（2026-11-26），
/// 所以卡片不再显示登录/余额，也不再带动本机引擎的页脚。
class SettingsOverview extends ConsumerWidget {
  const SettingsOverview({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final colors = DshColors.of(context);
    final active = ref.watch(activeHostProvider);
    final link = HostStatusView.ofLink(ref.watch(hostLinkStatusProvider(active)).value ?? HostLinkStatus.idle);
    final name = ref.watch(hostNameProvider(active)) ?? l10n.commonRemoteHost;
    final warn = link.tone == StatusTone.error || link.tone == StatusTone.warn;
    return OverviewCard(
      leading: OverviewGlyph(hostKindIcon(active.kind), tint: hostKindTint(active.kind)),
      title: Text(name),
      subtitle: Text(
        [l10n.commonRemoteHost, link.label].join(' · '),
        style: warn ? TextStyle(color: colors.warning) : null,
      ),
      semanticLabel: l10n.hubSettingsHostSemantics(name, link.label),
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const RemoteScreen())),
    );
  }
}
