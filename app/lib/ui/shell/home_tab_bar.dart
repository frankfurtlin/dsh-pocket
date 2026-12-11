// The phone shell's level-1 tabs: 对话 / 消息 / 设置 in one glass bar over the
// bottom of the page. From 840dp the shell keeps its level-1 navigation on the
// rail instead, so HomeShell only shows this under 840dp.
//
// ```
//  ┌───────────────────────────────────┐
//  │   ◉ 对话      ▤ 消息      ⚙ 设置   │
//  └───────────────────────────────────┘
// ```
//
// It floats like the header's keys and the composer, 12 in from the edges (plus
// the cutout on a phone on its side), 8 over the system inset. The selected tab
// wears the accent (the same colour the header's lit keys use) on a tinted
// stadium; the others are the ordinary secondary ink.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/home_tab_state.dart';
import '../common/pressable.dart';
import '../common/side_insets.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';

/// A tab's glyph and name, by the roles `AppIcons` names them for.
extension HomeTabLook on HomeTab {
  IconData get icon => switch (this) {
    HomeTab.chats => AppIcons.chat,
    HomeTab.messages => AppIcons.readText,
    HomeTab.settings => AppIcons.settings,
  };

  String label(L10n l10n) => switch (this) {
    HomeTab.chats => l10n.shellTabChats,
    HomeTab.messages => l10n.shellTabMessages,
    HomeTab.settings => l10n.shellTabSettings,
  };
}

/// The bottom bar: three tabs, the chosen one in the accent, the rest quiet.
class HomeTabBar extends ConsumerWidget {
  const HomeTabBar({super.key});

  /// The bar's glass height, above its own padding.
  static const height = 56.0;

  /// Space between the bar and the system inset below it, and over the bar to
  /// the page content.
  static const gap = 8.0;

  /// What the page gives up at the bottom while the bar shows: the bar and the
  /// space over it. The chat composer adds the system inset itself, so the two
  /// line up exactly (see HomeShell).
  static const barHeight = height + gap;

  /// The widest the bar gets: on an 800dp window (an open foldable) it stays a
  /// readable strip instead of stretching edge to edge.
  static const maxWidth = 520.0;

  static const barKey = ValueKey('home-tab-bar');

  /// One tab's key (the whole item, not its glyph).
  static Key keyFor(HomeTab tab) => ValueKey('home-tab-${tab.name}');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(homeTabProvider);
    final padding = MediaQuery.paddingOf(context);
    // On its side a phone reports the cutout on one edge only: clear it on both.
    final inset = sideInsetFor(padding);
    return Padding(
      padding: EdgeInsets.fromLTRB(12 + inset, 0, 12 + inset, padding.bottom + gap),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: maxWidth),
          child: GlassSurface(
            key: barKey,
            tier: GlassTier.chrome,
            borderRadius: AppShape.radiusLg,
            child: SizedBox(
              height: height,
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Row(
                  children: [
                    for (final tab in HomeTab.values)
                      Expanded(
                        child: _TabItem(
                          tab: tab,
                          selected: tab == selected,
                          onTap: () => ref.read(homeTabProvider.notifier).select(tab),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One tab: glyph over its name, the selected pair in the accent.
class _TabItem extends StatelessWidget {
  const _TabItem({required this.tab, required this.selected, required this.onTap});

  final HomeTab tab;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final label = tab.label(context.l10n);
    final accent = colors.primary;
    final quiet = colors.onSurfaceVariant;
    final onSelected = selected ? accent : quiet;
    final style = theme.textTheme.labelSmall!.copyWith(
      fontSize: 11,
      height: 1.15,
      letterSpacing: 0.2,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
      color: onSelected,
    );
    return Semantics(
      key: HomeTabBar.keyFor(tab),
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      label: label,
      onTap: onTap,
      // The two words below repeat the label: one node, one name.
      excludeSemantics: true,
      child: Pressable(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppMotion.quick),
          curve: AppMotion.std,
          margin: const EdgeInsets.symmetric(horizontal: 2),
          decoration: ShapeDecoration(
            // Dark glass lifts the accent a touch more to read as selected.
            color: selected
                ? accent.withValues(alpha: theme.brightness == Brightness.dark ? 0.22 : 0.12)
                : Colors.transparent,
            shape: const StadiumBorder(),
          ),
          // Large system text grows the glyph row no wider than the bar's
          // height: the name still reads, and the icon never clips.
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.3,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(tab.icon, size: 22, color: onSelected),
                const SizedBox(height: 2),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(label, maxLines: 1, softWrap: false, style: style),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
