// 网页正文的「结构」：一页拆成若干块（标题 / 段落 / 列表项 / 引用 / 代码 / 图注 /
// 表格单元格），每块带类型与层级。
//
// 之前正文只有 `document.body.innerText` 一份纯文本，按行切段 —— 译文层于是只剩
// 一坨等宽段落，标题、列表、代码块、图片位置全丢了（1.3.2 真机反馈「格式丢失了」）。
// 现在抽取在 WebView 里按 DOM 走（[digestBlocksScript]），Dart 这边只把返回值变成
// [DigestBlock]；翻译按块送、渲染按块画。
//
// 现状（2026-11-30）：阅读器改成「先看中文 AI 摘要、再点阅读原文」之后，这一套
// 不再被界面接进来（`digest_translation_view.dart` 已删）。文件与它的单测保留，
// 等主机侧的翻译真的要用时再接回去。
//
// 结构不进缓存：缓存键仍然只有「url + 目标语言 + 块文本」，命中与否只看文字。
// 同一篇文章的 DOM 换了（正文改了、站点改版），块类型就跟着这一次抽取走，不该被
// 旧译文钉在旧结构上。

import 'dart:convert';

import 'pocket_translate_api.dart' show splitBodyParagraphs;

/// 一块正文的类型。抽取脚本给的 `kind` 是标签名（`h2`、`li`、`blockquote`…），
/// 这里收成渲染需要的那几类。
enum DigestBlockKind {
  /// 标题。层级在 [DigestBlock.level]（1–6，`h1` 最小）。
  heading,

  /// 普通段落。
  paragraph,

  /// 列表项。是否是有序列表在 [DigestBlock.ordered]，嵌套深度在
  /// [DigestBlock.level]（1 是最外层）。
  listItem,

  /// 引用块。
  quote,

  /// 代码块（`pre` / 结构上的 `code`）。
  code,

  /// 图片说明（`figcaption`）。
  caption,

  /// 表格单元格（`td` / `th`）。表格是可选的：抽到了就按小字排，总比整张丢掉好。
  cell,
}

/// 正文里的一块。
class DigestBlock {
  const DigestBlock({required this.kind, required this.text, this.level = 0, this.ordered = false});

  final DigestBlockKind kind;

  /// 这一块的原文（`innerText`：块内换行原样保留，代码块的缩进也还在）。
  final String text;

  /// 标题是 1–6；列表项是嵌套深度（1 起）；其余是 0。
  final int level;

  /// 列表项是不是有序列表（`<ol>`）。
  final bool ordered;

  /// 这一块是标题：渲染时前面多留一档间距，别让标题贴住上一段。
  bool get isHeading => kind == DigestBlockKind.heading;

  @override
  String toString() => 'DigestBlock(${kind.name}, level: $level, ordered: $ordered, ${text.length} chars)';
}

/// 一页正文抽出来的块，按 DOM 顺序。
class DigestBody {
  const DigestBody(this.blocks);

  final List<DigestBlock> blocks;

  bool get isEmpty => blocks.isEmpty;

  /// 纯文本 → 段落块（每行一段，空行丢掉）。
  ///
  /// 两条路用它：测试注入的正文、以及抽取脚本一块都没认出来时（老站点把正文写在
  /// 一个 div 里用 `<br>` 分行）在 JS 里兜的那一层。
  static DigestBody fromText(String text) => DigestBody([
    // 这里不截断：块数上限在 `PocketTranslation.run` 那一层，它才知道要不要说
    // 「只译了前 N 块」。
    for (final line in splitBodyParagraphs(text, maxParagraphs: 1 << 20).paragraphs)
      DigestBlock(kind: DigestBlockKind.paragraph, text: line),
  ]);

  /// 抽取脚本的返回值 → 块。认不出来返回 null（调用方当「没读到正文」）。
  ///
  /// 返回值是 `JSON.stringify(...)` 出来的字符串；`runJavaScriptReturningResult`
  /// 在 Android 上已经把外层 JSON 解掉了，但别的平台可能把字符串连着引号给回来
  /// （也可能直接给 List），这里三种形状都认。
  static DigestBody? fromJs(Object? value) {
    final list = _listOf(value);
    if (list == null) return null;
    final blocks = <DigestBlock>[];
    for (final item in list) {
      if (item is! Map) continue;
      final kind = _kindOf(item['kind']);
      if (kind == null) continue;
      final text = _trimmed(item['text']);
      if (text.isEmpty) continue;
      blocks.add(
        DigestBlock(
          kind: kind,
          text: text,
          level: _levelOf(kind, item['level']),
          ordered: item['ordered'] == true,
        ),
      );
    }
    return DigestBody(blocks);
  }

  static List<Object?>? _listOf(Object? value) {
    if (value is List) return value;
    if (value is! String) return null;
    final text = value.trim();
    if (text.isEmpty) return null;
    // 字符串还带着引号：先解一层，再解里层的数组。
    final parsed = _decode(text);
    if (parsed is List) return parsed;
    if (parsed is String) {
      final inner = _decode(parsed);
      if (inner is List) return inner;
    }
    return null;
  }

  static Object? _decode(String text) {
    final trimmed = text.trim();
    if (!trimmed.startsWith('[') && !trimmed.startsWith('"')) return null;
    try {
      return jsonDecode(trimmed);
    } on FormatException {
      return null;
    }
  }

  static DigestBlockKind? _kindOf(Object? kind) {
    if (kind is! String) return null;
    return switch (kind) {
      'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6' => DigestBlockKind.heading,
      'p' => DigestBlockKind.paragraph,
      'li' => DigestBlockKind.listItem,
      'blockquote' => DigestBlockKind.quote,
      'pre' || 'code' => DigestBlockKind.code,
      'figcaption' => DigestBlockKind.caption,
      'td' || 'th' => DigestBlockKind.cell,
      _ => null,
    };
  }

  static int _levelOf(DigestBlockKind kind, Object? value) {
    final raw = value is num ? value.toInt() : int.tryParse('${value ?? ''}') ?? 0;
    return switch (kind) {
      // 抽取脚本没给层级时，标题按 h1、列表项按最外层排；数字一律夹紧，免得
      // `level: 99` 让缩进把正文挤出屏幕。
      DigestBlockKind.heading => raw.clamp(1, 6),
      DigestBlockKind.listItem => raw < 1 ? 1 : raw.clamp(1, 6),
      _ => 0,
    };
  }

  static String _trimmed(Object? value) => value is String ? value.trim() : '';
}

/// 在网页里跑的抽取脚本：返回 `JSON.stringify(blocks)`。
///
/// ## 正文容器
///
/// 依次尝试 `article` → `[role=main]` → `main`；都没有时按「文字多、链接少、块多」
/// 给页面上每个 `div/section` 打分（链接密度 > 0.5 的一律不算正文），取分最高的
/// 那个。都挑不出来就用 `body`。
///
/// ## 块
///
/// 按 DOM 顺序走，认这些标签：`h1`–`h6`、`p`、`li`（带 `<ol>` / 嵌套深度）、
/// `blockquote`、`pre` / 结构上的 `code`、`figcaption`、`td` / `th`。每块的
/// `text` 用 `innerText`（块内换行与代码缩进都保留）；容器类标签（`blockquote`、
/// `pre`）整块收，不再往里拆，免得同一段文字被算两次。
///
/// ## 噪音
///
/// `nav`、`aside`、`footer`、`form`、`script`、`style` 等整棵子树跳过；`class` /
/// `id` 命中 `cookie|consent|subscribe|newsletter|comment` 的也跳过（同意条、
/// 订阅框、邮件订阅、评论区）。`display:none` / 隐藏的元素跳过 —— 移动版 /
/// 桌面版两套 DOM 常常
/// 只有一套是显示的。紧挨着重复的**标题**只留第一份（站点常把标题抄两遍）；
/// 段落与列表项不去重：重复的段落是内容，删掉就是丢正文。
///
/// ## 兜底
///
/// 一块都没认出来（老站点把正文写在一个 div 里、用 `<br>` 分行）就把
/// `body.innerText` 按行切成段落块，和 1.3.2 的行为一致 —— 格式差，但不会没字。
///
/// ## 上限
///
/// 脚本最多收 150 块；真正的 60 块上限在 Dart 那边（`PocketTranslation` 的
/// `maxBlocks`），它才知道有没有截断、要不要在界面上说一声。
const String digestBlocksScript = r'''
(function () {
  if (!document.body) return '[]';
  var MAX_BLOCKS = 150;
  var NOISE = /cookie|consent|subscribe|newsletter|comment/i;
  var SKIP = {
    NAV: 1, ASIDE: 1, FOOTER: 1, FORM: 1, BUTTON: 1, INPUT: 1, SELECT: 1,
    TEXTAREA: 1, SCRIPT: 1, STYLE: 1, NOSCRIPT: 1, IFRAME: 1, SVG: 1,
    VIDEO: 1, AUDIO: 1, CANVAS: 1, OBJECT: 1, EMBED: 1, TEMPLATE: 1
  };
  var HEADING = { H1: 1, H2: 1, H3: 1, H4: 1, H5: 1, H6: 1 };

  function clean(value) {
    return String(value == null ? '' : value)
      .replace(/\u00a0/g, ' ')
      .replace(/[ \t\u200b]+/g, ' ')
      .replace(/ *\n */g, '\n')
      .replace(/\n{3,}/g, '\n\n')
      .replace(/^\s+|\s+$/g, '');
  }

  function attr(el, name) {
    return el && el.getAttribute ? (el.getAttribute(name) || '') : '';
  }

  function noisy(el) {
    if (attr(el, 'aria-hidden') === 'true') return true;
    if (attr(el, 'role') === 'navigation') return true;
    return NOISE.test(attr(el, 'class') + ' ' + attr(el, 'id'));
  }

  function shown(el) {
    var style = window.getComputedStyle ? window.getComputedStyle(el) : null;
    if (style && (style.display === 'none' || style.visibility === 'hidden')) return false;
    var rect = el.getBoundingClientRect ? el.getBoundingClientRect() : null;
    if (!rect) return true;
    return rect.width > 0 && rect.height > 0;
  }

  function textOf(el) {
    return clean(el.innerText);
  }

  // 代码块不能走 clean()：它会把换行边上的空格压掉，缩进就没了。
  function codeText(el) {
    return String(el.innerText == null ? '' : el.innerText)
      .replace(/\u00a0/g, ' ')
      .replace(/[ \t]+$/gm, '')
      .replace(/\n{3,}/g, '\n\n')
      .replace(/^\s+|\s+$/g, '');
  }

  function linksIn(el) {
    return el.querySelectorAll ? el.querySelectorAll('a') : [];
  }

  function scoreOf(el) {
    var raw = el.textContent || '';
    // 便宜的筛子先过一遍：太短的不是正文，长的再算链接密度。
    if (raw.length < 400) return -1;
    var text = textOf(el);
    if (!text.length) return -1;
    var linked = 0;
    var links = linksIn(el);
    for (var i = 0; i < links.length; i++) linked += (links[i].textContent || '').length;
    var density = linked / raw.length;
    if (density > 0.5) return -1;
    var blocks = el.querySelectorAll('p,li,blockquote,pre,h1,h2,h3,h4,h5,h6').length;
    return text.length * (1 - density) + blocks * 40;
  }

  function pick(selector) {
    var nodes = document.querySelectorAll(selector);
    var best = null;
    var bestScore = -1;
    for (var i = 0; i < nodes.length; i++) {
      var node = nodes[i];
      if (noisy(node) || !shown(node)) continue;
      var value = scoreOf(node);
      if (value > bestScore) {
        best = node;
        bestScore = value;
      }
    }
    return best;
  }

  var root = pick('article') || pick('[role=main]') || pick('main') ||
    pick('div,section') || document.body;

  var out = [];
  var lastKey = '';

  function push(kind, text, level, ordered) {
    if (out.length >= MAX_BLOCKS) return;
    if (!text || text.length < 2) return;
    // 相邻的同名标题只留第一份（站点常把标题在 header 和正文里各写一遍）；
    // 段落 / 列表不这么去重：重复的段落是内容，删了就是丢正文。
    var key = kind + '\u0000' + text;
    if (HEADING[kind.toUpperCase()]) {
      if (key === lastKey) return;
      lastKey = key;
    } else {
      lastKey = '';
    }
    var block = { kind: kind, text: text };
    if (level) block.level = level;
    if (ordered) block.ordered = true;
    out.push(block);
  }

  // 列表项自己的文字：子文本 + 行内元素，跳过嵌套列表 / 代码 / 引用 / 表格。
  function ownText(el) {
    var parts = [];
    var children = el.childNodes;
    for (var i = 0; i < children.length; i++) {
      var child = children[i];
      if (child.nodeType === 3) {
        parts.push(child.nodeValue || '');
        continue;
      }
      if (child.nodeType !== 1) continue;
      var tag = child.tagName;
      if (tag === 'UL' || tag === 'OL' || tag === 'TABLE' || tag === 'PRE' || tag === 'BLOCKQUOTE') continue;
      if (tag === 'BR') {
        parts.push('\n');
        continue;
      }
      parts.push(child.textContent || '');
    }
    return clean(parts.join(''));
  }

  function walk(node, listLevel) {
    var children = node.children || [];
    for (var i = 0; i < children.length; i++) {
      if (out.length >= MAX_BLOCKS) return;
      var el = children[i];
      var tag = el.tagName;
      if (SKIP[tag] || noisy(el) || !shown(el)) continue;
      if (tag === 'PRE') {
        push('pre', codeText(el), 0, false);
        continue;
      }
      if (tag === 'BLOCKQUOTE') {
        push('blockquote', textOf(el), 0, false);
        continue;
      }
      if (HEADING[tag]) {
        push(tag.toLowerCase(), textOf(el), Number(tag.charAt(1)), false);
        continue;
      }
      if (tag === 'FIGCAPTION') {
        push('figcaption', textOf(el), 0, false);
        continue;
      }
      if (tag === 'P') {
        push('p', textOf(el), 0, false);
        continue;
      }
      if (tag === 'LI') {
        var parent = el.parentNode;
        push('li', ownText(el), listLevel, parent && parent.tagName === 'OL');
        for (var j = 0; j < el.children.length; j++) {
          var nested = el.children[j];
          if (nested.tagName === 'UL' || nested.tagName === 'OL') walk(nested, listLevel + 1);
        }
        continue;
      }
      if (tag === 'UL' || tag === 'OL') {
        walk(el, listLevel);
        continue;
      }
      if (tag === 'TD' || tag === 'TH') {
        push('td', textOf(el), 0, false);
        continue;
      }
      if (tag === 'CODE') {
        push('code', codeText(el), 0, false);
        continue;
      }
      walk(el, listLevel);
    }
  }

  walk(root, 1);

  // 兜底：一块都没认出来，就当纯文本按行切段（老式站点）。
  if (!out.length) {
    var lines = clean(document.body.innerText).split(/\n+/);
    for (var i = 0; i < lines.length && out.length < MAX_BLOCKS; i++) {
      var line = clean(lines[i]);
      if (line.length >= 2) out.push({ kind: 'p', text: line });
    }
  }

  return JSON.stringify(out);
})();
''';
