// Six of the ten 当前对话 cards from 全部功能, shown in the conversation side
// panel after trimming its entries.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/tile_grid.dart';
import 'feature_cards.dart';
import 'feature_catalog.dart';
import 'feature_open.dart';

/// The six 当前对话 cards kept in the side panel: each acts on [sessionId],
/// the conversation the panel is open over. [onBeforeOpen] closes the panel
/// before the card's page takes over. 导出对话日志, 计划与目标, 子代理 and
/// 引用文件和对话 stay in 全部功能 only.
class CurrentChatFeatures extends ConsumerWidget {
  const CurrentChatFeatures({super.key, required this.sessionId, this.onBeforeOpen, this.padding = EdgeInsets.zero});

  /// In the catalogue's order: 对话详情, 产出的文件, 文件, 终端, 后台任务, 技能.
  static const cardIds = ['session-detail', 'artifacts', 'files', 'terminal', 'jobs', 'skills'];

  final String sessionId;
  final VoidCallback? onBeforeOpen;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return TileGrid(
      padding: padding,
      children: [
        for (final item in currentChatFeatures.where((item) => cardIds.contains(item.id)))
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
