// 消息流里的一条：可选标签 + 标题 + 一段摘要。详情（要点、全文提炼、延伸阅读）
// 全部在阅读器里，列表只负责让人快速扫标题和一句结论。
//
// 标签由页面按「当天例外」决定（最多一两条，且必须存在没有标签的对照），不是
// 每条都戴一个等级；所以这里只渲染传进来的 [tag]，不自己读 item.tier。

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../ui/theme/theme.dart';
import 'digest_api.dart';
import 'digest_reader_page.dart';

class DigestTile extends StatefulWidget {
  const DigestTile({super.key, required this.item, this.tag, this.onOpen, this.onMarkRead, this.read = false});

  final DigestItem item;

  /// 'P0' 突发 / 'P1' 重要；null 表示不标。一天里只有极少数条目有值。
  final String? tag;

  /// 只有从条目最右侧向左滑过阈值才会调用；普通轻触只打开阅读器。
  final void Function(DigestItem item)? onMarkRead;

  final bool read;
  final void Function(DigestItem item)? onOpen;

  @override
  State<DigestTile> createState() => _DigestTileState();
}

class _DigestTileState extends State<DigestTile> {
  /// 从最右侧这一小段开始左滑才算；中间左滑不抢页面的其他手势。
  static const _edgeZone = 84.0;
  static const _readDistance = 40.0;

  bool _dragging = false;
  double _distance = 0;

  void _startDrag(DragStartDetails details, double width) {
    if (widget.read || widget.onMarkRead == null) return;
    _dragging = width > 0 && details.localPosition.dx >= width - _edgeZone;
    _distance = 0;
  }

  void _updateDrag(DragUpdateDetails details) {
    if (!_dragging) return;
    _distance = (_distance - details.delta.dx).clamp(0, double.infinity);
  }

  void _endDrag(DragEndDetails details) {
    if (!_dragging) return;
    final triggered = _distance >= _readDistance;
    _dragging = false;
    _distance = 0;
    if (triggered && !widget.read) {
      HapticFeedback.selectionClick();
      widget.onMarkRead?.call(widget.item);
    }
  }

  void _cancelDrag() {
    _dragging = false;
    _distance = 0;
  }

  void _open(BuildContext context) {
    if (widget.onOpen case final open?) {
      open(widget.item);
      return;
    }
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DigestReaderPage(item: widget.item)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final summary = widget.item.aiSummary?.tldr.trim() ?? '';
    final text = summary.isNotEmpty ? summary : widget.item.summary.trim();
    final canMarkRead = !widget.read && widget.onMarkRead != null;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.hasBoundedWidth ? constraints.maxWidth : 360.0;
        return Semantics(
          customSemanticsActions: canMarkRead
              ? {CustomSemanticsAction(label: l10n.digestMarkRead): () => widget.onMarkRead!(widget.item)}
              : null,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: canMarkRead ? (d) => _startDrag(d, width) : null,
            onHorizontalDragUpdate: canMarkRead ? _updateDrag : null,
            onHorizontalDragEnd: canMarkRead ? _endDrag : null,
            onHorizontalDragCancel: canMarkRead ? _cancelDrag : null,
            child: Padding(
              padding: const EdgeInsets.only(bottom: AppSpace.md),
              child: InkWell(
                borderRadius: BorderRadius.circular(AppShape.md),
                onTap: widget.item.url.isEmpty ? null : () => _open(context),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (!widget.read)
                            Padding(
                              key: ValueKey('digest-unread-${widget.item.id}'),
                              padding: const EdgeInsets.only(top: 7, right: 8),
                              child: Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(color: theme.colorScheme.primary, shape: BoxShape.circle),
                              ),
                            ),
                          if (widget.tag != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 1, right: 6),
                              child: _TierBadge(tier: widget.tag!),
                            ),
                          Expanded(
                            child: Text(
                              widget.item.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: widget.read ? theme.colorScheme.onSurfaceVariant : null,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (text.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          text,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: widget.read ? theme.colorScheme.onSurfaceVariant : theme.colorScheme.onSurface,
                            height: 1.45,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _TierBadge extends StatelessWidget {
  const _TierBadge({required this.tier});

  final String tier;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isP0 = tier == 'P0';
    final color = isP0 ? theme.colorScheme.error : DshColors.of(context).warning;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(4)),
      child: Text(
        isP0 ? context.l10n.digestTierP0 : context.l10n.digestTierP1,
        style: theme.textTheme.labelSmall?.copyWith(color: color, fontWeight: FontWeight.w600, height: 1.2),
      ),
    );
  }
}
