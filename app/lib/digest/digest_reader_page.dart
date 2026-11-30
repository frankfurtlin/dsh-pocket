// 兴趣推送的一条在 App 内打开：先看中文 AI 摘要，感兴趣再点「阅读原文」。
//
// 这一页本身就是「摘要页」：原文标题（「这是什么」的锚点）→ 来源 · 日期 →
// 一张可折叠的「AI 摘要」卡片（tldr / 全部要点 / 为什么重要）→「阅读原文」。
// 网页只有按了那个按钮才被推上来（[WebViewPage]：玻璃顶栏、只放行 http(s)、
// 加载失败重试、renderer 崩溃恢复、深色与字号跟随）—— 默认不联网、不白屏，
// 也不逼着人先等一页外文加载完才知道这条讲什么。
//
// 摘要已经是中文，所以这一版没有「译 / 原文」那套入口；翻译模块
// （`pocket_translation.dart`、`digest_translation_view.dart`）不再接进来。
//
// 不传 dshWeb：这是别人的网页，不是 DSH Web，按普通站点处理（禁用本地文件、
// 第三方 cookie 与 mixed content 的都是 WebViewPage 那边统一做的）。
//
// 地址只认 http(s)：`url` 是服务端给的，等于外部输入；空链接在卡片那里就点不动
// （见 [DigestTile]），这里再兜一层，别的 scheme 不进 WebView。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../diagnostics/pocket_log.dart';
import '../l10n/l10n.dart';
import '../ui/common/empty_view.dart';
import '../ui/shell/page_frame.dart' show AppPage, GlassIconButton;
import '../ui/theme/app_icons.dart';
import '../ui/theme/theme.dart';
import '../ui/web/web_view_page.dart';
import 'digest_api.dart';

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
  static Uri? uriOf(DigestItem item) {
    final uri = Uri.tryParse(item.url.trim());
    if (uri == null || uri.host.isEmpty) return null;
    return switch (uri.scheme) {
      'https' => uri,
      'http' => uri.replace(scheme: 'https', port: uri.hasPort && uri.port != 80 ? uri.port : null),
      _ => null,
    };
  }

  /// 标题下面那一行：来源 · 日期，缺哪个就只写另一个（都没有时是空串）。
  static String subtitleOf(DigestItem item) => [
    if (item.source.isNotEmpty) item.source,
    if (item.publishedAt.length >= 10) item.publishedAt.substring(0, 10),
  ].join(' · ');

  @override
  Widget build(BuildContext context) {
    final uri = uriOf(item);
    if (uri == null) return _NoLinkPage(item: item);
    final l10n = context.l10n;
    final subtitle = subtitleOf(item);
    return AppPage(
      title: item.title,
      subtitle: subtitle.isEmpty ? null : Text(subtitle),
      actions: [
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
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WebViewPage(
          url: uri,
          title: item.title,
          subtitle: subtitle.isEmpty ? null : subtitle,
          allowOpenExternal: true,
        ),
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
                  Icon(
                    _expanded ? AppIcons.collapse : AppIcons.expand,
                    size: 18,
                    color: colors.textTertiary,
                  ),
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

  /// 摘要正文：界面正文那一档，行高放到 1.6（中文成段读起来松一点）。
  TextStyle _reading(ThemeData theme) => theme.textTheme.bodyMedium!.copyWith(height: 1.6);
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
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: EmptyView(icon: AppIcons.browser, title: context.l10n.webPageNotOpened),
        ),
      ],
    );
  }
}
