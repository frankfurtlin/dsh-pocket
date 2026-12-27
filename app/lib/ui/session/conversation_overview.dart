// The side panel's overview: the conversation title, its usage/step summary,
// and the six 当前对话 cards from 全部功能 that act on this conversation.

import 'package:dsh_client/dsh_client.dart' show DshPocketScope;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/chat_state.dart';
import '../../state/sessions_state.dart';
import '../../plugins/native/native_state.dart';
import '../features/current_chat_features.dart';
import '../plugins/native/native_taps.dart' show runNativeAction;
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'session_detail_page.dart';

class ConversationOverview extends ConsumerWidget {
  const ConversationOverview({super.key, required this.sessionId, this.onClose});

  final String sessionId;

  /// Closes the side panel before one of the 当前对话 cards opens its page.
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final summary = ref.watch(
      sessionsProvider.select((s) => s.value?.where((session) => session.sessionId == sessionId).firstOrNull),
    );
    // The list knows the title before the conversation has loaded.
    final title = [
      ref.watch(chatProvider(sessionId).select((s) => s.title)),
      summary?.title,
    ].map((t) => t?.trim()).firstWhere((t) => t?.isNotEmpty ?? false, orElse: () => null);
    final nativeActions = ref.watch(nativeSessionActionsProvider);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      children: [
        Text(title ?? l10n.commonNewChat, style: theme.textTheme.titleMedium),
        const SizedBox(height: 12),
        SessionHero(sessionId: sessionId, title: null, gutter: 0),
        CurrentChatFeatures(sessionId: sessionId, onBeforeOpen: onClose),
        if (nativeActions.isNotEmpty) const SizedBox(height: 8),
        // What plugins can do to this conversation, each signed with whose it is.
        for (final action in nativeActions)
          _Row(
            key: ValueKey('overview-action|${action.package}|${action.id}'),
            icon: action.icon ?? AppIcons.plugin,
            label: action.label,
            value: ref.watch(nativePluginTitleProvider(action.package)),
            onTap: () => runNativeAction(context, ref, action, scope: DshPocketScope(sessionId: sessionId)),
          ),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({super.key, required this.icon, required this.label, required this.value, this.onTap});

  final IconData icon;
  final String label;
  final String value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return Semantics(
      button: onTap != null,
      label: '$label: $value',
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        customBorder: Squircle.border(AppShape.md),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: LayoutBuilder(
            builder: (context, constraints) => Row(
              children: [
                Icon(icon, size: 18, color: muted),
                const SizedBox(width: 10),
                // A plugin's label at a large text size: it stops short of pushing the value out.
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.6),
                  child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyMedium),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: theme.textTheme.bodyMedium?.copyWith(color: muted),
                  ),
                ),
                if (onTap != null) Icon(AppIcons.expand, size: 16, color: muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
