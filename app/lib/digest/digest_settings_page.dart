import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../ui/settings/index/spots.dart';
import '../ui/settings/settings_widgets.dart';
import '../ui/shell/page_frame.dart';
import 'digest_api.dart';
import 'digest_sources_page.dart';

/// 设置 › 兴趣推送：总开关、推送说明和订阅源入口。消息页不再有开关和标题。
class DigestSettingsPage extends StatefulWidget {
  const DigestSettingsPage({super.key});

  @override
  State<DigestSettingsPage> createState() => _DigestSettingsPageState();
}

class _DigestSettingsPageState extends State<DigestSettingsPage> {
  bool _enabled = true;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    DigestApi.enabled().then((value) {
      if (mounted) {
        setState(() {
          _enabled = value;
          _loading = false;
        });
      }
    }).catchError((_) {
      if (mounted) setState(() => _loading = false);
    });
  }

  Future<void> _toggle(bool value) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _enabled = value;
    });
    try {
      await DigestApi.setEnabled(value);
    } catch (_) {
      if (mounted) setState(() => _enabled = !value);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AppPage.list(
      title: l10n.digestPushTitle,
      children: [
        SettingsSection(
          children: [
            SettingsSwitchTile(
              title: l10n.digestPushTitle,
              subtitle: l10n.digestPushSubtitle,
              value: _enabled,
              onChanged: _loading || _saving ? null : _toggle,
            ),
          ],
        ),
        SettingsSection(
          children: [
            SettingsTile(
              spot: SettingsIndex.entry(SettingsPageId.digestSources),
              subtitle: l10n.digestSourcesSubtitle,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const DigestSourcesPage()),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
