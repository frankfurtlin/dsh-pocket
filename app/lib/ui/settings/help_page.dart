// 使用帮助: a short, curated tour of what DSH Pocket does. It replaced the
// 「问 AI」 row (2026-12-13): the answers belong in the app, not in a chat, and
// the page has to be updated with every release — keep each section to a few
// sentences so it stays readable on a phone.

import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../state/app_info.dart';
import '../shell/page_frame.dart';
import '../theme/theme.dart';
import 'settings_widgets.dart';

class HelpPage extends StatelessWidget {
  const HelpPage({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final sections = <(String, String)>[
      (l10n.helpConnectTitle, l10n.helpConnectBody),
      (l10n.helpChatTitle, l10n.helpChatBody),
      (l10n.helpTerminalTitle, l10n.helpTerminalBody),
      (l10n.helpPhoneTitle, l10n.helpPhoneBody),
      (l10n.helpDigestTitle, l10n.helpDigestBody),
      (l10n.helpPluginsTitle, l10n.helpPluginsBody),
      (l10n.helpModelsTitle, l10n.helpModelsBody),
      (l10n.helpLookTitle, l10n.helpLookBody),
      (l10n.helpSystemTitle, l10n.helpSystemBody),
    ];
    return AppPage.list(
      title: l10n.askAiHelpTitle,
      children: [
        SettingsSection(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Text(
                l10n.helpIntro,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.6),
              ),
            ),
          ],
        ),
        for (final (title, body) in sections)
          SettingsSection(
            title: title,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: Text(body, style: theme.textTheme.bodyMedium?.copyWith(height: 1.6)),
              ),
            ],
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
          child: Text(
            '${l10n.helpFooter} · ${AppInfo.version}',
            textAlign: TextAlign.center,
            style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
          ),
        ),
      ],
    );
  }
}
