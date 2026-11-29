// 兴趣推送的一条在 App 内打开：外层就是项目里那个内嵌网页页
// （[WebViewPage]：玻璃顶栏、只放行 http(s)、加载失败重试、renderer 崩溃恢复、
// 深色与字号跟随），顶栏第二行写「来源 · 日期」，右侧留着「在浏览器打开」。
//
// 这一版多了「译 / 原文」：点「译」先把网页正文读出来（`document.body.innerText`），
// 交给主机上那个自研插件（`dsh-pocket-translate`，模型 qwen3.8-flash）逐段翻成
// App 当前语言，再用段落式译文盖住网页。翻译只走主机 RPC，**不是** DSH 自带的
// `cotTranslation`（那是思考过程的机器翻译，与阅读器无关）。
//
// 不传 dshWeb：这是别人的网页，不是 DSH Web，按普通站点处理（禁用本地文件、
// 第三方 cookie 与 mixed content 的都是 WebViewPage 那边统一做的）。
//
// 地址只认 http(s)：`url` 是服务端给的，等于外部输入；空链接在卡片那里就点不动
// （见 [DigestTile]），这里再兜一层，别的 scheme 不进 WebView。

import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../diagnostics/pocket_log.dart';
import '../l10n/l10n.dart';
import '../state/connection_state.dart';
import '../ui/common/empty_view.dart';
import '../ui/shell/page_frame.dart' show AppPage;
import '../ui/theme/app_icons.dart';
import '../ui/theme/theme.dart';
import '../ui/web/web_view_page.dart';
import 'digest_api.dart';
import 'digest_translation_view.dart';
import 'pocket_translate_api.dart';
import 'pocket_translation.dart';

class DigestReaderPage extends StatefulWidget {
  const DigestReaderPage({super.key, required this.item, this.translateApi, this.bodyTextProvider, this.cache});

  final DigestItem item;

  /// 翻译后端；null 用当前连接的主机（`pocketTranslate` 命名空间）。测试注入
  /// 假的实现，免得连真主机。
  final PocketTranslateApi? translateApi;

  /// 网页正文；null 用 `document.body.innerText` 从 WebView 里读。测试用它
  /// 代替真实网页（测试宿主上没有 WebView）。
  final Future<String> Function()? bodyTextProvider;

  /// 译文缓存；null 用 SharedPreferences 里那份。
  final PocketTranslationCache? cache;

  /// 一页最多译多少段：多了既慢又费 token。
  static const maxParagraphs = 60;

  /// 一次性提示「正文会发送到你连接的主机」记在这里。
  static const noticeKey = 'digest.translate.notice';

  /// 这一条要打开的地址：只认 http(s) 且带主机名，其余返回 null。
  ///
  /// `http` 升到 `https` 再交给 WebView：Android 侧的网络安全配置只给回环
  /// 地址放行明文（`android/app/src/main/res/xml/network_security_config.xml`），
  /// 内嵌页拿到 http 只会得到 `net::ERR_CLEARTEXT_NOT_PERMITTED` —— 服务端抓来的
  /// 链接就有这种（arXiv 一直是 `http://arxiv.org/abs/...`）。站点几乎都同时
  /// 提供 https；只认明文的站点交给阅读器的「在浏览器打开」这个出口。
  static Uri? uriOf(DigestItem item) {
    final uri = Uri.tryParse(item.url.trim());
    if (uri == null || uri.host.isEmpty) return null;
    return switch (uri.scheme) {
      'https' => uri,
      'http' => uri.replace(scheme: 'https', port: uri.hasPort && uri.port != 80 ? uri.port : null),
      _ => null,
    };
  }

  /// 顶栏第二行：来源 · 日期，缺哪个就只写另一个（都没有时是空串）。
  static String subtitleOf(DigestItem item) => [
    if (item.source.isNotEmpty) item.source,
    if (item.publishedAt.length >= 10) item.publishedAt.substring(0, 10),
  ].join(' · ');

  @override
  State<DigestReaderPage> createState() => _DigestReaderPageState();
}

class _DigestReaderPageState extends State<DigestReaderPage> {
  /// 主机给的翻译上限（不可用时是 [PocketTranslateLimits.unavailable]）。
  PocketTranslateLimits? _limits;

  /// 问过哪个连接的上限；同一个连接不重复探。
  DshClient? _limitsClient;
  bool _limitsAsked = false;

  /// 正在读正文 / 翻译。
  bool _translating = false;

  /// 正文会发到主机的一次性提示已经看过。
  bool _noticed = false;

  /// 正在弹那句一次性提示（挡住重复点击）。
  bool _notifying = false;

  DigestReadingView _view = DigestReadingView.original;

  /// 最近一次翻译的结果；切回原文再切回来不重译。
  ///
  /// 翻译跑着的时候它也是「到目前为止的结果」：一批回来就更新一次，已译的段
  /// 先在屏幕上出现（真机上那篇 60 段的文章，第一批 32 段先能读）。
  PocketTranslationRun? _run;

  /// 这一次翻译已经替用户把译文层打开过了。之后要「原文 / 译文」由用户说了算：
  /// 读着读着想回网页看一眼，下一个进度不该把他拽回来。
  bool _opened = false;

  int _done = 0;
  int _total = 0;

  /// 整页失败时的一句话（已本地化）。
  String? _failure;

  WebViewController? _web;

  /// 翻译后端：注入的那一个，或跟着当前连接现场建一个。
  PocketTranslateApi? _api;

  late final PocketTranslationCache _cache = widget.cache ?? PocketTranslationCache();

  /// 跟着当前的连接走：连接一换（连上了、切了主机），上限重新问一次。没有
  /// ProviderScope 时（测试、独立预览）只剩注入的那个后端。
  ProviderSubscription<AsyncValue<HostConnection?>>? _connection;

  /// 每个连接一个后端（`limits` 在实例里缓存，重探不重复打）。
  DshClient? _apiClient;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_connection != null || _listening) return;
    _listening = true;
    final container = _container(context);
    if (container == null) {
      unawaited(_probe(null));
      return;
    }
    _connection = container.listen<AsyncValue<HostConnection?>>(
      activeConnectionProvider,
      (_, next) => unawaited(_probe(next.value?.client)),
      fireImmediately: true,
    );
  }

  bool _listening = false;

  @override
  void dispose() {
    _connection?.close();
    _web = null;
    super.dispose();
  }

  /// 问一次主机能不能翻译；失败就当不可用（按钮置灰），不往 UI 抛。
  ///
  /// 同一个连接只问一次；换了连接（或第一次连上）再问。
  Future<void> _probe(DshClient? client) async {
    if (_limitsAsked && identical(client, _limitsClient)) return;
    final api = _apiFor(client);
    if (api == null) {
      if (!mounted) return;
      setState(() {
        _limits = PocketTranslateLimits.unavailable;
        _limitsClient = client;
        _limitsAsked = true;
      });
      return;
    }
    final limits = await api.limits();
    if (!mounted) return;
    setState(() {
      _limits = limits;
      _limitsClient = client;
      _limitsAsked = true;
    });
    if (!limits.available) {
      PocketLog.instance.log('digest_translate_limits', {'available': false, 'reason': limits.reason ?? ''});
    }
  }

  /// 注入的后端优先；否则跟着当前连接走（没连主机就是 null，按钮置灰）。
  PocketTranslateApi? _apiFor(DshClient? client) {
    if (widget.translateApi case final api?) return api;
    if (client == null) return null;
    if (!identical(client, _apiClient)) {
      _apiClient = client;
      _api = HostPocketTranslateApi.on(client);
    }
    return _api;
  }

  /// 有 ProviderScope 才有连接可等；没有就返回 null（测试、独立预览）。
  static ProviderContainer? _container(BuildContext context) {
    try {
      return ProviderScope.containerOf(context, listen: false);
    } on Object {
      return null;
    }
  }

  String get _targetLanguage => AppLocale.current.languageCode;

  String get _url => DigestReaderPage.uriOf(widget.item)?.toString() ?? widget.item.url.trim();

  @override
  Widget build(BuildContext context) {
    final uri = DigestReaderPage.uriOf(widget.item);
    if (uri == null) return _NoLinkPage(item: widget.item);
    final subtitle = DigestReaderPage.subtitleOf(widget.item);
    return WebViewPage(
      url: uri,
      title: widget.item.title,
      // 没有来源和日期时不摆一个『 · 』在前面的空副标题。
      subtitle: subtitle.isEmpty ? null : subtitle,
      allowOpenExternal: true,
      barAction: _translateAction(context),
      overlay: _view == DigestReadingView.translation ? _translationView() : null,
      onControllerReady: (controller) => _web = controller,
    );
  }

  /// 顶栏上那个「译 / 原文」：首次是「译」，译文开着时是「原文」。
  ///
  /// 主机没启用翻译（插件没装、被关掉、连不上）时置灰，tooltip 写清楚原因，
  /// 点不动也不弹任何东西。
  Widget _translateAction(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final l10n = context.l10n;
    final available = _limits?.available == true;
    final translated = _view == DigestReadingView.translation;
    final label = translated ? l10n.digestTranslateOriginal : l10n.digestTranslate;
    // 翻译跑着的时候也能按：它此时是「回到译文层」的入口——读原文读到一半想看
    // 已经译出来的那几段，不该被关在网页里等整篇翻完。[_onAction] 不会因此再发
    // 一次请求。还没问清楚主机能不能翻之前按置灰处理。
    final onTap = available ? () => unawaited(_onAction()) : null;
    return Tooltip(
      message: available ? label : l10n.digestTranslateUnavailable,
      child: GlassSurface(
        tier: GlassTier.chrome,
        stadium: true,
        grouped: true,
        onTap: onTap,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_translating)
              const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2))
            else
              Icon(AppIcons.translate, size: 16, color: available ? null : colors.textDisabled),
            const SizedBox(width: 5),
            Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(color: available ? null : colors.textDisabled),
            ),
          ],
        ),
      ),
    );
  }

  Widget _translationView() => DigestTranslationView(
    view: _view,
    run: _run,
    running: _translating,
    done: _done,
    total: _total,
    error: _failure,
    onView: _switchView,
    onRetry: () => unawaited(_translate()),
    topInset: MediaQuery.paddingOf(context).top + WebChromeMetrics.barHeight,
  );

  void _switchView(DigestReadingView view) {
    if (view == _view) return;
    setState(() {
      _view = view;
      if (view == DigestReadingView.translation) _opened = true;
    });
    // 从原文切回译文：已经有结果就直接显示，没有才发请求。
    if (view == DigestReadingView.translation && _run == null) unawaited(_translate());
  }

  /// 替用户把译文层打开一次，之后不再抢：翻到一半回网页看原文是正常操作。
  void _openOnce() {
    if (_opened) return;
    _opened = true;
    _view = DigestReadingView.translation;
  }

  Future<void> _onAction() async {
    if (_view == DigestReadingView.translation) {
      setState(() => _view = DigestReadingView.original);
      return;
    }
    // 已经有结果（哪怕只回来一批），或者翻译正在跑：直接回到译文层，不再发请求。
    if (_run != null || _translating) {
      setState(() => _view = DigestReadingView.translation);
      return;
    }
    await _translate();
  }

  /// 读正文 → 切段 → 缓存命中跳过 → 余下的逐批发给主机。
  ///
  /// 重试也走这一条：成功的段落已经进了缓存，所以只会重发失败的那几段。
  Future<void> _translate() async {
    if (_translating || _notifying) return;
    final api = _apiFor(_container(context)?.read(activeConnectionProvider).value?.client);
    if (api == null) return;
    // 提示在动手之前：说明白正文要发到主机，再开始读正文、发请求。
    if (!_noticed) {
      _notifying = true;
      try {
        final prefs = await SharedPreferences.getInstance();
        _noticed = prefs.getBool(DigestReaderPage.noticeKey) ?? false;
        if (!_noticed) {
          if (!mounted) return;
          await _showNotice();
        }
      } finally {
        _notifying = false;
      }
      if (!mounted) return;
    }
    setState(() {
      _translating = true;
      _failure = null;
      // 新的一次翻译：段落数一出来就把译文层打开，让进度可见。
      _opened = false;
    });
    final started = DateTime.now();
    try {
      final body = await _readBody();
      if (!mounted) return;
      final run =
          await PocketTranslation(
            api: api,
            cache: _cache,
            url: _url,
            targetLanguage: _targetLanguage,
            maxParagraphs: DigestReaderPage.maxParagraphs,
          ).run(
            body,
            onProgress: (done, total) {
              if (!mounted) return;
              setState(() {
                _done = done;
                _total = total;
                // 段落数一出来就把译文层打开：翻译要跑一会儿，得先看见进度。
                if (total > 0) _openOnce();
              });
            },
            // 已回来的段先上屏：60 段分两批发，第一批回来就得有字读，不能等
            // 整篇翻完（那要几分钟，屏幕上只有一个数字）。
            onPartial: (partial) {
              if (!mounted) return;
              setState(() => _run = partial);
            },
          );
      if (!mounted) return;
      setState(() {
        _run = run;
        _done = run.paragraphs.length - run.failed.length;
        _total = run.paragraphs.length;
        _failure = _failureOf(run);
        _openOnce();
      });
      PocketLog.instance.log('digest_translate', {
        'paragraphs': run.paragraphs.length,
        'cached': run.cached,
        'failed': run.failed.length,
        'failure': run.failure?.name ?? '',
        'ms': DateTime.now().difference(started).inMilliseconds,
      });
    } on PocketTranslateException catch (error) {
      if (!mounted) return;
      setState(() {
        _failure = _failureText(error.failure);
        _openOnce();
      });
    } on Object catch (error) {
      // 走到这里说明不是主机给的失败（解析、WebView 之类）：给一句能读的话，
      // 别把异常摆到页面上。
      PocketLog.instance.log('digest_translate_error', {'error': '$error'});
      if (!mounted) return;
      setState(() {
        _failure = appL10n.digestTranslateRejected;
        _openOnce();
      });
    } finally {
      if (mounted) setState(() => _translating = false);
    }
  }

  /// 整页失败时的那句话；部分失败 / 成功时是 null。
  String? _failureOf(PocketTranslationRun run) {
    if (run.isEmpty) return appL10n.digestTranslateNoText;
    if (!run.allFailed) return null;
    return run.failure == null ? appL10n.digestTranslateFailed : _failureText(run.failure!);
  }

  String _failureText(PocketTranslateFailure failure) => switch (failure) {
    PocketTranslateFailure.unavailable => appL10n.digestTranslateUnavailable,
    PocketTranslateFailure.unreachable => appL10n.digestTranslateUnreachable,
    PocketTranslateFailure.timeout => appL10n.digestTranslateTimeout,
    PocketTranslateFailure.rejected => appL10n.digestTranslateRejected,
  };

  /// 一次性的那句「正文会发送到你连接的主机」。
  Future<void> _showNotice() async {
    final l10n = appL10n;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(l10n.digestTranslateNotice),
        actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.digestTranslateNoticeOk))],
      ),
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(DigestReaderPage.noticeKey, true);
    _noticed = true;
  }

  /// 网页正文：注入的 provider 优先，否则读 `document.body.innerText`。
  ///
  /// Android 上 `runJavaScriptReturningResult` 把结果按 JSON 编码给回来（字符串
  /// 带引号），这里两种形态都认。页面可能还没绘完，读空了就再等一次。
  Future<String> _readBody() async {
    if (widget.bodyTextProvider case final provider?) return provider();
    final controller = _web;
    if (controller == null) return '';
    for (var attempt = 0; ; attempt++) {
      String text;
      try {
        text = _asText(await controller.runJavaScriptReturningResult('document.body.innerText'));
      } on Object catch (error) {
        PocketLog.instance.log('digest_translate_js_error', {'error': '$error'});
        return '';
      }
      if (text.trim().isNotEmpty || attempt >= 1) return text;
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
  }

  static String _asText(Object? value) {
    if (value is! String) return value == null ? '' : '$value';
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is String) return decoded;
      } on FormatException {
        // 不是 JSON，就当原样文本。
      }
    }
    return value;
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
