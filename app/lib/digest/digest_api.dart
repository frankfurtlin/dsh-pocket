import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../diagnostics/pocket_log.dart';

/// 一条内容的中文 AI 摘要（主机侧生成，`items[].aiSummary`）。
///
/// 字段全是「可能没有」的：主机那边这一版还没上线、模型没跑成功、只回了一半
/// 字段，都会走到这里。读不出任何内容时 [fromJson] 返回 null，卡片和阅读器
/// 各自退回原文摘要那条路 —— 页面上不会出现一张空卡片。
class DigestAiSummary {
  const DigestAiSummary({required this.tldr, required this.points, required this.why});

  /// 一句话结论（中文）。
  final String tldr;

  /// 要点，主机按重要性排好；空列表表示没有。
  final List<String> points;

  /// 为什么值得看。
  final String why;

  bool get isEmpty => tldr.isEmpty && points.isEmpty && why.isEmpty;

  /// 解析一个 `aiSummary` 值。不是对象、`points` 不是数组、字段不是字符串、
  /// 或者三个字段都空，都当没有。
  static DigestAiSummary? fromJson(Object? json) {
    if (json is! Map) return null;
    final summary = DigestAiSummary(
      tldr: _text(json['tldr']),
      points: [
        // points 是数组才读；"x" 这种字符串、null、数字都当没有。
        for (final point in (json['points'] is List ? json['points'] as List : const []))
          if (point is String && point.trim().isNotEmpty) point.trim(),
      ],
      why: _text(json['why']),
    );
    return summary.isEmpty ? null : summary;
  }
}

/// 「AI 全文提炼」里的一段：小标题 + 正文。
///
/// 主机按 背景 / 核心结果 / 影响与限制 切段；这里只认两个字段都在的那些段，
/// 缺一个整段丢掉 —— 只有小标题、或者只有一坨没有来处的字，摆出来都不好读。
class DigestAiSection {
  const DigestAiSection({required this.h, required this.p});

  /// 小标题（「背景」「核心结果」「影响与限制」）。
  final String h;

  /// 这一段的话。
  final String p;

  static DigestAiSection? fromJson(Object? json) {
    if (json is! Map) return null;
    final h = _text(json['h']);
    final p = _text(json['p']);
    if (h.isEmpty || p.isEmpty) return null;
    return DigestAiSection(h: h, p: p);
  }
}

/// 「AI 全文提炼」：主机把原文压成几段带小标题的中文（`items[].aiDetail`）。
///
/// 和 [DigestAiSummary] 一样，整块可能没有、可能只回了一半：`sections` 一段都
/// 读不出来就返回 null，阅读器不摆这张卡。`basis` 记住这次读的是全文还是只有
/// 摘要 —— `summary` 时卡头下要写一行说明，别让人以为看的是全文。
class DigestAiDetail {
  const DigestAiDetail({required this.sections, required this.chars, required this.basis});

  final List<DigestAiSection> sections;

  /// 提炼用了多少字；主机没给（或不是数字）就是 0，卡头右侧那行不画。
  final int chars;

  /// `fullText` 或 `summary`；缺失 / null / 类型不对都收成空串。
  final String basis;

  bool get isEmpty => sections.isEmpty;

  /// 这次只拿到摘要、没取到全文：卡头下要说一句。
  bool get fromSummary => basis == 'summary';

  static DigestAiDetail? fromJson(Object? json) {
    if (json is! Map) return null;
    final detail = DigestAiDetail(
      sections: [
        // sections 是数组才读；字符串、null、对象都当没有。
        for (final entry in (json['sections'] is List ? json['sections'] as List : const []))
          ?DigestAiSection.fromJson(entry),
      ],
      chars: _int(json['chars']),
      basis: _text(json['basis']),
    );
    return detail.isEmpty ? null : detail;
  }
}

/// 「延伸阅读」里的一条：别处对同一件事的报道（`items[].related`）。
///
/// 标题或地址缺一条就整条丢掉：没有标题不知道是哪一条，没有地址点不开。
class DigestRelated {
  const DigestRelated({
    required this.title,
    required this.url,
    required this.source,
    required this.publishedAt,
    required this.reason,
  });

  final String title;
  final String url;
  final String source;
  final String publishedAt;

  /// 为什么和这一条有关（「同为 Gemini 4 的报道」）。
  final String reason;

  static DigestRelated? fromJson(Object? json) {
    if (json is! Map) return null;
    final title = _text(json['title']);
    final url = _text(json['url']);
    if (title.isEmpty || url.isEmpty) return null;
    return DigestRelated(
      title: title,
      url: url,
      source: _text(json['source']),
      publishedAt: _text(json['publishedAt']),
      reason: _text(json['reason']),
    );
  }
}

/// 字符串才认，别的类型（数字、null、对象）当空。
String _text(Object? value) => value is String ? value.trim() : '';

/// 数字（也接受纯数字字符串）才认，别的当 0；负数夹到 0，免得「约 -3 字」。
int _int(Object? value) {
  final parsed = value is num ? value.toInt() : (value is String ? int.tryParse(value.trim()) : null);
  return parsed == null || parsed < 0 ? 0 : parsed;
}

double _double(Object? value) {
  final parsed = value is num ? value.toDouble() : (value is String ? double.tryParse(value.trim()) : null);
  return parsed == null || parsed < 0 ? 0 : parsed;
}

/// 服务端「兴趣摘要」里的一条内容。
class DigestItem {
  const DigestItem({
    required this.id,
    required this.title,
    required this.summary,
    required this.source,
    required this.url,
    required this.publishedAt,
    required this.tags,
    this.tier = '',
    this.feedAt = '',
    this.rank = 0,
    this.score = 0,
    this.aiSummary,
    this.aiDetail,
    this.related = const [],
  });

  final String id;
  final String title;
  final String summary;
  final String source;
  final String url;
  final String publishedAt;
  final List<String> tags;

  /// 服务端分的重要度：P0 突发 / P1 重要 / P2 值得看 / P3 背景；旧数据为空。
  final String tier;

  /// 这一条属于哪一批（时间线批次号 timestamp），列表按它分日期；旧数据可能为空。
  final String feedAt;

  /// 排序分量；列表里按天挑「重要」时用，避免只按日期先后。
  final double rank;
  final double score;

  /// 中文 AI 摘要；主机还没生成时是 null（列表与阅读器都退回 [summary]）。
  final DigestAiSummary? aiSummary;

  /// 「AI 全文提炼」；主机没给（或者一段都读不出来）时是 null，阅读器不摆那张卡。
  final DigestAiDetail? aiDetail;

  /// 「延伸阅读」：别处对同一件事的报道，0–3 条。列表卡片不摆，只有阅读器用。
  final List<DigestRelated> related;

  /// 有没有能显示的 AI 摘要：有对象、且里面至少有一句能读的话。列表卡片按它
  /// 分两种排法，阅读器按它决定卡片正文（解析时全空的摘要已经变成 null，
  /// 这里再兜一层手写的空对象）。
  bool get hasAiSummary => aiSummary?.isEmpty == false;

  static DigestItem? fromJson(Object? json) {
    if (json is! Map) return null;
    final title = (json['title'] as String? ?? '').trim();
    if (title.isEmpty) return null;
    final related = [
      // related 是数组才读；字符串、null、对象都当没有。
      for (final entry in (json['related'] is List ? json['related'] as List : const []))
        ?DigestRelated.fromJson(entry),
    ];
    return DigestItem(
      id: json['id'] as String? ?? title,
      tier: (json['tier'] as String? ?? '').trim(),
      feedAt: (json['feedAt'] as String? ?? '').trim(),
      rank: _double(json['rank']),
      score: _double(json['score']),
      title: title,
      summary: (json['summary'] as String? ?? '').trim(),
      source: json['source'] as String? ?? '',
      url: json['url'] as String? ?? '',
      publishedAt: json['publishedAt'] as String? ?? '',
      tags: [
        for (final t in (json['tags'] as List? ?? const []))
          if (t is String && t.isNotEmpty) t,
      ],
      aiSummary: DigestAiSummary.fromJson(json['aiSummary']),
      aiDetail: DigestAiDetail.fromJson(json['aiDetail']),
      // 主机给 0–3 条；多了也只摆前三条 —— 阅读器里它是「看看别家怎么说」，
      // 不是第二份列表。先解析再截断，坏条目不能把后面的好条目顶掉。
      related: related.take(3).toList(),
    );
  }
}

/// `/timeline` 一页：条目 + 下一页游标。
class DigestTimelinePage {
  const DigestTimelinePage({required this.items, this.nextCursor, required this.hasMore});

  final List<DigestItem> items;
  final String? nextCursor;
  final bool hasMore;

  static const empty = DigestTimelinePage(items: [], hasMore: false);

  static DigestTimelinePage parse(Object? json) {
    final map = json is Map ? json : const {};
    return DigestTimelinePage(
      items: [
        for (final entry in (map['items'] is List ? map['items'] as List : const [])) ?DigestItem.fromJson(entry),
      ],
      nextCursor: map['nextCursor'] is String && (map['nextCursor'] as String).isNotEmpty
          ? map['nextCursor'] as String
          : null,
      hasMore: map['hasMore'] == true,
    );
  }
}

/// `/search` 一页：条目 + 下一页 offset。
class DigestSearchResults {
  const DigestSearchResults({required this.items, required this.hasMore, this.nextOffset});

  final List<DigestItem> items;
  final bool hasMore;
  final int? nextOffset;

  static const empty = DigestSearchResults(items: [], hasMore: false);

  static DigestSearchResults parse(Object? json) {
    final map = json is Map ? json : const {};
    return DigestSearchResults(
      items: [
        for (final entry in (map['items'] is List ? map['items'] as List : const [])) ?DigestItem.fromJson(entry),
      ],
      hasMore: map['hasMore'] == true,
      nextOffset: map['nextOffset'] is num ? (map['nextOffset'] as num).toInt() : null,
    );
  }
}

/// 一次读到的摘要：条目 + 开关状态 + 生成时间。
class DigestSnapshot {
  const DigestSnapshot({required this.items, required this.enabled, required this.generatedAt});

  final List<DigestItem> items;
  final bool enabled;
  final String generatedAt;

  static const empty = DigestSnapshot(items: [], enabled: true, generatedAt: '');

  bool get isEmpty => items.isEmpty;

  /// 解析服务端那份 JSON。字段缺失或坏掉时按能读多少读多少 —— 页面上宁可少一条，
  /// 也不要整页报错。
  static DigestSnapshot parse(String raw, {required bool enabled}) {
    if (raw.isEmpty) return DigestSnapshot(items: const [], enabled: enabled, generatedAt: '');
    try {
      final root = jsonDecode(raw);
      if (root is! Map) return DigestSnapshot(items: const [], enabled: enabled, generatedAt: '');
      final items = [for (final entry in (root['items'] as List? ?? const [])) ?DigestItem.fromJson(entry)];
      return DigestSnapshot(items: items, enabled: enabled, generatedAt: root['generatedAt'] as String? ?? '');
    } catch (_) {
      return DigestSnapshot(items: const [], enabled: enabled, generatedAt: '');
    }
  }
}

/// 服务端每天 08:15 / 18:15 的简报（`summary.json`）：最新版 top 8。
///
/// 消息页把它当作默认的阅读单位；独立于时间线，不随 20 条一页的分页变化。
class DigestSummary {
  const DigestSummary({required this.id, required this.at, required this.items});

  /// `20261222-18` 这种版本号；「今天看完了」按它记。
  final String id;

  /// 生成时间（ISO 8601，带时区）。
  final String at;
  final List<DigestItem> items;

  static const empty = DigestSummary(id: '', at: '', items: []);

  bool get isEmpty => items.isEmpty;

  DateTime? get localTime => DateTime.tryParse(at)?.toLocal();

  static DigestSummary parse(Object? json) {
    final map = json is Map ? json : const {};
    return DigestSummary(
      id: map['id'] is String ? (map['id'] as String).trim() : '',
      at: map['at'] is String ? (map['at'] as String).trim() : '',
      items: [
        for (final entry in (map['items'] is List ? map['items'] as List : const [])) ?DigestItem.fromJson(entry),
      ],
    );
  }
}

/// 一批推送（服务端每小时一轮、按内容决定发不发，留最近 30 天）。
class DigestBatch {
  const DigestBatch({required this.id, required this.at, required this.count, required this.titles});

  final String id;

  /// `generatedAt` 原文（ISO 8601，带 +08:00）。
  final String at;
  final int count;

  /// 这批的标题（服务端只给前 120 字，列表页够用；详情再取全文）。
  final List<String> titles;

  /// 本地时间显示用；解析不了返回 null。
  DateTime? get localTime => DateTime.tryParse(at)?.toLocal();

  /// `generatedAt` → 批次 id，和服务端 `write_history` 同一条规则
  /// （`2026-12-10T06:18:20+08:00` → `20261210-0618`）。前 16 位不够就是空串。
  static String idOfAt(String at) {
    if (at.length < 16) return '';
    return at.substring(0, 16).replaceAll('-', '').replaceFirst('T', '-').replaceAll(':', '');
  }

  static DigestBatch? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'] as String? ?? '';
    if (id.isEmpty) return null;
    return DigestBatch(
      id: id,
      at: json['at'] as String? ?? '',
      count: (json['count'] as num?)?.toInt() ?? 0,
      titles: [
        for (final t in (json['titles'] as List? ?? const []))
          if (t is String && t.trim().isNotEmpty) t.trim(),
      ],
    );
  }
}

/// `history/index.json` 的解析结果（坏条目跳过，不整页报错）。
class DigestHistoryIndex {
  const DigestHistoryIndex(this.batches);

  final List<DigestBatch> batches;

  static const empty = DigestHistoryIndex([]);

  bool get isEmpty => batches.isEmpty;

  static DigestHistoryIndex parse(String raw) {
    if (raw.isEmpty) return empty;
    try {
      final root = jsonDecode(raw);
      if (root is! Map) return empty;
      final batches = [for (final entry in (root['batches'] as List? ?? const [])) ?DigestBatch.fromJson(entry)]
        ..sort((a, b) => b.id.compareTo(a.id));
      return DigestHistoryIndex(batches);
    } catch (_) {
      return empty;
    }
  }
}

/// 服务端那一份摘要所在的目录（`.../digest.json` 去掉文件名）；拿不到返回 null。
String? digestDirectoryOf(String? manifestUrl) {
  if (manifestUrl == null || manifestUrl.isEmpty) return null;
  final cut = manifestUrl.lastIndexOf('/');
  if (cut <= 'https://'.length) return null;
  return manifestUrl.substring(0, cut + 1);
}

/// 摘要的默认地址。Android 上由 Kotlin 侧（`DigestSync.DEFAULT_URL`）记着，
/// 别处没有那个插件，用同一条默认地址。
const digestDefaultUrl = 'https://hermes.frankfurtlin.top/pocket/r4itxgctmgwxby1pw102/digest.json';

/// 兴趣推送开关，给没有 Kotlin 侧的系统存在这里（Android 存在 DigestSync
/// 自己的 preferences 里）。
const _enabledKey = 'digest.enabled';

/// 兴趣摘要从哪来。
///
/// Android 上有 Kotlin 侧（`DigestSync`）：后台每小时拉一次、缓存到本地，
/// 通知和开关也归它。其它系统（iOS、HarmonyOS）没有这个插件，调通道会抛
/// MissingPluginException，页面只剩一行「这次没拉到新内容」—— 那边同一份 JSON
/// 在这里用纯 Dart 拉（[_getJson]；推送历史本来就这么读）。
/// A feed in the source manager: defaults from the server or a custom RSS/Atom.
class DigestFeed {
  const DigestFeed({required this.name, required this.url, required this.topic});

  final String name;
  final String url;
  final String topic;

  Map<String, Object?> toJson() => {'name': name, 'url': url, 'topic': topic};

  static DigestFeed? fromJson(Object? json) {
    if (json is! Map) return null;
    final name = (json['name'] as String? ?? '').trim();
    final url = (json['url'] as String? ?? '').trim();
    if (name.isEmpty || url.isEmpty) return null;
    return DigestFeed(name: name, url: url, topic: (json['topic'] as String? ?? '').trim());
  }
}

class DigestSources {
  const DigestSources({
    required this.disabled,
    required this.feeds,
    required this.defaultFeeds,
    required this.builtin,
    required this.topics,
  });

  final Set<String> disabled;
  final List<DigestFeed> feeds;
  final List<DigestFeed> defaultFeeds;
  final List<String> builtin;
  final List<String> topics;

  static DigestSources parse(Object? json) {
    final map = json is Map ? json : const {};
    List<DigestFeed> feedsOf(String key) => [
      for (final entry in (map[key] is List ? map[key] as List : const [])) ?DigestFeed.fromJson(entry),
    ];
    return DigestSources(
      disabled: {
        for (final v in (map['disabled'] is List ? map['disabled'] as List : const []))
          if (v is String) v,
      },
      feeds: feedsOf('feeds'),
      defaultFeeds: feedsOf('defaultFeeds'),
      builtin: [
        for (final v in (map['builtin'] is List ? map['builtin'] as List : const []))
          if (v is String) v,
      ],
      topics: [
        for (final t in (map['topics'] is List ? map['topics'] as List : const []))
          if (t is Map && (t['label'] as String? ?? '').isNotEmpty) t['label'] as String,
      ],
    );
  }
}

class DigestApi {
  const DigestApi._();

  static const _channel = MethodChannel('top.frankfurtlin.dshfusion/digest');

  /// 有没有 Kotlin 侧。测试跑在桌面上，永远不是 Android：要通道的用例把它置
  /// true，并自己 mock 通道。
  @visibleForTesting
  static bool native = Platform.isAndroid;

  /// 页面用：走的是 Kotlin 通道（真机），还是直连 feed 地址（桌面/测试）。
  static bool get isNative => native;

  /// 非 Android 读的那条摘要地址；测试把它指向本机服务器。
  @visibleForTesting
  static String feedUrl = digestDefaultUrl;

  /// 这里读到的上一份摘要及其时间。切回 tab 会立刻再问一次，[_fresh] 之内就
  /// 读内存，不重复打请求（服务端按内容换批次，进页面会静默刷新）。
  static DigestSnapshot? _last;
  static DateTime? _lastRead;
  static const _fresh = Duration(minutes: 10);

  /// 最近几次成功的 `/timeline` 第一页，按日期（`''` 是全部日期）分开。
  /// tab 切换会销毁页面；下次进来先用同一日期的上一页铺第一屏，不能把别的
  /// 日期的列表或较旧的 digest.json 当今天的内容先画出来。
  static final Map<String, DigestTimelinePage> _timelineCache = {};

  /// 最近一次成功的 `summary.json`。和 timeline 一样，切回 tab 先用它铺第一屏。
  static DigestSummary? _lastSummary;

  /// 给消息页的同步首屏：同一天有缓存才用；`null` 时再由 [load] 的旧摘要兜底。
  static DigestTimelinePage? cachedTimelineFor(String? date) => _timelineCache[date ?? ''];

  /// 兼容旧调用：不带日期的那一页。
  static DigestTimelinePage? get cachedTimeline => cachedTimelineFor(null);

  static void rememberTimeline(DigestTimelinePage page, {String? date}) {
    final key = date ?? '';
    _timelineCache[key] = page;
    while (_timelineCache.length > 4) {
      _timelineCache.remove(_timelineCache.keys.first);
    }
  }

  static DigestSummary? get cachedSummary => _lastSummary;

  static void rememberSummary(DigestSummary summary) {
    _lastSummary = summary;
  }

  /// 消息页第一页 / 下一批：服务端 `/timeline` 按条分页，不一次拉全部历史。
  /// [date] 是 `YYYY-MM-DD`，只返回那一天的批次（按 Asia/Shanghai 切日）。
  static Future<DigestTimelinePage> timeline({String? cursor, int limit = 20, String? date}) async {
    final base = await directory();
    if (base == null) return DigestTimelinePage.empty;
    final query = <String, String>{'limit': '$limit'};
    if (cursor != null && cursor.isNotEmpty) query['cursor'] = cursor;
    if (date != null && date.isNotEmpty) query['date'] = date;
    final uri = Uri.parse('${base}timeline').replace(queryParameters: query);
    final raw = await _getJson(uri.toString());
    return DigestTimelinePage.parse(jsonDecode(raw));
  }

  /// 最新一份每日简报。消息页默认显示它；它不可用时再退回时间线。
  static Future<DigestSummary> summary() async {
    final base = await directory();
    if (base == null) return DigestSummary.empty;
    final raw = await _getJson('${base}summary.json');
    final summary = DigestSummary.parse(jsonDecode(raw));
    if (!summary.isEmpty && summary.id.isNotEmpty) _lastSummary = summary;
    return summary;
  }

  /// 搜索全部历史（标题、摘要、全文提炼）；q 为空返回空页。
  static Future<DigestSearchResults> search(String query, {int offset = 0, int limit = 20}) async {
    final base = await directory();
    if (base == null || query.trim().isEmpty) return DigestSearchResults.empty;
    final uri = Uri.parse('${base}search')
        .replace(queryParameters: {'q': query.trim(), 'offset': '$offset', 'limit': '$limit'});
    final raw = await _getJson(uri.toString());
    return DigestSearchResults.parse(jsonDecode(raw));
  }

  /// 只读开关（设置里的兴趣推送二级页用），不触发网络拉取。
  static Future<bool> enabled() async {
    if (!native) return _readEnabled();
    final result = await _channel.invokeMapMethod<String, Object?>('load');
    return result?['enabled'] as bool? ?? true;
  }

  /// 订阅源配置（GET /sources）：内置源开关 + 自定义 RSS/Atom。  /// 订阅源配置（GET /sources）：内置源开关 + 自定义 RSS/Atom。
  static Future<DigestSources> loadSources() async {
    final base = await directory();
    if (base == null) return DigestSources.parse(const {});
    final raw = await _getJson('${base}sources');
    return DigestSources.parse(jsonDecode(raw));
  }

  /// 保存订阅源。服务端会逐个抓取新源验证，失败抛出带用户可读原因的异常。
  static Future<void> saveSources({required Set<String> disabled, required List<DigestFeed> feeds}) async {
    final base = await directory();
    if (base == null) throw const HttpException('no feed directory');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.postUrl(Uri.parse('${base}sources')).timeout(const Duration(seconds: 10));
      request.headers.contentType = ContentType.json;
      request.write(
        jsonEncode({
          'disabled': disabled.toList(),
          'feeds': [for (final f in feeds) f.toJson()],
        }),
      );
      final response = await request.close().timeout(const Duration(seconds: 30));
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != HttpStatus.ok) {
        String message = 'HTTP ${response.statusCode}';
        try {
          final json = jsonDecode(body);
          if (json is Map && json['error'] is String) message = json['error'] as String;
        } catch (_) {}
        throw HttpException(message, uri: Uri.parse('${base}sources'));
      }
    } finally {
      client.close(force: true);
    }
  }

  /// 阅读回执：手指按下卡片时上报一条，服务端据此算来源/方向点击率。
  ///
  /// 只在正式 feed 地址上发（测试把 [feedUrl] 指到本机，不产生外部请求）；
  /// 失败静默——回执永远不该影响阅读。
  static Future<void> reportSeen(DigestItem item) async {
    if (feedUrl != digestDefaultUrl) return;
    final base = feedUrl.endsWith('/digest.json') ? feedUrl.substring(0, feedUrl.length - '/digest.json'.length) : '';
    if (base.isEmpty) return;
    final body = jsonEncode({
      'events': [
        {
          'event': 'read',
          'id': item.id,
          'source': item.source,
          'tags': item.tags,
          'ts': DateTime.now().toUtc().toIso8601String(),
        },
      ],
    });
    try {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
      final request = await client.postUrl(Uri.parse('$base/feedback'));
      request.headers.contentType = ContentType.json;
      request.write(body);
      final response = await request.close().timeout(const Duration(seconds: 5));
      await response.drain<void>();
      client.close(force: true);
    } catch (_) {
      // 回执是锦上添花：网络失败不打扰阅读
    }
  }

  /// 清掉这里读到的缓存（测试用来把节流归零）。
  @visibleForTesting
  static void forgetCached() {
    _last = null;
    _lastRead = null;
    _timelineCache.clear();
    _lastSummary = null;
  }

  /// 读缓存的摘要；离线可用（Android 由 Kotlin 侧缓存，别处读本机那次）。
  static Future<DigestSnapshot> load() async {
    if (!native) {
      final last = _last;
      final at = _lastRead;
      if (last != null && at != null && DateTime.now().difference(at) < _fresh) return last;
      return _readFeed();
    }
    final result = await _channel.invokeMapMethod<String, Object?>('load');
    final enabled = result?['enabled'] as bool? ?? true;
    final json = result?['json'] as String? ?? '';
    return DigestSnapshot.parse(json, enabled: enabled);
  }

  /// 手动刷新一次（页面下拉）。返回最新快照。
  static Future<DigestSnapshot> refresh() async {
    if (!native) {
      final snapshot = await _readFeed();
      PocketLog.instance.log('digest_refresh', {'fresh': true, 'items': snapshot.items.length});
      return snapshot;
    }
    final result = await _channel.invokeMapMethod<String, Object?>('refresh');
    final json = result?['json'] as String? ?? '';
    final snapshot = DigestSnapshot.parse(json, enabled: true);
    PocketLog.instance.log('digest_refresh', {'fresh': result?['fresh'], 'items': snapshot.items.length});
    return snapshot;
  }

  /// 摘要目录（Android 用 Kotlin 侧记下的地址推出来，别处就是 [feedUrl]）。
  static Future<String?> directory() async {
    if (!native) return digestDirectoryOf(feedUrl);
    final result = await _channel.invokeMapMethod<String, Object?>('load');
    return digestDirectoryOf(result?['url'] as String?);
  }

  /// 推送历史：读服务端的 `history/index.json`。失败抛异常，页面显示重试。
  static Future<DigestHistoryIndex> history() async {
    final base = await directory();
    if (base == null) return DigestHistoryIndex.empty;
    final raw = await _getJson('${base}history/index.json');
    final index = DigestHistoryIndex.parse(raw);
    PocketLog.instance.log('digest_history', {'batches': index.batches.length});
    return index;
  }

  /// 测试钩子：把 history / 批次的 HTTP 拉取换成假函数（生产为 null，走真网络）。
  /// 消息页的无限加载要能离线测，否则每个用例都得起一个 HTTP 服务。
  @visibleForTesting
  static Future<String> Function(String url)? jsonFetcher;

  /// 某一批的全部条目（消息页滑到那一批时才取）。
  static Future<List<DigestItem>> batchItems(String id) async {
    final base = await directory();
    if (base == null) return const [];
    final raw = await _getJson('${base}history/$id.json');
    try {
      final root = jsonDecode(raw);
      if (root is! Map) return const [];
      return [for (final entry in (root['items'] as List? ?? const [])) ?DigestItem.fromJson(entry)];
    } catch (_) {
      return const [];
    }
  }

  /// 一个很小的只读 GET：不走 App 的 HTTP 栈，历史自己用（测试可换掉）。
  static Future<String> _getJson(String url) => (jsonFetcher ?? _httpGetJson)(url);

  static Future<String> _httpGetJson(String url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 15));
      request.headers.set(HttpHeaders.userAgentHeader, 'dsh-pocket/1.0');
      final response = await request.close().timeout(const Duration(seconds: 20));
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw HttpException('HTTP ${response.statusCode}', uri: Uri.parse(url));
      }
      return await response.transform(utf8.decoder).join();
    } finally {
      client.close(force: true);
    }
  }

  /// 拉一次摘要（非 Android），带上本机记着的开关。
  static Future<DigestSnapshot> _readFeed() async {
    final snapshot = DigestSnapshot.parse(await _getJson(feedUrl), enabled: await _readEnabled());
    _last = snapshot;
    _lastRead = DateTime.now();
    return snapshot;
  }

  static Future<bool> _readEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_enabledKey) ?? true;
  }

  /// 开关。Android 交给 Kotlin 侧（它决定后台任务跑不跑）；别处存在本机，
  /// 那边的后台推送本来就不存在，打开页面照常拉。
  static Future<bool> setEnabled(bool enabled) async {
    if (!native) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_enabledKey, enabled);
      // 内存里那份跟着改，免得 [_fresh] 之内读回旧值把开关弹回去。
      if (_last case final last?) {
        _last = DigestSnapshot(items: last.items, enabled: enabled, generatedAt: last.generatedAt);
      }
      return enabled;
    }
    final result = await _channel.invokeMethod<bool>('setEnabled', enabled);
    return result ?? enabled;
  }

  /// 打开过页面，把当前条目记成已提示，避免下次又弹通知。没有通知的系统上什么
  /// 也不做。
  static Future<void> markSeen() async {
    if (!native) return;
    await _channel.invokeMethod<void>('markSeen');
  }

  /// 消息页已经显示某一版每日简报：记下这个 id，后台之后不再为这一版补弹
  /// 「每日简报」通知。只在不能倒退到旧版时写；没有通知的系统上什么也不做。
  static Future<void> markSummarySeen(String id) async {
    final trimmed = id.trim();
    if (!native || trimmed.isEmpty) return;
    await _channel.invokeMethod<void>('markSummarySeen', trimmed);
  }
}
