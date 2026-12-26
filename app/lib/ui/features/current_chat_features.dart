// The 当前对话 group of 全部功能, shown as cards in the conversation side panel.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/tile_grid.dart';
import 'feature_cards.dart';
import 'feature_catalog.dart';
import 'feature_open.dart';

/// The ten 当前对话 cards: each acts on [sessionId], the conversation the
/// side panel is open over. [onBeforeOpen] closes the panel before the card's
/// page or flow takes over.
class CurrentChatFeatures extends ConsumerWidget {
  const CurrentChatFeatures({super.key, required this.sessionId, this.onBeforeOpen, this.padding = EdgeInsets.zero});

  final String sessionId;
  final VoidCallback? onBeforeOpen;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return TileGrid(
      padding: padding,
      children: [
        for (final item in currentChatFeatures)
          FeatureTileFor(
            key: ValueKey('current-chat-${item.id}'),
            item: item,
            onOpen: () {
              onBeforeOpen?.call();
              openFeatureItem(context, ref, item, sessionId);
            },
          ),
      ],
    );
  }
}
