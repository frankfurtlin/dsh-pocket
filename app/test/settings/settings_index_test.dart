// 设置索引的完整性：每个 SettingsPageId 都要有页面元数据，否则 SettingsTile 用
// `entry(id)` 取标题时会在真机上崩成一块灰色错误块。

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/features/feature_catalog.dart';
import 'package:dsh_app/ui/features/schedules_page.dart';
import 'package:dsh_app/ui/settings/index/settings_pages.dart';
import 'package:dsh_app/ui/settings/search/settings_search.dart';
import 'package:dsh_app/ui/share_hosted/hosted_links_page.dart';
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

  test('the removed privacy page has no entry or deep link; shared links stay reachable', () {
    expect(SettingsIndex.pageForLink('privacy'), isNull);
    expect(SettingsIndex.linkIds, isNot(contains('privacy')));
    expect(settingsPageForLink('privacy'), isNull);
    expect(settingsPageForLink('shared-links'), isA<HostedLinksPage>());
  });

  test('settings search still finds the shared links page', () {
    for (final query in ['我的分享链接', 'My shared links']) {
      final hits = searchSettings(
        query,
        spots: SettingsIndex.spots,
        features: featureSections,
        zh: l10n,
        en: lookupL10n(AppLocale.en),
      );
      expect(hits.map((hit) => hit.spot?.opens), contains(SettingsPageId.sharedLinks), reason: query);
    }
  });

  test('chat log upload is on the engine settings page', () {
    final spot = SettingsIndex.spot('chat-log-upload')!;
    expect(spot.page, SettingsPageId.engineParams);
    expect(spot.title(l10n), l10n.engineChatLogUpload);
    expect(SettingsIndex.forField('session-log-deepseek', ['enabled']), same(spot));
    expect(SettingsIndex.path(spot, l10n), [l10n.commonSettings, l10n.hubGroupHosts, l10n.engineSettingsTitle]);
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
