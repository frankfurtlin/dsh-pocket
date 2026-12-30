// 兴趣推送的一条在 App 内打开：先看中文 AI 摘要，感兴趣再点「阅读原文」。
//
// 这一页本身就是「摘要页」：原文标题（「这是什么」的锚点）→ 来源 · 日期 →
// 一张可折叠的「AI 摘要」卡片（tldr / 全部要点 / 为什么重要）→「AI 全文提炼」
// 卡片（主机把原文压成几段带小标题的中文）→「延伸阅读」（别处对同一件事的
// 报道，点开同样走内嵌页）→「阅读原文」。
// 网页只有按了按钮才被推上来（[WebViewPage]：玻璃顶栏、只放行 http(s)、
// 加载失败重试、renderer 崩溃恢复、深色与字号跟随）—— 默认不联网、不白屏，
// 也不逼着人先等一页外文加载完才知道这条讲什么。
//
// 新加的两块都是「主机给了才摆」：`aiDetail` / `related` 可能整体缺失，
// 缺失时这一页和上一版一模一样（摘要卡 → 阅读原文）。
//
// 这一页不提供「译 / 原文」：AI 摘要与全文提炼都是主机出中文（1.4.0 的决定，
// 2026-12-10 用户再次确认），要看原文就用「阅读原文」。
//
// 顶栏从左到右是分享、「用摘要开新对话」、「在浏览器打开」：分享复制 AI 摘要
// 第一段 + 原文链接并唤起系统分享；新对话把标题、摘要和原文链接填进输入框但
// 不发送、不建空会话。没有可用链接的兜底页也保留分享。
//
// 不传 dshWeb：这是别人的网页，不是 DSH Web，按普通站点处理（禁用本地文件、
// 第三方 cookie 与 mixed content 的都是 WebViewPage 那边统一做的）。
//
// 地址只认 http(s)：`url` 是服务端给的，等于外部输入；空链接在卡片那里就点不动
// （见 [DigestTile]），这里再兜一层，别的 scheme 不进 WebView。

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../diagnostics/pocket_log.dart';
import '../l10n/l10n.dart';
import '../state/compose_inbox.dart';
import '../state/home_tab_state.dart';
import '../state/sessions_state.dart' show currentSessionProvider;
import '../ui/common/empty_view.dart';
import '../ui/shell/page_frame.dart' show AppPage, GlassIconButton;
import '../ui/theme/app_icons.dart';
import '../ui/theme/theme.dart';
import '../ui/web/web_view_page.dart';
import 'digest_api.dart';
import 'digest_share.dart';

/// 从一条推送开新对话时放进输入框的草稿：标题、摘要（AI 摘要优先，
/// 没有就退回原文摘要）和原文链接。只填不发送，用户读过后自己决定。
String digestNewChatDraft(DigestItem item) {
  final lines = <String>[item.title.trim()];
  final ai = item.aiSummary;
  final summary = item.summary.trim();
  final tldr = ai?.tldr.trim() ?? '';
  if (ai != null && !ai.isEmpty) {
    if (tldr.isNotEmpty) lines.addAll(['', tldr]);
    if (ai.points.isNotEmpty) {
      lines.addAll(['', '要点：', for (final point in ai.points) '- ${point.trim()}']);
    }
    final why = ai.why.trim();
    if (why.isNotEmpty) lines.addAll(['', '为什么重要：$why']);
  } else if (summary.isNotEmpty) {
    lines.addAll(['', summary]);
  }
  final url = item.url.trim();
  if (url.isNotEmpty) lines.addAll(['', '原文链接：$url']);
  return lines.join('\n').trim();
}

class DigestReaderPage extends StatelessWidget {
  const DigestReaderPage({super.key, required this.item});

  final DigestItem item;

  /// 这一条要打开的地址：只认 http(s) 且带主机名，其余返回 null。
  ///
  /// `http` 升到 `https` 再交给 WebView：Android 侧的网络安全配置只给回环
  /// 地址放行明文（`android/app/src/main/res/xml/network_security_config.xml`），
  /// 内嵌页拿到 http 只会得到 `net::ERR_CLEARTEXT_NOT_PERMITTED` —— 服务端抓来的
  /// 链接就有这种（arXiv 一直是 `http://arxiv.org/abs/...`）。站点几乎都同时
  /// 提供 https；只认明文的站点交给「在浏览器打开」这个出口。
  static Uri? uriOfUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.host.isEmpty) return null;
    return switch (uri.scheme) {
      'https' => uri,
      'http' => uri.replace(scheme: 'https', port: uri.hasPort && uri.port != 80 ? uri.port : null),
      _ => null,
    };
  }

  /// 这一条自己的地址；规则见 [uriOfUrl]。
  static Uri? uriOf(DigestItem item) => uriOfUrl(item.url);

  /// `publishedAt` 的日期部分（前 10 位就是 `YYYY-MM-DD`）；短的（或空的）原样给。
  static String dayOf(String publishedAt) => publishedAt.length >= 10 ? publishedAt.substring(0, 10) : publishedAt;

  /// 标题下面那一行：来源 · 日期，缺哪个就只写另一个（都没有时是空串）。
  static String subtitleOf(DigestItem item) {
    final day = dayOf(item.publishedAt);
    return [if (item.source.isNotEmpty) item.source, if (day.isNotEmpty) day].join(' · ');
  }

  /// 延伸阅读那一条的副标题（交给内嵌页顶栏）：来源 · 日期。
  static String subtitleOfRelated(DigestRelated item) {
    final day = dayOf(item.publishedAt);
    return [if (item.source.isNotEmpty) item.source, if (day.isNotEmpty) day].join(' · ');
  }

  /// 延伸阅读那一行的第二行：来源 · 日期 · 为什么相关，缺哪个跳哪个。
  static String metaOf(DigestRelated item) {
    final head = subtitleOfRelated(item);
    return [if (head.isNotEmpty) head, if (item.reason.isNotEmpty) item.reason].join(' · ');
  }

  /// 延伸阅读里真正点得开的那几条：地址不是 http(s) 的不摆（点了也没有去处）。
  static List<DigestRelated> openable(Iterable<DigestRelated> related) => [
    for (final entry in related)
      if (uriOfUrl(entry.url) != null) entry,
  ];

  @override
  Widget build(BuildContext context) {
    final uri = uriOf(item);
    if (uri == null) return _NoLinkPage(item: item);
    final l10n = context.l10n;
    final subtitle = subtitleOf(item);
    final detail = item.aiDetail;
    final related = openable(item.related);
    return AppPage(
      title: item.title,
      subtitle: subtitle.isEmpty ? null : Text(subtitle),
      actions: [
        // 三个按钮都只作用于这一条：分享在最左，其次新对话，最右是浏览器出口。
        _DigestShareButton(item: item),
        // 带上摘要 + 原文链接开一条新对话的输入框，不发送。
        GlassIconButton(
          key: const ValueKey('digest-new-chat'),
          icon: AppIcons.newChat,
          tooltip: l10n.digestNewChatFromSummary,
          onPressed: () => _newChatWithItem(context),
        ),
        // 保留的出口：不想看内嵌页（或者站点不让嵌）就直接交给系统浏览器。
        GlassIconButton(
          icon: AppIcons.browser,
          tooltip: l10n.webOpenInBrowser,
          onPressed: () => unawaited(_openInBrowser(uri)),
        ),
      ],
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.gutter),
          sliver: SliverList.list(
            children: [
              _AiSummaryCard(item: item),
              // 两块都在摘要卡之后、「阅读原文」之前；主机没给就不摆，页面上
              // 不会留一段空白。
              if (detail != null) ...[const SizedBox(height: AppSpace.lg), _AiDetailCard(detail: detail)],
              if (related.isNotEmpty) ...[
                const SizedBox(height: AppSpace.lg),
                _RelatedSection(
                  items: related,
                  onOpen: (entry) {
                    final target = uriOfUrl(entry.url);
                    if (target == null) return;
                    _openLink(context, uri: target, title: entry.title, subtitle: subtitleOfRelated(entry));
                  },
                ),
              ],
              const SizedBox(height: AppSpace.lg),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonal(
                  key: const ValueKey('digest-read-original'),
                  onPressed: () => _openOriginal(context, uri),
                  child: Text(l10n.digestReadOriginal),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 用户主动点「阅读原文」才把网页推上来：进这一页时一个请求都不发。
  void _openOriginal(BuildContext context, Uri uri) {
    final subtitle = subtitleOf(item);
    _openLink(context, uri: uri, title: item.title, subtitle: subtitle.isEmpty ? null : subtitle);
  }

  /// 回到对话页的新对话，把摘要和原文链接放进输入框；不发请求，也不创建
  /// 空会话（新对话第一次发送时才建会话）。
  void _newChatWithItem(BuildContext context) {
    final container = ProviderScope.containerOf(context, listen: false);
    final request = ComposeRequest(text: digestNewChatDraft(item));
    Navigator.of(context, rootNavigator: true).popUntil((route) => route.isFirst);
    container.read(homeTabProvider.notifier).showChats();
    container.read(currentSessionProvider.notifier).select(null);
    container.read(composeInboxProvider.notifier).push(request);
  }

  /// 在 App 内打开一条链接。「阅读原文」与「延伸阅读」走的是同一条路 ——
  /// 内嵌页 + 顶栏那个「在浏览器打开」的出口，谁都不直接拉系统浏览器。
  static void _openLink(BuildContext context, {required Uri uri, required String title, String? subtitle}) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WebViewPage(url: uri, title: title, subtitle: subtitle, allowOpenExternal: true),
      ),
    );
  }

  static Future<void> _openInBrowser(Uri uri) async {
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on Object catch (error) {
      // 系统里没有能开它的 App：留在摘要页，不把异常摆到页面上。
      PocketLog.instance.log('digest_open_external', {'error': '$error'});
    }
  }
}

/// 阅读器顶部那张「AI 摘要」卡片：可折叠，默认展开。
///
/// 三段固定：一句话结论（tldr，正文色、1.6 行高）、要点（全部，不截断）、
/// 为什么重要（why，次要色）。没有摘要时说明白，并把原文摘要摆上来 —— 一句
/// 实话比一张空卡片好。
class _AiSummaryCard extends StatefulWidget {
  const _AiSummaryCard({required this.item});

  final DigestItem item;

  @override
  State<_AiSummaryCard> createState() => _AiSummaryCardState();
}

class _AiSummaryCardState extends State<_AiSummaryCard> {
  /// 默认展开：进阅读器第一眼就该看到摘要，不是一张收起来的卡片。
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return Material(
      // 一层很淡的中性底，不抢正文；卡片本身没有投影和渐变。
      color: theme.colorScheme.onSurface.withValues(alpha: 0.05),
      shape: AppShape.card,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.md, AppSpace.md, AppSpace.md),
              child: Row(
                children: [
                  Expanded(
                    child: Text(context.l10n.digestAiSummary, style: AppType.eyebrow(color: colors.textTertiary)),
                  ),
                  Icon(_expanded ? AppIcons.collapse : AppIcons.expand, size: 18, color: colors.textTertiary),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: AppMotion.quick,
            curve: AppMotion.collapseCurve,
            alignment: Alignment.topCenter,
            child: _expanded
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(AppSpace.lg, 0, AppSpace.lg, AppSpace.lg),
                    child: _body(context),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final summary = widget.item.aiSummary;
    if (summary == null || summary.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.l10n.digestNoAiSummary, style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
          if (widget.item.summary.isNotEmpty) ...[
            const SizedBox(height: AppSpace.sm),
            Text(widget.item.summary, style: _reading(theme).copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ],
        ],
      );
    }
    final points = summary.points;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (summary.tldr.isNotEmpty) Text(summary.tldr, style: _reading(theme)),
        if (points.isNotEmpty) ...[
          const SizedBox(height: AppSpace.md),
          Text(context.l10n.digestAiSummaryPoints, style: AppType.eyebrow(color: colors.textTertiary)),
          for (final (index, point) in points.indexed)
            Padding(
              padding: EdgeInsets.only(top: index == 0 ? AppSpace.xs : AppSpace.xxs),
              child: _Point(point, style: _reading(theme).copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ),
        ],
        if (summary.why.isNotEmpty) ...[
          const SizedBox(height: AppSpace.md),
          Text(context.l10n.digestAiSummaryWhy, style: AppType.eyebrow(color: colors.textTertiary)),
          const SizedBox(height: AppSpace.xs),
          Text(summary.why, style: _reading(theme).copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ],
      ],
    );
  }
}

/// 摘要 / 提炼正文：界面正文那一档（14），行高放到 1.6（中文成段读起来松一点）。
TextStyle _reading(ThemeData theme) => theme.textTheme.bodyMedium!.copyWith(height: 1.6);

/// 「AI 全文提炼」卡片：不可折叠（它本来就是摘要的加长版，收起来只会让人
/// 多点一下），版式和摘要卡同一套 —— 同一层很淡的中性底、同一档圆角、没有
/// 投影和渐变。
///
/// 卡头左边是分区小标题，右边「约 853 字」；`basis == summary` 时卡头下多一行
/// 说明（这次只有摘要，没有全文）。每段：小标题 13/w600 正文色 + 段落 14/1.6
/// 次要色，段间 16。
class _AiDetailCard extends StatelessWidget {
  const _AiDetailCard({required this.detail});

  final DigestAiDetail detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final l10n = context.l10n;
    return Material(
      color: theme.colorScheme.onSurface.withValues(alpha: 0.05),
      shape: AppShape.card,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        // 卡内边距 16（和摘要卡正文那一圈对齐）。
        padding: const EdgeInsets.all(AppSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(l10n.digestAiDetail, style: AppType.eyebrow(color: colors.textTertiary)),
                ),
                if (detail.chars > 0) ...[
                  const SizedBox(width: AppSpace.sm),
                  Text(
                    l10n.digestAiDetailChars(detail.chars),
                    style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                  ),
                ],
              ],
            ),
            if (detail.fromSummary) ...[
              const SizedBox(height: AppSpace.xs),
              Text(
                l10n.digestAiDetailFromSummary,
                style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
              ),
            ],
            const SizedBox(height: AppSpace.md),
            for (final (index, section) in detail.sections.indexed) ...[
              // 段间 16；第一段紧跟着卡头那 12。
              if (index > 0) const SizedBox(height: AppSpace.lg),
              Text(
                section.h,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  height: 1.4,
                  color: theme.colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: AppSpace.xs),
              Text(section.p, style: _reading(theme).copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ],
        ),
      ),
    );
  }
}

/// 「延伸阅读」区块：不是卡片，就是一组行（区块标题 + 0–3 条），和上面的摘要卡
/// 靠留白分开。
class _RelatedSection extends StatelessWidget {
  const _RelatedSection({required this.items, required this.onOpen});

  final List<DigestRelated> items;
  final void Function(DigestRelated item) onOpen;

  @override
  Widget build(BuildContext context) {
    final colors = DshColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.l10n.digestRelated, style: AppType.eyebrow(color: colors.textTertiary)),
        for (final (index, item) in items.indexed) ...[
          // 标题到第一条 8，行间 12。
          SizedBox(height: index == 0 ? AppSpace.sm : AppSpace.md),
          _RelatedRow(item: item, onTap: () => onOpen(item)),
        ],
      ],
    );
  }
}

/// 延伸阅读的一行：标题 13/w500（最多两行）+ 第二行「来源 · 日期 · 理由」
/// 11/三级色，右边一个细箭头（这一行会进内嵌页，和摘要卡里那些「进入」一样）。
class _RelatedRow extends StatelessWidget {
  const _RelatedRow({required this.item, required this.onTap});

  final DigestRelated item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final meta = DigestReaderPage.metaOf(item);
    return InkWell(
      onTap: onTap,
      borderRadius: AppShape.radiusSm,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    height: 1.4,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: AppSpace.xxs),
                  Text(meta, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                ],
              ],
            ),
          ),
          const SizedBox(width: AppSpace.sm),
          // 和标题第一行对齐，不跟着两三行一起居中。
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.xxs),
            child: Icon(AppIcons.disclosure, size: 16, color: colors.textTertiary),
          ),
        ],
      ),
    );
  }
}

/// 一条要点：行首的「· 」和正文分开摆，换行后对齐在正文起点（不是顶到行首）。
class _Point extends StatelessWidget {
  const _Point(this.text, {required this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('· ', style: style),
        Expanded(child: Text(text, style: style)),
      ],
    );
  }
}

/// 没有可打开的网页（不是 http(s)）：说清楚，不把一个空 WebView 摆上来。
class _NoLinkPage extends StatelessWidget {
  const _NoLinkPage({required this.item});

  final DigestItem item;

  @override
  Widget build(BuildContext context) {
    return AppPage(
      title: item.title,
      actions: [_DigestShareButton(item: item)],
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: EmptyView(icon: AppIcons.browser, title: context.l10n.webPageNotOpened),
        ),
      ],
    );
  }
}

/// 阅读器顶栏里的分享：「AI 摘要第一段 + 原文链接」，再唤起系统分享。
class _DigestShareButton extends StatelessWidget {
  const _DigestShareButton({required this.item});

  final DigestItem item;

  @override
  Widget build(BuildContext context) {
    return GlassIconButton(
      key: const ValueKey('digest-reader-share'),
      icon: AppIcons.share,
      tooltip: context.l10n.commonShare,
      onPressed: () {
        HapticFeedback.lightImpact();
        unawaited(shareDigestItem(context, item));
      },
    );
  }
}
