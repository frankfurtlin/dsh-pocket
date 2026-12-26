// 设置索引的完整性：每个 SettingsPageId 都要有页面元数据，否则 SettingsTile 用
// `entry(id)` 取标题时会在真机上崩成一块灰色错误块（2026-12-13 隐私页）。

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/features/feature_catalog.dart';
import 'package:dsh_app/ui/features/schedules_page.dart';
import 'package:dsh_app/ui/settings/index/settings_pages.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final l10n = lookupL10n(AppLocale.zhCN);

  test('every settings page has metadata and a title', () {
    for (final id in SettingsPageId.values) {
      final meta = SettingsIndex.pages[id];
      expect(meta, isNotNull, reason: '$id has no SettingsPageMeta');
      expect(meta!.entry.title(l10n), isNotEmpty, reason: '$id has an empty title');
    }
  });

  test('the privacy page shared-links row resolves', () {
    final entry = SettingsIndex.entry(SettingsPageId.sharedLinks);
    expect(entry.title(l10n), l10n.remoteHostedMyLinks);
    expect(entry.page, SettingsPageId.privacy);
  });

  test('自动化任务 and 插件 are settings pages under 能力, not cards in 全部功能', () {
    final auto = SettingsIndex.entry(SettingsPageId.schedules);
    expect(auto.title(l10n), l10n.catalogSchedules);
    expect(SettingsIndex.path(auto, l10n), [l10n.commonSettings, l10n.hubGroupCapabilities, l10n.catalogSchedules]);
    expect(settingsPageForLink('schedules'), isA<SchedulesPage>());

    final plugin = SettingsIndex.entry(SettingsPageId.plugins);
    expect(plugin.title(l10n), l10n.hubPlugins);
    expect(SettingsIndex.path(plugin, l10n), [l10n.commonSettings, l10n.hubGroupCapabilities, l10n.hubPlugins]);

    final cards = featureSections.expand((section) => section.items).map((item) => item.id).toList();
    expect(cards, isNot(contains('schedules')));
    expect(cards, isNot(contains('plugins')));
    final pluginGroup = featureSections.singleWhere((section) => section.id == pluginFeatureSection);
    expect(pluginGroup.items.map((item) => item.id), ['cordis', 'agent-team', 'cot-translation', 'voice-input']);
  });
}
