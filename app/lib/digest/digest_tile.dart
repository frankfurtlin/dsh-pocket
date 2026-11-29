// 一条推送内容（发现页和历史页共用的卡片）：标题、摘要、来源/标签/日期。
// 点开在 App 内读（[DigestReaderPage]），不再把系统浏览器推上来；没有链接的
// 条目不可点。两处页面用的是同一个卡片，换去处只改这里。

import 'package:flutter/material.dart';

import 'digest_api.dart';
import 'digest_reader_page.dart';

class DigestTile extends StatelessWidget {
  const DigestTile({super.key, required this.item, this.onOpen});

  final DigestItem item;

  /// 点开这一条的去处。默认在 App 内打开（[DigestReaderPage]）；测试或别处想
  /// 换一个去处就传这个（收到的仍是本条内容）。没有 url 的条目永远不回调。
  final void Function(DigestItem item)? onOpen;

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
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: item.url.isEmpty ? null : () => _open(context),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(item.title, style: theme.textTheme.titleSmall),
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
            ],
          ),
        ),
      ),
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
