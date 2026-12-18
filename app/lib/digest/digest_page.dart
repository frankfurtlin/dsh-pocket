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

/// 「消息」tab：按日期倒序的兴趣推送。第一页 20 条，滚动到底再取下一页；
/// 进入本页自动刷新第一页（不拉全部历史）。标签只在当天极少数条目上出现。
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

  String? _nextCursor;
  bool _hasMore = true;
  bool _loading = true;
  bool _refreshing = false;
  bool _loadingMore = false;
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
        unawaited(_refreshFirstPage(silent: true));
      },
    );
    // 上次离开时留下的第一页是这一页最新的内容。先用它同步铺第一屏；若没有，
    // 才在 _load 里退回 digest.json 缓存。
    final cached = DigestApi.cachedTimeline;
    if (cached != null) {
      _items.addAll(cached.items);
      _seen.addAll(cached.items.map((item) => item.id));
      _nextCursor = cached.nextCursor;
      _hasMore = cached.hasMore;
      _loading = cached.items.isEmpty;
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

  void _onScroll() {
    final position = _scroll.hasClients ? _scroll.position : null;
    if (position == null || position.extentAfter > _prefetch) return;
    if (!_loadingMore && _hasMore && _moreError == null) unawaited(_loadMore());
  }

  Future<void> _load() async {
    // 有上一页时 initState 已经同步铺好，不再让旧的 digest.json 缓存盖一次。
    final cached = DigestApi.cachedTimeline;
    try {
      if (cached != null) {
        final read = await _readStore.load();
        if (!mounted) return;
        setState(() {
          _read
            ..clear()
            ..addAll(read);
          _loading = _items.isEmpty;
        });
      } else {
        final snapshot = await DigestApi.load();
        final read = await _readStore.load();
        if (!mounted) return;
        setState(() {
          _items
            ..clear()
            ..addAll(snapshot.items);
          _seen
            ..clear()
            ..addAll(snapshot.items.map((item) => item.id));
          _read
            ..clear()
            ..addAll(read);
          _snapshotAt = snapshot.generatedAt;
          _loading = _items.isEmpty;
        });
      }
    } catch (_) {
      // 本地缓存读失败也继续尝试服务端第一页。
    }
    unawaited(DigestApi.markSeen());
    await _refreshFirstPage(silent: _items.isNotEmpty);
    _scheduleFill();
  }

  Future<void> _refreshFirstPage({bool silent = false}) async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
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
        _loading = false;
      });
      _scheduleFill();
    } catch (error) {
      if (!mounted) return;
      if (_items.isEmpty && !silent) {
        setState(() {
          _error = '$error';
          _loading = false;
        });
      }
      // 有缓存/旧内容时刷新失败保留旧内容，不打断阅读。
    } finally {
      if (mounted) setState(() => _refreshing = false);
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
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final position = _scroll.hasClients ? _scroll.position : null;
      if (position == null || position.extentAfter > _prefetch) return;
      if (!_loadingMore && _hasMore && _moreError == null) unawaited(_loadMore());
    });
  }

  void _markSeen(DigestItem item) {
    if (_read.contains(item.id)) return;
    setState(() => _read.add(item.id));
    unawaited(_readStore.mark(item.id, _read));
    unawaited(DigestApi.reportSeen(item));
  }

  Future<void> _open(DigestItem item) async {
    _markSeen(item);
    await _readStore.mark(item.id, _read);
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DigestReaderPage(item: item)));
  }

  Future<void> _openSearch() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DigestSearchPage()));
  }

  /// 按推送日期分组；缓存里没有 feedAt 的旧条目用当前快照时间兜底。
  List<_DayGroup> _groups() {
    final groups = <String, _DayGroup>{};
    final order = <String>[];
    for (final item in _items) {
      final raw = item.feedAt.isNotEmpty
          ? item.feedAt
          : (_snapshotAt.isNotEmpty ? _snapshotAt : item.publishedAt);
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
    final ranked = [...day]..sort((a, b) {
      final r = b.rank.compareTo(a.rank);
      return r != 0 ? r : b.score.compareTo(a.score);
    });
    final p0 = ranked.where((item) => item.tier == 'P0').take(1).toList();
    for (final item in p0) {
      tags[item.id] = 'P0';
    }
    final p1 = ranked
        .where((item) => item.tier == 'P1' && !tags.containsKey(item.id))
        .take(2)
        .toList();
    for (final item in p1) {
      tags[item.id] = 'P1';
    }
    if (tags.length >= day.length && p1.isNotEmpty) {
      // 没有“不重要的”可对照时，把重要标签撤掉；突发保留。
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

  List<Object> get _rows {
    final rows = <Object>[];
    for (final group in _groups()) {
      rows.add(group);
      final tags = _tagsFor(group.items);
      for (final item in group.items) {
        rows.add(_ItemRow(item, tags[item.id]));
      }
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final rows = _rows;
    final physics = AppMotion.scrollPhysics(context) ?? const AlwaysScrollableScrollPhysics();
    return RefreshIndicator(
      onRefresh: _refreshFirstPage,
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
          if (_loading && _items.isEmpty)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_error != null && _items.isEmpty)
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
                        setState(() => _loading = true);
                        _refreshFirstPage();
                      },
                      child: Text(l10n.commonRetry),
                    ),
                  ],
                ),
              ),
            )
          else if (_items.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyView(title: l10n.digestEmptyTitle, message: l10n.digestEmptyDetail),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.gutter),
              sliver: SliverList.builder(
                itemCount: rows.length + 1,
                itemBuilder: (context, index) {
                  if (index < rows.length) {
                    final row = rows[index];
                    if (row is _DayGroup) {
                      return Padding(
                        padding: EdgeInsets.only(top: row == rows.first ? 8 : 24, bottom: 4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              _dayLabel(context, row.date),
                              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                                color: Theme.of(context).colorScheme.onSurfaceVariant,
                              ),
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
                    final entry = row as _ItemRow;
                    return DigestTile(
                      item: entry.item,
                      tag: entry.tag,
                      read: _read.contains(entry.item.id),
                      onOpen: _open,
                      onSeen: _markSeen,
                    );
                  }
                  return _footer(context);
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _footer(BuildContext context) {
    final l10n = context.l10n;
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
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
            TextButton(
              key: const ValueKey('digest-more-retry'),
              onPressed: _loadMore,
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

class _DayGroup {
  const _DayGroup({required this.date, required this.items});

  final DateTime? date;
  final List<DigestItem> items;
}

class _ItemRow {
  const _ItemRow(this.item, this.tag);

  final DigestItem item;
  final String? tag;
}
