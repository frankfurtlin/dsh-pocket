// 消息 tab, slice 1: a placeholder for 兴趣推送 (the digest feed), which slice 2
// puts in its place. It is a root page like the chat, not a pushed one, so it
// lives on the wallpaper with no app bar of its own.

import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../ui/theme/app_icons.dart';
import '../ui/theme/theme.dart';

/// 「消息」: what the middle tab shows until the feed itself lands.
class DigestTabPlaceholder extends StatelessWidget {
  const DigestTabPlaceholder({super.key});

  /// The page's key (tests tell it from the bar's own 「消息」 label).
  static const pageKey = ValueKey('home-tab-messages-page');

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Center(
      key: pageKey,
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(AppIcons.readText, size: 32, color: DshColors.of(context).textTertiary),
            const SizedBox(height: AppSpace.md),
            Semantics(
              header: true,
              child: Text(l10n.shellTabMessages, style: theme.textTheme.titleLarge),
            ),
            const SizedBox(height: AppSpace.sm),
            Text(
              l10n.shellTabMessagesHint,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
