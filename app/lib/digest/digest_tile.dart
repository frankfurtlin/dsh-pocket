// 一条推送内容（消息页一条流里的卡片）。排法跟着主机给没给 AI 摘要分两种：
//
//   - 有 `aiSummary`：原文标题（两行以内，先认出「这是什么」）→ tldr（正文色，
//     1.5 行高）→ 要点前三条（行首一个「· 」，小一档字号、次要色）→ 最后一行
//     元信息「来源 · 日期 · N 个要点」。摘要已经是中文，看一眼就知道讲什么，
//     不用先点进去、也不用再翻一遍；
//   - 没有 `aiSummary`：退回原来的排法（标题 + 原文摘要 + 来源 / 标签 / 日期），
//     不留空白，也不为了新排法把老数据摆成半成品。
//
// 层级只靠字号、字重、颜色和留白：没有 emoji、没有花括号装饰、没有渐变大色块。
// 点开在 App 内读（[DigestReaderPage]：先给摘要，点「阅读原文」才加载网页）；
// 没有链接的条目不可点。两处页面用的是同一个卡片，换去处只改这里。
//
// 左右内边距不归卡片：页面自己的栅格说了算（消息页是 `AppSpace.gutter`），
// 卡片只负责同一条目内部的间距。这样开关行和卡片文字在同一条竖线上，卡片被
// 点开的水波纹也不会顶到屏幕边。

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../ui/theme/theme.dart';
import 'digest_api.dart';
import 'digest_reader_page.dart';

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

class DigestTile extends StatelessWidget {
  const DigestTile({super.key, required this.item, this.onOpen, this.onSeen, this.read = false});

  final DigestItem item;

  /// 读过没有（[DigestPage] 打开过阅读器就算读过）：未读时标题前有一个小圆点，
  /// 读过的标题降一档颜色。是否已读只影响这一处，不删不改内容。
  final bool read;

  /// 点开这一条的去处。默认在 App 内打开（[DigestReaderPage]）；测试或别处想
  /// 换一个去处就传这个（收到的仍是本条内容）。没有 url 的条目永远不回调。
  final void Function(DigestItem item)? onOpen;

  /// 手指按下就算「看过」：不等阅读器起来、更不用读原文。列表页用它清未读点。
  final void Function(DigestItem item)? onSeen;

  /// 卡片上最多摆几条要点。多出来的在阅读器的摘要卡里看全。
  static const maxPoints = 3;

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
    final summary = item.aiSummary;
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
              // 原文标题是「这是什么」的锚点，摘要说的都是它。
              // 未读：标题前一个 7px 的圆点（正文色系里唯一的强调色）；读过：标题
              // 降为次要色，一眼能和未读分开，但不至于像禁用。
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
                  if (item.tier == 'P0' || item.tier == 'P1')
                    Padding(
                      padding: const EdgeInsets.only(top: 1, right: 6),
                      child: _TierBadge(tier: item.tier),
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
              if (summary == null || summary.isEmpty)
                ..._original(theme)
              else
                ..._summarized(context, summary),
            ],
          ),
        ),
      ),
    );
  }

  /// 没有 AI 摘要：标题 + 原文摘要 + 来源 / 标签 / 日期，和改版前一模一样。
  List<Widget> _original(ThemeData theme) => [
    if (item.summary.isNotEmpty) ...[
      const SizedBox(height: 6),
      Text(item.summary, maxLines: 3, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
    ],
    const SizedBox(height: 8),
    Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        if (item.source.isNotEmpty) DigestChip(label: item.source),
        for (final tag in item.tags.take(2)) DigestChip(label: tag),
        if (item.publishedAt.length >= 10) DigestChip(label: item.publishedAt.substring(0, 10)),
      ],
    ),
  ];

  /// 有 AI 摘要：tldr、要点前三条、一行元信息。
  List<Widget> _summarized(BuildContext context, DigestAiSummary summary) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final points = summary.points.take(maxPoints).toList(growable: false);
    // tldr 缺席但要点在：要点自己会说话，不硬塞原文摘要。两样都没有（只有
    // why）时退回原文摘要，卡片不至于只剩标题和一行元信息。
    final lead = summary.tldr.isNotEmpty ? summary.tldr : (points.isEmpty ? item.summary : '');
    final meta = [
      if (item.source.isNotEmpty) item.source,
      if (item.publishedAt.length >= 10) item.publishedAt.substring(0, 10),
      // 总条数，不是摆出来的三条：阅读器里是全部。
      if (summary.points.isNotEmpty) context.l10n.digestSummaryPointCount(summary.points.length),
    ].join(' · ');
    return [
      if (lead.isNotEmpty) ...[
        const SizedBox(height: AppSpace.sm),
        Text(lead, style: theme.textTheme.bodyMedium?.copyWith(height: 1.5)),
      ],
      if (points.isNotEmpty) ...[
        const SizedBox(height: AppSpace.sm),
        for (final (index, point) in points.indexed)
          Padding(
            padding: EdgeInsets.only(top: index == 0 ? 0 : AppSpace.xs),
            child: _Point(point, color: theme.colorScheme.onSurfaceVariant),
          ),
      ],
      if (meta.isNotEmpty) ...[
        const SizedBox(height: AppSpace.md),
        Text(meta, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
      ],
    ];
  }
}

/// 一条要点：行首的「· 」和正文分开摆，换行后对齐在正文起点（不是顶到行首）。
class _Point extends StatelessWidget {
  const _Point(this.text, {required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(color: color, height: 1.5);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('· ', style: style),
        Expanded(child: Text(text, style: style)),
      ],
    );
  }
}

class DigestChip extends StatelessWidget {
  const DigestChip({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Text(label, style: theme.textTheme.labelSmall),
      ),
    );
  }
}
