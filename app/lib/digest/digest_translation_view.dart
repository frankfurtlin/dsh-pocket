// 阅读器盖在网页上的那一层：顶部固定的「原文 / 译文」切换，下面是一段一段的
// 译文（可滚动、可选可复制）。取正文、发翻译、命中缓存都在
// [DigestReaderPage]；这里只画。
//
// 段落式而不是整页一整块：长文里某一段没译出来时，只有那一段保留原文并标上
// 「未译」，其余照常是译文；「复制译文」复制的就是屏上这份文字（没译出来的那几
// 段是原文）。

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/l10n.dart';
import '../ui/theme/app_icons.dart';
import '../ui/theme/theme.dart';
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

  /// 当前视图；顶栏那个切换按它高亮。
  final DigestReadingView view;

  /// 最近一次翻译的结果（运行中也保留上一份，切回译文不用重译）。
  final PocketTranslationRun? run;

  final bool running;

  /// 已译 / 共多少段（运行中显示进度）。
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
    final colors = DshColors.of(context);
    final run = this.run;
    final failed = run?.failed ?? const <int>{};
    final paragraphs = run?.paragraphs ?? const <String>[];
    final texts = run?.texts ?? const <String>[];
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
                paragraphs: paragraphs.length,
                canCopy: !nothing && texts.isNotEmpty,
                copyText: nothing ? '' : texts.join('\n\n'),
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
                        itemCount: paragraphs.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 16),
                        itemBuilder: (context, index) => _Paragraph(
                          text: texts[index],
                          failed: failed.contains(index),
                          color: failed.contains(index) ? colors.textTertiary : null,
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
    required this.paragraphs,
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
  final int paragraphs;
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
                l10n.digestTranslateTruncated(paragraphs),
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

/// 一段译文。没译出来的那段显示原文，并在上面标一句「未译」。
class _Paragraph extends StatelessWidget {
  const _Paragraph({required this.text, required this.failed, this.color});

  final String text;
  final bool failed;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (failed)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(AppIcons.warning, size: 13, color: DshColors.of(context).textTertiary),
                const SizedBox(width: 4),
                Text(
                  context.l10n.digestTranslateUntranslated,
                  style: theme.textTheme.labelSmall?.copyWith(color: DshColors.of(context).textTertiary),
                ),
              ],
            ),
          ),
        SelectableText(text, style: theme.textTheme.bodyMedium?.copyWith(height: 1.5, color: color)),
      ],
    );
  }
}

/// 结果还没到：一段都还没有，先摆一个转圈（进度写在头部，不重复）。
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

/// 一部分段落没译出来时的一条提示（带重试）。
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
