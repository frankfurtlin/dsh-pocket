// 消息流里的一条：可选标签 + 标题 + 一段摘要。详情（要点、全文提炼、延伸阅读）
// 全部在阅读器里，列表只负责让人快速扫标题和一句结论。
//
// 标签由页面按「当天例外」决定（最多一两条，且必须存在没有标签的对照），不是
// 每条都戴一个等级；所以这里只渲染传进来的 [tag]，不自己读 item.tier。
//
// 已读手势：轻触条目进入阅读器并标已读；在条目上向左滑会从右侧滑出操作区
// （QQ 式）——未读显示「已读」，已读显示「取消已读」，必须再点按钮才生效。
// 右上角分享：复制 AI 摘要第一段 + 原文链接，再唤起系统分享，不改已读。

import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../ui/theme/app_icons.dart';
import '../ui/theme/theme.dart';
import 'digest_api.dart';
import 'digest_reader_page.dart';
import 'digest_share.dart';

/// 一列消息共用：一次只展开一行的右侧操作区，打开新行时让旧行收回去。
class DigestSwipeGroup extends ChangeNotifier {
  Object? _open;

  bool isOpen(Object row) => identical(_open, row);

  void openRow(Object row) {
    if (identical(_open, row)) return;
    _open = row;
    notifyListeners();
  }

  void closeRow(Object row) {
    if (identical(_open, row)) _open = null;
  }
}

class DigestTile extends StatefulWidget {
  const DigestTile({
    super.key,
    required this.item,
    this.tag,
    this.onOpen,
    this.onMarkRead,
    this.onMarkUnread,
    this.swipeGroup,
    this.read = false,
  });

  final DigestItem item;

  /// 'P0' 突发 / 'P1' 重要；null 表示不标。普通源一天里只有极少数条目有值，
  /// GitHub Trending 热榜是例外（由页面每天全部传入 'P1'）。
  final String? tag;

  final bool read;
  final void Function(DigestItem item)? onOpen;
  final void Function(DigestItem item)? onMarkRead;
  final void Function(DigestItem item)? onMarkUnread;

  /// 同一列表的条目传同一个组：左滑新条目时旧的会自动收起。
  final DigestSwipeGroup? swipeGroup;

  @override
  State<DigestTile> createState() => _DigestTileState();
}

class _DigestTileState extends State<DigestTile> with SingleTickerProviderStateMixin {
  static const _actionWidth = 88.0;

  late final AnimationController _reveal = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  );
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    widget.swipeGroup?.addListener(_onGroupChanged);
  }

  @override
  void didUpdateWidget(covariant DigestTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.swipeGroup, widget.swipeGroup)) {
      oldWidget.swipeGroup?.removeListener(_onGroupChanged);
      oldWidget.swipeGroup?.closeRow(this);
      widget.swipeGroup?.addListener(_onGroupChanged);
    }
  }

  @override
  void dispose() {
    widget.swipeGroup
      ?..removeListener(_onGroupChanged)
      ..closeRow(this);
    _reveal.dispose();
    super.dispose();
  }

  void _onGroupChanged() {
    final group = widget.swipeGroup;
    if (group != null && !group.isOpen(this) && _reveal.value > 0) {
      _reveal.animateTo(0, curve: Curves.easeOutCubic);
    }
  }

  void _startDrag(DragStartDetails details) {
    _dragging = true;
    widget.swipeGroup?.openRow(this);
  }

  void _updateDrag(DragUpdateDetails details) {
    if (!_dragging) return;
    _reveal.value = (_reveal.value - details.delta.dx / _actionWidth).clamp(0.0, 1.0);
  }

  void _endDrag(DragEndDetails details) {
    if (!_dragging) return;
    _dragging = false;
    final velocity = details.velocity.pixelsPerSecond.dx;
    final shouldOpen = velocity < -250 || (velocity <= 250 && _reveal.value >= 0.35);
    if (shouldOpen) {
      widget.swipeGroup?.openRow(this);
      HapticFeedback.selectionClick();
      _reveal.animateTo(1, curve: Curves.easeOutCubic);
    } else {
      widget.swipeGroup?.closeRow(this);
      _reveal.animateTo(0, curve: Curves.easeOutCubic);
    }
  }

  void _cancelDrag() {
    _dragging = false;
    widget.swipeGroup?.closeRow(this);
    _reveal.animateTo(0, curve: Curves.easeOutCubic);
  }

  void _close() {
    widget.swipeGroup?.closeRow(this);
    _reveal.animateTo(0, curve: Curves.easeOutCubic);
  }

  void _invokeAction() {
    if (widget.read) {
      widget.onMarkUnread?.call(widget.item);
    } else {
      widget.onMarkRead?.call(widget.item);
    }
  }

  void _triggerAction() {
    HapticFeedback.selectionClick();
    _close();
    _invokeAction();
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
    final colors = DshColors.of(context);
    final summary = widget.item.aiSummary?.tldr.trim() ?? '';
    final text = summary.isNotEmpty ? summary : widget.item.summary.trim();
    final hasAction = (widget.read ? widget.onMarkUnread : widget.onMarkRead) != null;
    final actionLabel = widget.read ? l10n.digestMarkUnread : l10n.digestMarkRead;
    final actionColor = widget.read ? colors.warning : theme.colorScheme.primary;
    final onAction = widget.read ? colors.onWarning : theme.colorScheme.onPrimary;
    return Semantics(
      customSemanticsActions: hasAction ? {CustomSemanticsAction(label: actionLabel): _invokeAction} : null,
      child: Padding(
        padding: const EdgeInsets.only(bottom: AppSpace.md),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppShape.md),
          child: AnimatedBuilder(
            animation: _reveal,
            builder: (context, _) {
              final value = _reveal.value;
              final open = value > 0;
              return Stack(
                children: [
                  if (open && hasAction)
                    Positioned(
                      top: 0,
                      bottom: 0,
                      right: 0,
                      width: _actionWidth,
                      child: Material(
                        color: actionColor,
                        child: InkWell(
                          key: ValueKey('digest-swipe-action-${widget.item.id}'),
                          onTap: _triggerAction,
                          child: Center(
                            child: Text(
                              actionLabel,
                              maxLines: 1,
                              style: theme.textTheme.labelLarge?.copyWith(color: onAction, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ),
                      ),
                    ),
                  Transform.translate(
                    offset: Offset(-value * _actionWidth, 0),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragStart: hasAction ? _startDrag : null,
                      onHorizontalDragUpdate: hasAction ? _updateDrag : null,
                      onHorizontalDragEnd: hasAction ? _endDrag : null,
                      onHorizontalDragCancel: hasAction ? _cancelDrag : null,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(AppShape.md),
                        onTap: widget.item.url.isEmpty && !open
                            ? null
                            : () {
                                if (_reveal.value > 0) {
                                  _close();
                                  return;
                                }
                                _open(context);
                              },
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
                                        decoration: BoxDecoration(
                                          color: theme.colorScheme.primary,
                                          shape: BoxShape.circle,
                                        ),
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
                                  const SizedBox(width: 4),
                                  IconButton(
                                    key: ValueKey('digest-share-${widget.item.id}'),
                                    tooltip: l10n.commonShare,
                                    onPressed: () {
                                      HapticFeedback.lightImpact();
                                      unawaited(shareDigestItem(context, widget.item));
                                    },
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                                    visualDensity: VisualDensity.compact,
                                    iconSize: 18,
                                    color: theme.colorScheme.onSurfaceVariant,
                                    icon: const Icon(AppIcons.share),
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
                                    color: widget.read
                                        ? theme.colorScheme.onSurfaceVariant
                                        : theme.colorScheme.onSurface,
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
                ],
              );
            },
          ),
        ),
      ),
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
