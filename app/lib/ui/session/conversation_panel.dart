// The side panel with a conversation open: its first-screen overview and the
// six 当前对话 feature cards. The 信息/插件 tabs, the workspace/model/host rows,
// the section heading, the removed cards and the foot shortcuts are gone; this
// panel always shows 信息. Everything else stays on the page behind the title.

import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../theme/app_icons.dart';
import 'conversation_overview.dart';
import 'session_detail_page.dart';

class ConversationPanel extends StatelessWidget {
  const ConversationPanel({super.key, required this.sessionId, this.onClose});

  final String sessionId;

  /// Closes this side panel before a 当前对话 card takes over the screen.
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 8),
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: _Key(
              key: const ValueKey('pane-open-full'),
              icon: AppIcons.openExternal,
              label: l10n.shellPanelOpenFull,
              onTap: () => SessionDetailPage.open(context, sessionId),
            ),
          ),
        ),
        Expanded(
          // Not the chat's scroll controller, which a tap on the status bar goes to.
          child: PrimaryScrollController.none(
            child: ConversationOverview(sessionId: sessionId, onClose: onClose),
          ),
        ),
      ],
    );
  }
}

class _Key extends StatelessWidget {
  const _Key({super.key, required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: Tooltip(
        message: label,
        child: InkResponse(
          onTap: onTap,
          radius: 22,
          child: SizedBox.square(dimension: 40, child: Icon(icon, size: 20, color: colors.onSurfaceVariant)),
        ),
      ),
    );
  }
}
