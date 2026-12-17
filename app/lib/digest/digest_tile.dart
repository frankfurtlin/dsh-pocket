// 消息流里的一条：可选标签 + 标题 + 一段摘要。详情（要点、全文提炼、延伸阅读）
// 全部在阅读器里，列表只负责让人快速扫标题和一句结论。
//
// 标签由页面按「当天例外」决定（最多一两条，且必须存在没有标签的对照），不是
// 每条都戴一个等级；所以这里只渲染传进来的 [tag]，不自己读 item.tier。

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../ui/theme/theme.dart';
import 'digest_api.dart';
import 'digest_reader_page.dart';

class DigestTile extends StatelessWidget {
  const DigestTile({
    super.key,
    required this.item,
    this.tag,
    this.onOpen,
    this.onSeen,
    this.read = false,
  });

  final DigestItem item;

  /// 'P0' 突发 / 'P1' 重要；null 表示不标。一天里只有极少数条目有值。
  final String? tag;

  final bool read;
  final void Function(DigestItem item)? onOpen;
  final void Function(DigestItem item)? onSeen;

  void _open(BuildContext context) {
    if (onOpen case final open?) {
      open(item);
      return;
    }
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DigestReaderPage(item: item)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final summary = item.aiSummary?.tldr.trim() ?? '';
    final text = summary.isNotEmpty ? summary : item.summary.trim();
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.md),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppShape.md),
        onTapDown: item.url.isEmpty ? null : (_) => onSeen?.call(item),
        onTap: item.url.isEmpty ? null : () => _open(context),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!read)
                    Padding(
                      key: ValueKey('digest-unread-${item.id}'),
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
                  if (tag != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 1, right: 6),
                      child: _TierBadge(tier: tag!),
                    ),
                  Expanded(
                    child: Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: read ? theme.colorScheme.onSurfaceVariant : null,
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
                    color: read ? theme.colorScheme.onSurfaceVariant : theme.colorScheme.onSurface,
                    height: 1.45,
                  ),
                ),
              ],
            ],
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
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        isP0 ? context.l10n.digestTierP0 : context.l10n.digestTierP1,
        style: theme.textTheme.labelSmall?.copyWith(color: color, fontWeight: FontWeight.w600, height: 1.2),
      ),
    );
  }
}
