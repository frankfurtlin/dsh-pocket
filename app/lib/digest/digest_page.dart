import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../ui/common/empty_view.dart';
import '../ui/shell/page_frame.dart' show AppPage, GlassIconButton;
import '../ui/theme/app_icons.dart';
import '../ui/theme/theme.dart';
import 'digest_api.dart';
import 'digest_read_state.dart';
import 'digest_reader_page.dart';
import 'digest_search_page.dart';
import 'digest_tile.dart';

/// 「消息」tab：先给最新一份每日简报（服务端 top 8），未读只算它和之后的 P0，
/// 其余内容默认收进「全部历史」。没有简报时退回原来的按日期时间线。
///
/// 长期保留所有历史；时间线仍然 20 条一页、滚到底再加载。切回 tab 先用上一次
/// 成功的简报/时间线首屏，不在首屏放旧 digest.json 再被换掉。
class DigestPage extends StatefulWidget {
  const DigestPage({super.key});

  @override
  State<DigestPage> createState() => _DigestPageState();
}

class _DigestPageState extends State<DigestPage> {
  final _scroll = ScrollController();
  final _readStore = DigestReadStore();

  static const _pageSize = 20;
  static const _prefetch = 600;

  final List<DigestItem> _items = [];
  final Set<String> _seen = {};
  final Set<String> _read = {};
  String _snapshotAt = '';

  DigestSummary? _summary;
  String? _doneSummary;
  DateTime? _through;
  int _doneToken = 0;

  String? _nextCursor;
  bool _hasMore = true;
  bool _loading = true;
  bool _refreshing = false;
  bool _loadingMore = false;
  bool _historyOpen = false;
  String? _error;
  String? _moreError;
  AppLifecycleListener? _lifecycle;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (_scroll.hasClients && _scroll.offset > 80) return; // 翻到下面时不强拉回顶部
        unawaited(_refreshAll());
      },
    );
    final summary = DigestApi.cachedSummary;
    if (summary != null && !summary.isEmpty) {
      _summary = summary;
      _loading = false;
      unawaited(DigestApi.markSummarySeen(summary.id));
    }
    final cached = DigestApi.cachedTimeline;
    if (cached != null) {
      _items.addAll(cached.items);
      _seen.addAll(cached.items.map((item) => item.id));
      _nextCursor = cached.nextCursor;
      _hasMore = cached.hasMore;
    }
    _load();
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  bool get _historyVisible => _summary == null || _historyOpen;

  void _onScroll() {
    if (!_historyVisible) return;
    final position = _scroll.hasClients ? _scroll.position : null;
    if (position == null || position.extentAfter > _prefetch) return;
    if (!_loadingMore && _hasMore && _moreError == null) unawaited(_loadMore());
  }

  Future<void> _loadReadState() async {
    final read = await _readStore.load();
    final done = await _readStore.loadDoneSummary();
    final through = await _readStore.loadThrough();
    if (!mounted) return;
    setState(() {
      _read
        ..clear()
        ..addAll(read);
      _doneSummary = done;
      _through = through;
    });
  }

  Future<void> _load() async {
    // 读状态要先回来，摘要才算得出未读；两个网络请求可以并行。
    await _loadReadState();
    await Future.wait([_loadSummary(), _refreshFirstPage(silent: _items.isNotEmpty)]);
    if (!mounted) return;
    if (_summary == null && _items.isEmpty) {
      await _loadSnapshotFallback();
      if (!mounted) return;
    }
    _archiveThroughSummary();
    unawaited(DigestApi.markSeen());
    setState(() => _loading = false);
    _scheduleFill();
  }

  Future<void> _loadSnapshotFallback() async {
    try {
      final snapshot = await DigestApi.load();
      if (!mounted || _items.isNotEmpty) return;
      setState(() {
        _items
          ..clear()
          ..addAll(snapshot.items);
        _seen
          ..clear()
          ..addAll(snapshot.items.map((item) => item.id));
        _snapshotAt = snapshot.generatedAt;
        _nextCursor = null;
        _hasMore = false;
        _error = null;
      });
    } catch (_) {
      // 摘要和时间线都拿不到时才退到这里；连缓存也没有就保留错误页。
    }
  }

  Future<void> _refreshAll() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      await Future.wait([_loadSummary(), _refreshFirstPage(silent: true)]);
      if (_summary == null && _items.isEmpty) {
        await _loadSnapshotFallback();
        if (!mounted) return;
      }
      _archiveThroughSummary();
    } finally {
      if (mounted) {
        setState(() => _refreshing = false);
        _scheduleFill();
      }
    }
  }

  Future<void> _loadSummary() async {
    try {
      final summary = await DigestApi.summary();
      if (!mounted || summary.isEmpty || summary.id.isEmpty) return;
      DigestApi.rememberSummary(summary);
      setState(() {
        _summary = summary;
        _error = null;
      });
      // 用户已经看到这一版简报；后台之后不必再为它补一条通知。
      unawaited(DigestApi.markSummarySeen(summary.id));
    } catch (_) {
      // 摘要不可用时保留手里那份；完全没有就走时间线/旧摘要兜底。
    }
  }

  Future<void> _refreshFirstPage({bool silent = false}) async {
    try {
      final page = await DigestApi.timeline(limit: _pageSize);
      if (!mounted) return;
      DigestApi.rememberTimeline(page);
      setState(() {
        _items
          ..clear()
          ..addAll(page.items);
        _seen
          ..clear()
          ..addAll(page.items.map((item) => item.id));
        _nextCursor = page.nextCursor;
        _hasMore = page.hasMore;
        _moreError = null;
        _error = null;
      });
      _scheduleFill();
    } catch (error) {
      if (!mounted) return;
      if (_items.isEmpty && !silent) {
        setState(() {
          _error = '$error';
        });
      }
      // 有缓存/旧内容时刷新失败保留旧内容，不打断阅读。
    }
  }

  Future<void> _loadMore() async {
    final cursor = _nextCursor;
    if (cursor == null || _loadingMore || !_hasMore) return;
    setState(() {
      _loadingMore = true;
      _moreError = null;
    });
    try {
      final page = await DigestApi.timeline(cursor: cursor, limit: _pageSize);
      if (!mounted) return;
      setState(() {
        for (final item in page.items) {
          if (_seen.add(item.id)) _items.add(item);
        }
        _nextCursor = page.nextCursor;
        _hasMore = page.hasMore;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _moreError = '$error');
    } finally {
      if (mounted) {
        setState(() => _loadingMore = false);
        _scheduleFill();
      }
    }
  }

  void _scheduleFill() {
    if (!_historyVisible) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final position = _scroll.hasClients ? _scroll.position : null;
      if (position == null || position.extentAfter > _prefetch) return;
      if (!_loadingMore && _hasMore && _moreError == null) unawaited(_loadMore());
    });
  }

  /// 早于简报生成时间的归档内容按已读算；新条目仍靠精确 id/水位线。
  void _archiveThroughSummary() {
    final summary = _summary;
    if (summary == null) return;
    final at = DateTime.tryParse(summary.at);
    if (at == null) return;
    final through = _through;
    if (through != null && !at.isAfter(through)) return;
    setState(() => _through = at);
    unawaited(_readStore.saveThrough(at));
  }

  bool get _briefDone => _summary != null && _doneSummary == _summary!.id;

  bool _briefRead(DigestItem item) => _briefDone || _read.contains(item.id);

  bool _isRead(DigestItem item) => _read.contains(item.id) || digestReadByThrough(item.feedAt, _through);

  /// 简报条目只看精确 id；水位线和「版本已完成」都不能替代点开记录，否则
  /// 点开简报不会消圆点，或撤销「今天看完了」后这次点开也会被忘掉。
  bool _isReadForMark(DigestItem item) {
    if (_summary?.items.any((entry) => entry.id == item.id) ?? false) {
      return _read.contains(item.id);
    }
    return _isRead(item);
  }

  List<DigestItem> get _breaking {
    final summary = _summary;
    if (summary == null) return const [];
    final summaryIds = {for (final item in summary.items) item.id};
    final summaryAt = DateTime.tryParse(summary.at);
    return [
      for (final item in _items)
        if (item.tier == 'P0' &&
            !summaryIds.contains(item.id) &&
            !_isRead(item) &&
            (summaryAt == null || _after(item.feedAt, summaryAt)))
          item,
    ];
  }

  static bool _after(String at, DateTime point) {
    final time = DateTime.tryParse(at);
    return time != null && time.isAfter(point);
  }

  List<DigestItem> get _archiveItems {
    final summary = _summary;
    if (summary == null) return const [];
    final summaryIds = {for (final item in summary.items) item.id};
    final breaking = {for (final item in _breaking) item.id};
    return [
      for (final item in _items)
        if (!summaryIds.contains(item.id) && !breaking.contains(item.id)) item,
    ];
  }

  bool get _hasUnreadToday {
    final summary = _summary;
    if (summary == null) return false;
    if (summary.items.any((item) => !_briefRead(item))) return true;
    return _breaking.isNotEmpty;
  }

  Future<void> _doneToday() async {
    final summary = _summary;
    if (summary == null || !_hasUnreadToday) return;
    final priorDone = _doneSummary;
    final priorThrough = _through;
    final token = ++_doneToken;
    final now = DateTime.now().toUtc();
    final nextThrough = _through == null || now.isAfter(_through!) ? now : _through;
    setState(() {
      _doneSummary = summary.id;
      _through = nextThrough;
    });
    await _readStore.saveDoneSummary(summary.id);
    await _readStore.saveThrough(nextThrough);
    if (!mounted || token != _doneToken) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final l10n = context.l10n;
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(l10n.digestBriefDoneToast),
          duration: const Duration(seconds: 6),
          action: SnackBarAction(
            label: l10n.digestBriefUndo,
            onPressed: () {
              if (!mounted || token != _doneToken) return;
              setState(() {
                _doneSummary = priorDone;
                _through = priorThrough;
              });
              unawaited(_readStore.saveDoneSummary(priorDone));
              unawaited(_readStore.saveThrough(priorThrough));
            },
          ),
        ),
      );
  }

  void _markSeen(DigestItem item) {
    if (_isReadForMark(item)) return;
    setState(() => _read.add(item.id));
    unawaited(_readStore.mark(item.id, _read));
    unawaited(DigestApi.reportSeen(item));
  }

  Future<void> _open(DigestItem item) async {
    _markSeen(item);
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DigestReaderPage(item: item)));
  }

  Future<void> _openSearch() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DigestSearchPage()));
  }

  /// 按推送日期分组；缓存里没有 feedAt 的旧条目用当前快照时间兜底。
  List<_DayGroup> _groupsOf(Iterable<DigestItem> items) {
    final groups = <String, _DayGroup>{};
    final order = <String>[];
    for (final item in items) {
      final raw = item.feedAt.isNotEmpty ? item.feedAt : (_snapshotAt.isNotEmpty ? _snapshotAt : item.publishedAt);
      final local = DateTime.tryParse(raw)?.toLocal();
      final key = local == null ? 'unknown' : '${local.year}-${local.month}-${local.day}';
      final group = groups.putIfAbsent(key, () {
        order.add(key);
        return _DayGroup(date: local, items: []);
      });
      group.items.add(item);
    }
    return [for (final key in order) groups[key]!];
  }

  /// 每天只在“例外”上挂标签：至多 1 条突发、2 条重要，且不能全组都是标签
  /// （全组都标等于没标）。会随已加载条目重算，标签始终落在当前可见的最高分上。
  Map<String, String> _tagsFor(List<DigestItem> day) {
    final tags = <String, String>{};
    if (day.isEmpty) return tags;
    final ranked = [...day]
      ..sort((a, b) {
        final r = b.rank.compareTo(a.rank);
        return r != 0 ? r : b.score.compareTo(a.score);
      });
    final p0 = ranked.where((item) => item.tier == 'P0').take(1).toList();
    for (final item in p0) {
      tags[item.id] = 'P0';
    }
    final p1 = ranked.where((item) => item.tier == 'P1' && !tags.containsKey(item.id)).take(2).toList();
    for (final item in p1) {
      tags[item.id] = 'P1';
    }
    if (tags.length >= day.length && p1.isNotEmpty) {
      for (final item in p1.reversed) {
        tags.remove(item.id);
        if (tags.length < day.length) break;
      }
    }
    return tags;
  }

  String _dayLabel(BuildContext context, DateTime? date) {
    if (date == null) return context.l10n.digestUnknownDate;
    final localizations = MaterialLocalizations.of(context);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(date.year, date.month, date.day);
    final diff = today.difference(day).inDays;
    final short = localizations.formatShortMonthDay(date);
    if (diff == 0) return '${context.l10n.digestToday} · $short';
    if (diff == 1) return '${context.l10n.digestYesterday} · $short';
    return short;
  }

  List<_FeedRow> _rows() {
    final summary = _summary;
    final rows = <_FeedRow>[];
    if (summary == null) {
      for (final group in _groupsOf(_items)) {
        rows.add(group);
        final tags = _tagsFor(group.items);
        for (final item in group.items) {
          rows.add(_ItemRow(item, tags[item.id], read: _isRead(item)));
        }
      }
      rows.add(const _FooterRow());
      return rows;
    }

    final breaking = _breaking;
    if (breaking.isNotEmpty) {
      rows.add(const _SectionRow(_Section.breaking));
      for (final item in breaking) {
        rows.add(_ItemRow(item, 'P0', read: false));
      }
    }
    rows.add(const _BriefHeaderRow());
    final tags = _tagsFor(summary.items);
    for (final item in summary.items) {
      rows.add(_ItemRow(item, tags[item.id], read: _briefRead(item)));
    }
    if (_hasUnreadToday) rows.add(const _ActionRow(_BriefAction.done));
    if (_archiveItems.isNotEmpty || _hasMore || _historyOpen) {
      rows.add(const _ActionRow(_BriefAction.history));
    }
    if (_historyOpen) {
      for (final group in _groupsOf(_archiveItems)) {
        rows.add(group);
        final dayTags = _tagsFor(group.items);
        for (final item in group.items) {
          // 归档内容不再参与未读：不画未读点，也不参与“今天看完了”。
          rows.add(_ItemRow(item, dayTags[item.id], read: true));
        }
      }
      rows.add(const _FooterRow());
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final rows = _rows();
    final physics = AppMotion.scrollPhysics(context) ?? const AlwaysScrollableScrollPhysics();
    return RefreshIndicator(
      onRefresh: _refreshAll,
      edgeOffset: MediaQuery.paddingOf(context).top + 56,
      child: AppPage(
        title: '',
        showLargeTitle: false,
        physics: physics,
        controller: _scroll,
        actions: [
          GlassIconButton(
            key: const ValueKey('digest-search'),
            icon: AppIcons.search,
            tooltip: l10n.digestSearchTitle,
            onPressed: _openSearch,
          ),
        ],
        slivers: [
          if (_loading && _summary == null && _items.isEmpty)
            const SliverFillRemaining(hasScrollBody: false, child: Center(child: CircularProgressIndicator()))
          else if (_error != null && _summary == null && _items.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(l10n.digestError),
                    const SizedBox(height: 8),
                    TextButton(
                      key: const ValueKey('digest-retry'),
                      onPressed: () {
                        setState(() {
                          _loading = true;
                          _error = null;
                        });
                        unawaited(_load());
                      },
                      child: Text(l10n.commonRetry),
                    ),
                  ],
                ),
              ),
            )
          else if (_summary == null && _items.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyView(title: l10n.digestEmptyTitle, message: l10n.digestEmptyDetail),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.gutter),
              sliver: SliverList.builder(
                itemCount: rows.length,
                itemBuilder: (context, index) {
                  final row = rows[index];
                  if (row is _BriefHeaderRow) return _briefHeader(context);
                  if (row is _SectionRow) return _sectionHeader(context, row.section);
                  if (row is _ActionRow) return _actionRow(context, row.action);
                  if (row is _DayGroup) {
                    return Padding(
                      padding: EdgeInsets.only(top: row == rows.first ? 8 : 24, bottom: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            _dayLabel(context, row.date),
                            style: Theme.of(context).textTheme.labelLarge
                                ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                          ),
                          const SizedBox(height: 8),
                          Divider(
                            height: 1,
                            thickness: 1,
                            color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.55),
                          ),
                        ],
                      ),
                    );
                  }
                  if (row is _FooterRow) return _footer(context);
                  final entry = row as _ItemRow;
                  return DigestTile(
                    item: entry.item,
                    tag: entry.tag,
                    read: entry.read,
                    onOpen: _open,
                    onSeen: _markSeen,
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _briefHeader(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final summary = _summary;
    if (summary == null) return const SizedBox.shrink();
    final at = summary.localTime;
    final when = at == null ? '' : '${MaterialLocalizations.of(context).formatShortMonthDay(at)} ${_hhmm(at)}';
    final count = l10n.digestBriefItems(summary.items.length);
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.digestBriefTitle,
            key: const ValueKey('digest-brief-title'),
            style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            when.isEmpty ? count : '$when · $count',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  static String _hhmm(DateTime at) => '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';

  Widget _sectionHeader(BuildContext context, _Section section) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 2),
      child: Text(switch (section) {
        _Section.breaking => l10n.digestBriefNewBreaking,
      }, style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
    );
  }

  Widget _actionRow(BuildContext context, _BriefAction action) {
    final l10n = context.l10n;
    switch (action) {
      case _BriefAction.done:
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          child: TextButton.icon(
            key: const ValueKey('digest-brief-done'),
            icon: const Icon(AppIcons.markAllRead, size: 18),
            label: Text(l10n.digestBriefDone),
            style: TextButton.styleFrom(minimumSize: const Size.fromHeight(42)),
            onPressed: () => unawaited(_doneToday()),
          ),
        );
      case _BriefAction.history:
        final open = _historyOpen;
        return Padding(
          padding: const EdgeInsets.only(top: 4),
          child: TextButton.icon(
            key: const ValueKey('digest-brief-history-toggle'),
            icon: Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20),
            label: Text(open ? l10n.digestBriefHideHistory : l10n.digestBriefAllHistory),
            style: TextButton.styleFrom(minimumSize: const Size.fromHeight(42)),
            onPressed: () {
              setState(() => _historyOpen = !_historyOpen);
              _scheduleFill();
            },
          ),
        );
    }
  }

  Widget _footer(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    if (_moreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          children: [
            Text(l10n.digestLoadMoreFailed, style: style, textAlign: TextAlign.center),
            TextButton(key: const ValueKey('digest-more-retry'), onPressed: _loadMore, child: Text(l10n.commonRetry)),
          ],
        ),
      );
    }
    if (_error != null && _items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          children: [
            Text(l10n.digestError, style: style, textAlign: TextAlign.center),
            TextButton(
              key: const ValueKey('digest-history-retry'),
              onPressed: () => unawaited(_refreshFirstPage(silent: false)),
              child: Text(l10n.commonRetry),
            ),
          ],
        ),
      );
    }
    if (!_hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Center(child: Text(l10n.digestEndOfHistory, style: style)),
      );
    }
    return const SizedBox(height: 24);
  }
}

enum _Section { breaking }

enum _BriefAction { done, history }

sealed class _FeedRow {
  const _FeedRow();
}

class _BriefHeaderRow extends _FeedRow {
  const _BriefHeaderRow();
}

class _SectionRow extends _FeedRow {
  const _SectionRow(this.section);

  final _Section section;
}

class _DayGroup extends _FeedRow {
  const _DayGroup({required this.date, required this.items});

  final DateTime? date;
  final List<DigestItem> items;
}

class _ItemRow extends _FeedRow {
  const _ItemRow(this.item, this.tag, {required this.read});

  final DigestItem item;
  final String? tag;
  final bool read;
}

class _ActionRow extends _FeedRow {
  const _ActionRow(this.action);

  final _BriefAction action;
}

class _FooterRow extends _FeedRow {
  const _FooterRow();
}
