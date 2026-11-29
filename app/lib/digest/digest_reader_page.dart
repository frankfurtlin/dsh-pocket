// 兴趣推送的一条在 App 内打开：外层就是项目里那个内嵌网页页
// （[WebViewPage]：玻璃顶栏、只放行 http(s)、加载失败重试、renderer 崩溃恢复、
// 深色与字号跟随），顶栏第二行写「来源 · 日期」，右侧留着「在浏览器打开」。
//
// 不传 dshWeb：这是别人的网页，不是 DSH Web，按普通站点处理（禁用本地文件、
// 第三方 cookie 与 mixed content 的都是 WebViewPage 那边统一做的）。
//
// 地址只认 http(s)：`url` 是服务端给的，等于外部输入；空链接在卡片那里就点不动
// （见 [DigestTile]），这里再兜一层，别的 scheme 不进 WebView。

import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../ui/common/empty_view.dart';
import '../ui/shell/page_frame.dart' show AppPage;
import '../ui/theme/app_icons.dart';
import '../ui/web/web_view_page.dart';
import 'digest_api.dart';

class DigestReaderPage extends StatelessWidget {
  const DigestReaderPage({super.key, required this.item});

  final DigestItem item;

  /// 这一条要打开的地址：只认 http(s) 且带主机名，其余返回 null。
  static Uri? uriOf(DigestItem item) {
    final uri = Uri.tryParse(item.url.trim());
    if (uri == null || uri.host.isEmpty) return null;
    return uri.scheme == 'http' || uri.scheme == 'https' ? uri : null;
  }

  /// 顶栏第二行：来源 · 日期，缺哪个就只写另一个（都没有时是空串）。
  static String subtitleOf(DigestItem item) => [
    if (item.source.isNotEmpty) item.source,
    if (item.publishedAt.length >= 10) item.publishedAt.substring(0, 10),
  ].join(' · ');

  @override
  Widget build(BuildContext context) {
    final uri = uriOf(item);
    if (uri == null) return _NoLinkPage(item: item);
    final subtitle = subtitleOf(item);
    return WebViewPage(
      url: uri,
      title: item.title,
      // 没有来源和日期时不摆一个『 · 』在前面的空副标题。
      subtitle: subtitle.isEmpty ? null : subtitle,
      allowOpenExternal: true,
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
