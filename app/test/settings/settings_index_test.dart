// 设置索引的完整性：每个 SettingsPageId 都要有页面元数据，否则 SettingsTile 用
// `entry(id)` 取标题时会在真机上崩成一块灰色错误块（2026-12-13 隐私页）。

import 'package:dsh_app/l10n/l10n.dart';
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
}
