// 阅读器盖在网页上的那一层：顶部固定的「原文 / 译文」切换，下面是一块一块的
// 译文（可滚动、可选可复制）。取正文、发翻译、命中缓存都在
// [DigestReaderPage]；这里只画。
//
// 「按块画」是这个文件存在的理由：抽取脚本给出每块的类型（标题 / 段落 / 列表项 /
// 引用 / 代码 / 图注 / 表格单元格），这里按类型给样式，译文才读起来像原文那篇
// 文章，而不是一坨等宽段落。块级结构也不进缓存，所以每次打开都是当次网页的结构。
//
// 逐块而不是整页一整块：长文里某一块没译出来时，只有那一块保留原文并标上「未译」，
// 其余照常是译文；「复制译文」复制的就是屏上这份文字（列表项连 `• ` 一起复制，
// 没译出来的那几块是原文）。

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/l10n.dart';
import '../ui/theme/app_icons.dart';
import '../ui/theme/theme.dart';
import 'digest_blocks.dart';
import 'pocket_translation.dart';

/// 阅读器当前在看的视图。
enum DigestReadingView { original, translation }

class DigestTranslationView extends StatelessWidget {
  const DigestTranslationView({
    super.key,
    required this.view,
    required this.run,
    required this.running,
    required this.done,
    required this.total,
    required this.error,
    required this.onView,
    required this.onRetry,
    this.topInset = 0,
  });

  /// 第 [index] 块的那个控件；测试用它按顺序找块。
  static Key blockKey(int index) => ValueKey<String>('digest.block.$index');

  /// 当前视图；顶栏那个切换按它高亮。
  final DigestReadingView view;

  /// 最近一次翻译的结果（运行中也保留上一份，切回译文不用重译）。
  final PocketTranslationRun? run;

  final bool running;

  /// 已译 / 共多少块（运行中显示进度）。
  final int done;
  final int total;

  /// 整页失败时的一句话；null 表示没有整页失败。
  final String? error;

  final ValueChanged<DigestReadingView> onView;
  final VoidCallback onRetry;

  /// 顶栏（状态栏 + 玻璃按钮行）的高度：内容从它下面开始，别被顶栏盖住。
  final double topInset;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final run = this.run;
    final failed = run?.failed ?? const <int>{};
    final blocks = run?.blocks ?? const <DigestBlock>[];
    final texts = run?.texts ?? const <String>[];
    // 列表项的 `• ` / `1. ` 在这里一次算好：编号要跨块（同一张列表连续数下去），
    // 单项自己算不出来。
    final markers = _listItemMarkers(blocks);
    final nothing = run == null || run.isEmpty || run.allFailed;

    // opaque：整层挡住下面的网页，别让手指拖到看不见的页面上；子控件照常收事件。
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) {},
      child: ColoredBox(
        color: theme.colorScheme.surface,
        child: Padding(
          padding: EdgeInsets.only(top: topInset),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Header(
                view: view,
                running: running,
                done: done,
                total: total,
                error: error,
                partial: run?.partial ?? false,
                failedCount: failed.length,
                truncated: run?.truncated ?? false,
                blocks: blocks.length,
                canCopy: !nothing && texts.isNotEmpty,
                copyText: nothing ? '' : _copyTextOf(blocks, texts, markers),
                onView: onView,
                onRetry: onRetry,
              ),
              if (!nothing && run.partial)
                _Notice(
                  icon: AppIcons.warning,
                  text: appL10n.digestTranslatePartial(failed.length),
                  action: appL10n.digestTranslateRetry,
                  onAction: onRetry,
                ),
              Expanded(
                child: nothing
                    ? running
                          ? const _Pending()
                          : _Failure(
                              text: error ?? appL10n.digestTranslateFailed,
                              retry: appL10n.digestTranslateRetry,
                              running: running,
                              onRetry: onRetry,
                            )
                    : ListView.separated(
                        padding: EdgeInsets.fromLTRB(20, 4, 20, 24 + MediaQuery.paddingOf(context).bottom),
                        itemCount: blocks.length,
                        separatorBuilder: (_, index) => SizedBox(
                          height: _gapBetween(blocks[index], blocks[index + 1]),
                        ),
                        itemBuilder: (context, index) => _BlockView(
                          key: blockKey(index),
                          block: blocks[index],
                          text: texts[index],
                          failed: failed.contains(index),
                          marker: markers[index],
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 两块之间的间距：标题前多留一档（24），别让标题贴住上一段；同一条列表里
/// 相邻的两项收紧到 8，读起来才是一张列表而不是一串段落；其余按段间距 16。
double _gapBetween(DigestBlock previous, DigestBlock next) {
  if (next.isHeading) return 24;
  if (previous.kind == DigestBlockKind.listItem && next.kind == DigestBlockKind.listItem) return 8;
  return 16;
}

/// 列表项前面的标记，与 [blocks] 等长（非列表项是 null）。
///
/// 有序列表按「同一条列表」从头编号：遇到非列表块、回到更外层、或者换了一条
/// 无序列表，计数就重来；嵌套层级各自数各自的（`level` 1 是最外层）。
List<String?> _listItemMarkers(List<DigestBlock> blocks) {
  final out = List<String?>.filled(blocks.length, null);
  final counters = <int, int>{};
  for (var index = 0; index < blocks.length; index++) {
    final block = blocks[index];
    if (block.kind != DigestBlockKind.listItem) {
      counters.clear();
      continue;
    }
    // 回到更外层：更深那几层的计数作废。
    counters.removeWhere((level, _) => level > block.level);
    if (!block.ordered) {
      out[index] = '• ';
      counters.remove(block.level);
      continue;
    }
    final next = (counters[block.level] ?? 0) + 1;
    counters[block.level] = next;
    out[index] = '$next. ';
  }
  return out;
}

/// 复制出去的文字：与屏上一致，列表项带上 `• ` / `1. `。
String _copyTextOf(List<DigestBlock> blocks, List<String> texts, List<String?> markers) => [
  for (var index = 0; index < blocks.length && index < texts.length; index++)
    switch (blocks[index].kind) {
      DigestBlockKind.listItem => '${markers[index] ?? ''}${texts[index]}',
      _ => texts[index],
    },
].join('\n\n');

class _Header extends StatelessWidget {
  const _Header({
    required this.view,
    required this.running,
    required this.done,
    required this.total,
    required this.error,
    required this.partial,
    required this.failedCount,
    required this.truncated,
    required this.blocks,
    required this.canCopy,
    required this.copyText,
    required this.onView,
    required this.onRetry,
  });

  final DigestReadingView view;
  final bool running;
  final int done;
  final int total;
  final String? error;
  final bool partial;
  final int failedCount;
  final bool truncated;
  final int blocks;
  final bool canCopy;
  final String copyText;
  final ValueChanged<DigestReadingView> onView;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final l10n = context.l10n;
    final status = running
        ? l10n.digestTranslateProgress(done, total)
        : error != null
        ? error
        : partial
        ? l10n.digestTranslatePartial(failedCount)
        : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _Segment(
                label: l10n.digestTranslateOriginal,
                selected: view == DigestReadingView.original,
                onTap: () => onView(DigestReadingView.original),
              ),
              const SizedBox(width: 6),
              _Segment(
                label: l10n.digestTranslateView,
                selected: view == DigestReadingView.translation,
                onTap: () => onView(DigestReadingView.translation),
              ),
              const Spacer(),
              if (running)
                const Padding(
                  padding: EdgeInsets.only(right: 4),
                  child: SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                )
              else
                IconButton(
                  icon: const Icon(AppIcons.copy),
                  iconSize: 20,
                  tooltip: l10n.digestTranslateCopy,
                  onPressed: canCopy ? () => _copy(context) : null,
                ),
            ],
          ),
          if (status != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                status,
                style: theme.textTheme.bodySmall?.copyWith(color: error != null ? colors.danger : colors.textTertiary),
              ),
            ),
          if (truncated)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                l10n.digestTranslateTruncated(blocks),
                style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: copyText));
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(appL10n.digestTranslateCopied), behavior: SnackBarBehavior.floating));
  }
}

/// 「原文 / 译文」里的一格。
class _Segment extends StatelessWidget {
  const _Segment({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return Material(
      color: selected ? theme.colorScheme.primary : theme.colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: selected ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          child: Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: selected ? theme.colorScheme.onPrimary : colors.textTertiary,
            ),
          ),
        ),
      ),
    );
  }
}

/// 一块译文。没译出来的那块显示原文，并在上面标一句「未译」——但保留它原来的
/// 样子（标题还是标题、代码还是代码）。
class _BlockView extends StatelessWidget {
  const _BlockView({super.key, required this.block, required this.text, required this.failed, this.marker});

  final DigestBlock block;
  final String text;
  final bool failed;

  /// 列表项前面的标记（`• ` / `1. `）；别的块是 null。
  final String? marker;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final muted = failed ? colors.textTertiary : null;
    final body = theme.textTheme.bodyMedium?.copyWith(height: 1.5, color: muted);
    final content = switch (block.kind) {
      DigestBlockKind.heading => SelectableText(text, style: _headingStyle(theme, block.level).copyWith(color: muted)),
      DigestBlockKind.listItem => _ListItem(
        marker: marker ?? '• ',
        ordered: block.ordered,
        text: text,
        style: body,
        indent: 16.0 * ((block.level < 1 ? 1 : block.level) - 1),
      ),
      DigestBlockKind.quote => _Quote(text: text, style: body?.copyWith(color: muted ?? theme.colorScheme.onSurfaceVariant)),
      DigestBlockKind.code => _Code(text: text),
      DigestBlockKind.caption => SelectableText(
        text,
        style: theme.textTheme.bodySmall?.copyWith(height: 1.45, fontStyle: FontStyle.italic, color: muted ?? colors.textTertiary),
      ),
      DigestBlockKind.cell => SelectableText(text, style: theme.textTheme.bodySmall?.copyWith(height: 1.45, color: muted)),
      DigestBlockKind.paragraph => SelectableText(text, style: body),
    };
    if (!failed) return content;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(AppIcons.warning, size: 13, color: colors.textTertiary),
              const SizedBox(width: 4),
              Text(
                context.l10n.digestTranslateUntranslated,
                style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
              ),
            ],
          ),
        ),
        content,
      ],
    );
  }
}

/// 标题的字号跟着主题走（不写死像素）：h1 用 `headlineSmall`、h2 用
/// `titleMedium`、h3 及以下用 `titleSmall`，都加粗。
TextStyle _headingStyle(ThemeData theme, int level) {
  final base = switch (level) {
    1 => theme.textTheme.headlineSmall,
    2 => theme.textTheme.titleMedium,
    _ => theme.textTheme.titleSmall,
  };
  return (base ?? theme.textTheme.titleMedium ?? const TextStyle()).copyWith(
    fontWeight: FontWeight.bold,
    height: 1.35,
  );
}

/// 一个列表项：`• ` / `1. ` 挂在左边，正文按层级缩进。
class _ListItem extends StatelessWidget {
  const _ListItem({
    required this.marker,
    required this.ordered,
    required this.text,
    required this.style,
    required this.indent,
  });

  final String marker;

  /// 有序列表的编号比项目符号宽，留的槽也宽一点（`10. ` 也放得下）。
  final bool ordered;
  final String text;
  final TextStyle? style;

  /// 层级缩进：每深一层多 16dp，最外层不缩（页面自己已经有边距）。
  final double indent;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(left: indent),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 固定宽度让换行的文字对齐在正文列上，而不是吊在标记底下。
          SizedBox(width: ordered ? 24 : 16, child: Text(marker, style: style)),
          Expanded(child: SelectableText(text, style: style)),
        ],
      ),
    );
  }
}

/// 引用：左侧 3dp 竖线 + 稍浅的颜色。
class _Quote extends StatelessWidget {
  const _Quote({required this.text, required this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        border: Border(left: BorderSide(width: 3, color: theme.colorScheme.outlineVariant)),
      ),
      padding: const EdgeInsets.only(left: 12),
      child: SelectableText(text, style: style),
    );
  }
}

/// 代码块：等宽字体 + 浅底卡片，宽了横向滚，不折行。
class _Code extends StatelessWidget {
  const _Code({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: colors.codeWellBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.codeWellBorder, width: 0.5),
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SelectableText(
          text,
          style: theme.textTheme.bodySmall?.copyWith(
            fontFamily: AppType.monoFamily,
            fontFamilyFallback: AppType.monoFallback,
            height: 1.5,
            color: colors.codeWellFg,
          ),
        ),
      ),
    );
  }
}

/// 结果还没到：一块都还没有，先摆一个转圈（进度写在头部，不重复）。
class _Pending extends StatelessWidget {
  const _Pending();

  @override
  Widget build(BuildContext context) =>
      const Center(child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)));
}

/// 整页失败时的那一块：一句原因 + 「重试」。
class _Failure extends StatelessWidget {
  const _Failure({required this.text, required this.retry, required this.running, required this.onRetry});

  final String text;
  final String retry;
  final bool running;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(AppIcons.error, size: 28, color: DshColors.of(context).textTertiary),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 16),
            FilledButton.tonal(onPressed: running ? null : onRetry, child: Text(retry)),
          ],
        ),
      ),
    );
  }
}

/// 一部分块没译出来时的一条提示（带重试）。
class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.text, required this.action, required this.onAction});

  final IconData icon;
  final String text;
  final String action;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 8, 6),
      child: Row(
        children: [
          Icon(icon, size: 15, color: colors.warning),
          const SizedBox(width: 6),
          Expanded(
            child: Text(text, style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
          ),
          TextButton(onPressed: onAction, child: Text(action)),
        ],
      ),
    );
  }
}
