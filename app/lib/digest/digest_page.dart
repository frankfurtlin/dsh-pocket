import 'dart:async';

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../ui/common/empty_view.dart';
import '../ui/shell/page_frame.dart' show AppPage;
import '../ui/theme/app_icons.dart';
import '../ui/theme/theme.dart';
import 'digest_api.dart';
import 'digest_read_state.dart';
import 'digest_reader_page.dart';
import 'digest_search_page.dart';
import 'digest_tile.dart';

/// 「消息」tab：默认展示当天消息。最上面是可折叠的每日简报（服务端 top 8）和
/// 它之后的新 P0；下面按日期显示该日全部消息。可切到某一天或全部日期。
/// 进入页面会定位一次页面顺序里的第一篇未读；首屏已读时最多自动补 10 页再找。
/// 加载、生成简报、归档都不会自动标已读，只有点开或「今天看完了」才会。
class DigestPage extends StatefulWidget {
  const DigestPage({super.key, this.now});

  /// 测试/基线用：把「今天」固定下来（null 用设备当前时间）。
  final DateTime? now;

  @override
  State<DigestPage> createState() => _DigestPageState();
}

class _DigestPageState extends State<DigestPage> {
  final _scroll = ScrollController();
  final _readStore = DigestReadStore();

  static const _pageSize = 20;
  static const _prefetch = 600;

  /// 首屏里可能全已读；定位未读时自动往后翻的批次数上限，避免为了找一条
  /// 未读把很长的 feed 全拉回来。
  static const _unreadLookaheadPages = 10;

  /// The currently listed messages (all dates, or the selected day).
  final List<DigestItem> _items = [];

  /// First page used for the briefing's "new P0" band.
  final List<DigestItem> _latestItems = [];
  final Set<String> _seen = {};
  final Set<String> _read = {};
  final Set<String> _unread = {};
  final _swipeGroup = DigestSwipeGroup();
  String _snapshotAt = '';

  DigestSummary? _summary;
  String? _doneSummary;
  DateTime? _through;
  int _doneToken = 0;

  /// 默认选中的当天；null 是「全部日期」。切日期时自动收起简报。
  DateTime? _dateFilter;
  bool _briefExpanded = true;

  /// 每日简报已经因「全部读完」自动收起的版本号；同版手动展开后不再强行收起，
  /// 直到有未读或换了新一版简报。
  String? _briefAllReadId;

  /// 进入页面后只做一次「定位到第一条未读消息」；正在定位的消息 id 会临时挂上
  /// [_unreadAnchor]，让临时放大的 cacheExtent 先把它建出来。
  bool _unreadJumpDone = false;
  String? _unreadJumpId;
  final _unreadAnchor = GlobalKey();

  /// Only while locating the unread row: a generous window lets a far-off row
  /// exist for `ensureVisible`; the next build drops back to the default.
  static const _unreadJumpCacheExtent = ScrollCacheExtent.pixels(100000);

  String? _nextCursor;
  bool _hasMore = true;
  bool _loading = true;
  bool _refreshing = false;
  bool _loadingMore = false;
  Future<void>? _moreLoad;
  int? _moreEpoch;
  String? _error;
  String? _moreError;
  int _timelineEpoch = 0;
  AppLifecycleListener? _lifecycle;

  DateTime get _today {
    final now = widget.now ?? DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  /// Feed-day key (Asia/Shanghai) used by the server; the app's local day is
  /// what gets sent explicitly, so it is exactly the page's selected day.
  String get _todayQuery => _dateKey(_today);

  bool _summaryIsForToday(DigestSummary summary) {
    final at = summary.localTime;
    return at != null && at.year == _today.year && at.month == _today.month && at.day == _today.day;
  }

  /// 只有今天生成的简报才是今日简报；凌晨首场生成前，最新一期仍是昨天的。
  bool get _briefIsToday {
    final summary = _summary;
    return summary != null && _summaryIsForToday(summary);
  }

  bool get _onlyTodayOrAll => _dateFilter == null || _dateFilter == _today;

  @override
  void initState() {
    super.initState();
    _dateFilter = _today;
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
      if (_summaryIsForToday(summary)) unawaited(DigestApi.markSummarySeen(summary.id));
    }
    final cached = DigestApi.cachedTimelineFor(_dateQuery);
    if (cached != null) {
      _items.addAll(cached.items);
      if (_onlyTodayOrAll) _latestItems.addAll(cached.items);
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
    _swipeGroup.dispose();
    super.dispose();
  }

  String? get _dateQuery {
    final date = _dateFilter;
    if (date == null) return null;
    return '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';
  }

  Set<String> get _summaryIds => {for (final item in _summary?.items ?? const <DigestItem>[]) item.id};

  bool get _briefDone => _summary != null && _doneSummary == _summary!.id;

  void _onScroll() {
    if (_loading) return;
    final position = _scroll.hasClients ? _scroll.position : null;
    if (position == null || position.extentAfter > _prefetch) return;
    if (!_loadingMore && _hasMore && _moreError == null) unawaited(_loadMore());
  }

  Future<void> _loadReadState() async {
    final read = await _readStore.load();
    final unread = await _readStore.loadUnread();
    final done = await _readStore.loadDoneSummary();
    final through = await _readStore.loadThrough();
    if (!mounted) return;
    setState(() {
      _read
        ..clear()
        ..addAll(read);
      _unread
        ..clear()
        ..addAll(unread);
      _doneSummary = done;
      _through = through;
      _autoCollapseReadBrief();
    });
  }

  Future<void> _load() async {
    final epoch = ++_timelineEpoch;
    await _loadReadState();
    if (!mounted || epoch != _timelineEpoch) return;
    await Future.wait([
      _loadSummary(),
      _fetchFirstPage(epoch: epoch, date: _dateQuery, clear: false, silent: _items.isNotEmpty),
    ]);
    if (!mounted || epoch != _timelineEpoch) return;
    if (_summary == null && _items.isEmpty) {
      await _loadSnapshotFallback();
      if (!mounted || epoch != _timelineEpoch) return;
    }
    unawaited(DigestApi.markSeen());
    setState(() => _loading = false);
    _scheduleFill();
    unawaited(_scheduleUnreadJump());
  }

  Future<void> _loadSnapshotFallback() async {
    try {
      final snapshot = await DigestApi.load();
      if (!mounted || _items.isNotEmpty) return;
      _snapshotAt = snapshot.generatedAt;
      final date = _dateFilter;
      final items = date == null ? snapshot.items : snapshot.items.where((item) => _onDay(item, date)).toList();
      if (items.isEmpty) return;
      setState(() {
        _items
          ..clear()
          ..addAll(items);
        if (_onlyTodayOrAll) {
          _latestItems
            ..clear()
            ..addAll(items);
        }
        _seen
          ..clear()
          ..addAll(items.map((item) => item.id));
        _nextCursor = null;
        _hasMore = false;
        _error = null;
      });
    } catch (_) {
      // 摘要和时间线都拿不到时才退到这里；连缓存也没有就保留错误页。
    }
  }

  bool _onDay(DigestItem item, DateTime date) {
    final raw = item.feedAt.isNotEmpty ? item.feedAt : (_snapshotAt.isNotEmpty ? _snapshotAt : item.publishedAt);
    final at = DateTime.tryParse(raw)?.toLocal();
    return at != null && at.year == date.year && at.month == date.month && at.day == date.day;
  }

  Future<void> _refreshAll() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    final epoch = ++_timelineEpoch;
    final date = _dateQuery;
    try {
      await Future.wait([_loadSummary(), _fetchFirstPage(epoch: epoch, date: date, clear: false, silent: true)]);
      if (!mounted || epoch != _timelineEpoch) return;
      if (_summary == null && _items.isEmpty) {
        await _loadSnapshotFallback();
      }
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
        _autoCollapseReadBrief();
      });
      // 用户已经看到这一版简报；后台之后不必再为它补一条通知。
      if (_summaryIsForToday(summary)) unawaited(DigestApi.markSummarySeen(summary.id));
    } catch (_) {
      // 摘要不可用时保留手里那份；完全没有就走时间线/旧摘要兜底。
    }
  }

  /// 拉当前列表的第一页。[clear] 用于切日期：先清空再转圈。[date] 是请求
  /// 发出时的筛选值，不随后续点击变化。
  Future<void> _fetchFirstPage({
    required int epoch,
    required String? date,
    required bool clear,
    required bool silent,
  }) async {
    if (clear) {
      setState(() {
        _items.clear();
        _seen.clear();
        _nextCursor = null;
        _hasMore = true;
        _moreError = null;
        _error = null;
        _loading = true;
        _loadingMore = false;
      });
    }
    try {
      final page = await DigestApi.timeline(limit: _pageSize, date: date);
      if (!mounted || epoch != _timelineEpoch) return;
      DigestApi.rememberTimeline(page, date: date);
      setState(() {
        _items
          ..clear()
          ..addAll(page.items);
        _seen
          ..clear()
          ..addAll(page.items.map((item) => item.id));
        _nextCursor = page.nextCursor;
        _hasMore = page.hasMore;
        _error = null;
        _moreError = null;
        _loading = false;
        if (date == null || date == _todayQuery) {
          _latestItems
            ..clear()
            ..addAll(page.items);
        }
      });
      _scheduleFill();
    } catch (error) {
      if (!mounted || epoch != _timelineEpoch) return;
      setState(() {
        _loading = false;
        if (_items.isEmpty && !silent) _error = '$error';
      });
    }
  }

  /// One page load at a time per date; the scroll prefetch and the unread
  /// search share an in-flight request instead of racing each other.
  Future<void> _loadMore() {
    final epoch = _timelineEpoch;
    final pending = _moreLoad;
    if (pending != null && _moreEpoch == epoch) return pending;
    late final Future<void> wrapped;
    wrapped = _loadMorePage(epoch).whenComplete(() {
      if (identical(_moreLoad, wrapped)) {
        _moreLoad = null;
        _moreEpoch = null;
      }
    });
    _moreLoad = wrapped;
    _moreEpoch = epoch;
    return wrapped;
  }

  Future<void> _loadMorePage(int epoch) async {
    final cursor = _nextCursor;
    final date = _dateQuery;
    if (cursor == null || _loadingMore || !_hasMore || _loading) return;
    if (epoch != _timelineEpoch) return;
    setState(() {
      _loadingMore = true;
      _moreError = null;
    });
    try {
      final page = await DigestApi.timeline(cursor: cursor, limit: _pageSize, date: date);
      if (!mounted || epoch != _timelineEpoch) return;
      setState(() {
        for (final item in page.items) {
          if (_seen.add(item.id)) _items.add(item);
        }
        _nextCursor = page.nextCursor;
        _hasMore = page.hasMore;
        if (date == null || date == _todayQuery) {
          _latestItems
            ..clear()
            ..addAll(_items);
        }
      });
    } catch (error) {
      if (!mounted || epoch != _timelineEpoch) return;
      setState(() => _moreError = '$error');
    } finally {
      if (mounted && epoch == _timelineEpoch) {
        setState(() => _loadingMore = false);
        _scheduleFill();
      }
    }
  }

  void _scheduleFill() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _loading) return;
      final position = _scroll.hasClients ? _scroll.position : null;
      if (position == null || position.extentAfter > _prefetch) return;
      if (!_loadingMore && _hasMore && _moreError == null && _nextCursor != null) {
        unawaited(_loadMore());
      }
    });
  }

  /// Once per page entry: after the first page and read state are in, bring
  /// the first unread row into view. If the first page is all read, read a few
  /// more pages until an unread row or the end. Rows already on screen are
  /// left where they are.
  Future<void> _scheduleUnreadJump() async {
    if (_unreadJumpDone || _unreadJumpId != null) return;
    final epoch = _timelineEpoch;
    var target = _firstUnread(_rows());
    for (var pages = 0; target == null && pages < _unreadLookaheadPages && _hasMore && _nextCursor != null; pages++) {
      final beforeCursor = _nextCursor;
      final beforeItems = _items.length;
      await _loadMore();
      if (!mounted || epoch != _timelineEpoch) return;
      // A page that loads nothing and doesn't advance the cursor is a failure or
      // an exhausted list; stop rather than wait through the same page again.
      if (_nextCursor == beforeCursor && _items.length == beforeItems) break;
      target = _firstUnread(_rows());
    }
    if (!mounted || epoch != _timelineEpoch || _unreadJumpDone || _unreadJumpId != null) return;
    if (target == null) {
      _unreadJumpDone = true;
      return;
    }
    final id = target.id;
    setState(() => _unreadJumpId = id);
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_jumpToUnread(id)));
  }

  /// The jump target is whatever `_rows()` would render first as unread, so the
  /// page order has one owner.
  DigestItem? _firstUnread(List<_FeedRow> rows) {
    for (final row in rows) {
      if (row is _ItemRow && !row.read) return row.item;
    }
    return null;
  }

  Future<void> _jumpToUnread(String id) async {
    if (!mounted || _unreadJumpId != id) return;
    try {
      final target = _unreadAnchor.currentContext;
      if (target == null) return;
      final targetBox = target.findRenderObject();
      final viewport = targetBox == null ? null : RenderAbstractViewport.maybeOf(targetBox);
      var visible = false;
      if (targetBox is RenderBox && targetBox.hasSize && viewport is RenderBox) {
        final viewportBox = viewport as RenderBox;
        final top = targetBox.localToGlobal(Offset.zero, ancestor: viewportBox).dy;
        visible = top >= 0 && top + targetBox.size.height <= viewportBox.size.height;
      }
      if (!visible) {
        await Scrollable.ensureVisible(target, alignment: 0.16);
      }
    } finally {
      if (mounted) {
        setState(() {
          _unreadJumpId = null;
          _unreadJumpDone = true;
        });
      }
    }
  }

  Future<void> _retryTimeline() async {
    if (_summary == null) {
      setState(() => _loading = true);
      await _load();
      return;
    }
    final epoch = ++_timelineEpoch;
    await _fetchFirstPage(epoch: epoch, date: _dateQuery, clear: true, silent: false);
  }

  Future<void> _setDateFilter(DateTime? date) async {
    final target = date == null ? null : DateTime(date.year, date.month, date.day);
    if (target == _dateFilter) return;
    final epoch = ++_timelineEpoch;
    setState(() {
      _dateFilter = target;
      _briefExpanded = false;
      _loading = true;
      _loadingMore = false;
    });
    await _fetchFirstPage(epoch: epoch, date: _dateQuery, clear: true, silent: false);
  }

  Future<void> _pickDate() async {
    final today = _today;
    final initial = _dateFilter ?? today;
    final picked = await showDialog<DateTime>(
      context: context,
      builder: (dialogContext) {
        var closed = false;
        return Dialog(
          child: SafeArea(
            child: SizedBox(
              width: 330,
              height: 500,
              child: CalendarDatePicker(
                initialDate: initial,
                firstDate: DateTime(2024, 1, 1),
                lastDate: today,
                onDateChanged: (date) {
                  if (closed) return;
                  closed = true;
                  // 点日期即查询并收起；不再等「确定」。
                  Navigator.of(dialogContext).pop(DateTime(date.year, date.month, date.day));
                },
              ),
            ),
          ),
        );
      },
    );
    if (picked == null || !mounted) return;
    await _setDateFilter(picked);
  }

  bool _isRead(DigestItem item) {
    if (_unread.contains(item.id)) return false;
    if (_read.contains(item.id)) return true;
    // 当前简报这一版由「今天看完了」或精确 id 决定；旧水位线不能替它做主。
    if (_summaryIds.contains(item.id)) return _briefDone;
    return digestReadByThrough(item.feedAt, _through);
  }

  /// 简报条目只看精确 id；水位线和「版本已完成」都不能替代点开记录，否则
  /// 点开简报不会消圆点，或撤销「今天看完了」后这次点开也会被忘掉。
  bool _isReadForMark(DigestItem item) {
    if (_summaryIds.contains(item.id)) return _read.contains(item.id) && !_unread.contains(item.id);
    return _isRead(item);
  }

  /// 这一版每日简报的条目是否全部已读。只看摘要条目；最新突发 P0 不在
  /// 「每日简报」里，仍留在时间线中。
  bool _briefAllRead() {
    final summary = _summary;
    if (summary == null || summary.items.isEmpty) return false;
    return summary.items.every(_isRead);
  }

  /// 每日简报全部读完后自动收起一次；同版手动展开不会被下一次 build 或
  /// 刷新强行收回，直到简报里又出现未读 / 取消已读，或换了一版。
  void _autoCollapseReadBrief() {
    final summary = _summary;
    if (summary == null || !_briefIsToday || !_briefAllRead()) {
      _briefAllReadId = null;
      return;
    }
    if (_briefAllReadId == summary.id) return;
    _briefAllReadId = summary.id;
    _briefExpanded = false;
  }

  List<DigestItem> get _breaking {
    final summary = _summary;
    if (summary == null || !_briefIsToday) return const [];
    // 看历史日期时，今天的突发不属于这一天；也不该抢在消息前面。
    if (!_onlyTodayOrAll) return const [];
    final summaryIds = _summaryIds;
    final summaryAt = DateTime.tryParse(summary.at);
    return [
      for (final item in _latestItems)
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

  bool get _hasUnreadToday {
    final summary = _summary;
    if (summary == null || !_briefIsToday) return false;
    if (summary.items.any((item) => !_isRead(item))) return true;
    return _breaking.isNotEmpty;
  }

  Future<void> _doneToday() async {
    final summary = _summary;
    if (summary == null || !_hasUnreadToday) return;
    final priorDone = _doneSummary;
    final priorExpanded = _briefExpanded;
    final token = ++_doneToken;
    final added = <String>{
      for (final item in summary.items)
        if (!_isRead(item)) item.id,
      for (final item in _breaking) item.id,
    };
    final clearedUnread = {
      for (final id in added)
        if (_unread.contains(id)) id,
    };
    setState(() {
      _doneSummary = summary.id;
      _read.addAll(added);
      _unread.removeAll(clearedUnread);
      _autoCollapseReadBrief();
    });
    await Future.wait([
      _readStore.addAll(added),
      if (clearedUnread.isNotEmpty) _readStore.removeUnread(clearedUnread),
      _readStore.saveDoneSummary(summary.id),
    ]);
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
                _read.removeAll(added);
                if (clearedUnread.isNotEmpty) _unread.addAll(clearedUnread);
                _briefExpanded = priorExpanded;
                _autoCollapseReadBrief();
              });
              unawaited(_readStore.removeAll(added));
              if (clearedUnread.isNotEmpty) unawaited(_readStore.addUnread(clearedUnread));
              unawaited(_readStore.saveDoneSummary(priorDone));
            },
          ),
        ),
      );
  }

  void _markRead(DigestItem item) {
    if (_isReadForMark(item)) return;
    setState(() {
      _unread.remove(item.id);
      _read.add(item.id);
      _autoCollapseReadBrief();
    });
    unawaited(_readStore.removeUnread([item.id]));
    unawaited(_readStore.addAll([item.id]));
    unawaited(DigestApi.reportSeen(item));
  }

  void _markUnread(DigestItem item) {
    if (!_isRead(item)) return;
    setState(() {
      _read.remove(item.id);
      _unread.add(item.id);
      _autoCollapseReadBrief();
    });
    unawaited(_readStore.removeAll([item.id]));
    unawaited(_readStore.addUnread([item.id]));
  }

  Future<void> _open(DigestItem item) async {
    _markRead(item);
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DigestReaderPage(item: item)));
  }

  Future<void> _openSearch() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DigestSearchPage()));
    if (!mounted) return;
    await _loadReadState();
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

  /// 每天只在“例外”上挂标签：至多 1 条突发、2 条普通重要，且不能全组都是标签
  /// （全组都标等于没标）。GitHub 热榜是用户指定的重点消息：不占那两个普通名额，
  /// 每天每个热榜项目都挂「重要」。会随已加载条目重算，标签始终落在当前可见的
  /// 最高分上。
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
    final pinned = ranked.where(_isPinnedP1).toList();
    for (final item in pinned) {
      tags[item.id] = 'P1';
    }
    final pinnedIds = {for (final item in pinned) item.id};
    final p1 = ranked
        .where((item) => item.tier == 'P1' && !pinnedIds.contains(item.id) && !tags.containsKey(item.id))
        .take(2)
        .toList();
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

  bool _isPinnedP1(DigestItem item) =>
      item.tier == 'P1' && (item.source == 'GitHub Trending' || item.id.startsWith('gh-trending:'));

  String _dayLabel(BuildContext context, DateTime? date) {
    if (date == null) return context.l10n.digestUnknownDate;
    final localizations = MaterialLocalizations.of(context);
    final today = _today;
    final day = DateTime(date.year, date.month, date.day);
    final diff = today.difference(day).inDays;
    final short = localizations.formatShortMonthDay(date);
    if (diff == 0) return '${context.l10n.digestToday} · $short';
    if (diff == 1) return '${context.l10n.digestYesterday} · $short';
    return short;
  }

  void _addDayGroups(List<_FeedRow> rows, Iterable<DigestItem> items) {
    for (final group in _groupsOf(items)) {
      rows.add(group);
      final tags = _tagsFor(group.items);
      for (final item in group.items) {
        rows.add(_ItemRow(item, tags[item.id], read: _isRead(item)));
      }
    }
  }

  List<_FeedRow> _rows() {
    final summary = _summary;
    final rows = <_FeedRow>[const _DateFilterRow()];
    if (summary != null) {
      if (_briefIsToday) {
        rows.add(_BriefHeaderRow(expanded: _briefExpanded));
        if (_briefExpanded) {
          final breaking = _breaking;
          if (breaking.isNotEmpty) {
            rows.add(const _SectionRow(_Section.breaking));
            for (final item in breaking) {
              rows.add(_ItemRow(item, 'P0', read: false));
            }
          }
          final tags = _tagsFor(summary.items);
          for (final item in summary.items) {
            rows.add(_ItemRow(item, tags[item.id], read: _isRead(item)));
          }
          if (_hasUnreadToday) rows.add(const _ActionRow(_BriefAction.done));
        }
      } else {
        rows.add(const _BriefPendingRow());
      }
    }
    rows.add(const _SectionRow(_Section.allMessages));

    if (_items.isEmpty) {
      if (_loading) {
        rows.add(const _StatusRow(_Status.loading));
      } else if (_error != null) {
        rows.add(const _StatusRow(_Status.error));
      } else if (_dateFilter != null) {
        rows.add(const _StatusRow(_Status.emptyDate));
      } else {
        rows.add(const _StatusRow(_Status.empty));
      }
      return rows;
    }

    _addDayGroups(rows, _items);
    rows.add(const _FooterRow());
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows();
    final targetIndex = _unreadJumpId == null
        ? -1
        : rows.indexWhere((row) => row is _ItemRow && row.item.id == _unreadJumpId);
    final physics = AppMotion.scrollPhysics(context) ?? const AlwaysScrollableScrollPhysics();
    return RefreshIndicator(
      onRefresh: _refreshAll,
      edgeOffset: MediaQuery.paddingOf(context).top,
      child: AppPage(
        title: '',
        showLargeTitle: false,
        rootTab: true,
        cacheExtent: _unreadJumpId == null ? null : _unreadJumpCacheExtent,
        physics: physics,
        controller: _scroll,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.gutter),
            sliver: SliverList.builder(
              itemCount: rows.length,
              itemBuilder: (context, index) {
                final row = rows[index];
                if (row is _DateFilterRow) return _dateBar(context);
                if (row is _BriefHeaderRow) return _briefHeader(context, row.expanded);
                if (row is _BriefPendingRow) return _briefPending(context);
                if (row is _SectionRow) return _sectionHeader(context, row.section);
                if (row is _ActionRow) return _actionRow(context, row.action);
                if (row is _StatusRow) return _statusRow(context, row.status);
                if (row is _DayGroup) {
                  return Padding(
                    padding: const EdgeInsets.only(top: 16, bottom: 4),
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
                  key: index == targetIndex ? _unreadAnchor : null,
                  item: entry.item,
                  tag: entry.tag,
                  read: entry.read,
                  onOpen: _open,
                  onMarkRead: _markRead,
                  onMarkUnread: _markUnread,
                  swipeGroup: _swipeGroup,
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _dateBar(BuildContext context) {
    final l10n = context.l10n;
    final selected = _dateFilter;
    final label = selected == null ? l10n.digestAllDates : MaterialLocalizations.of(context).formatMediumDate(selected);
    const height = 40.0;
    final style = TextButton.styleFrom(
      minimumSize: const Size(0, height),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    final searchStyle = TextButton.styleFrom(
      minimumSize: const Size(height, height),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 6),
      child: Row(
        children: [
          Expanded(
            child: Wrap(
              spacing: 4,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TextButton.icon(
                  key: const ValueKey('digest-date-filter'),
                  style: style,
                  icon: Icon(AppIcons.calendar, size: 18),
                  label: Text(label),
                  onPressed: () => unawaited(_pickDate()),
                ),
                if (selected != null)
                  TextButton(
                    key: const ValueKey('digest-date-clear'),
                    style: style,
                    onPressed: () => unawaited(_setDateFilter(null)),
                    child: Text(l10n.digestAllDates),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          Tooltip(
            message: l10n.digestSearchTitle,
            child: TextButton(
              key: const ValueKey('digest-search'),
              style: searchStyle,
              onPressed: _openSearch,
              child: Icon(AppIcons.search, size: 20),
            ),
          ),
        ],
      ),
    );
  }

  Widget _briefHeader(BuildContext context, bool expanded) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final summary = _summary;
    if (summary == null) return const SizedBox.shrink();
    final at = summary.localTime;
    final when = at == null ? '' : '${MaterialLocalizations.of(context).formatShortMonthDay(at)} ${_hhmm(at)}';
    final count = l10n.digestBriefItems(summary.items.length);
    final toggleLabel = expanded ? l10n.digestBriefCollapse : l10n.digestBriefExpand;
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 2),
      child: Semantics(
        button: true,
        expanded: expanded,
        label: toggleLabel,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: const ValueKey('digest-brief-toggle'),
            borderRadius: BorderRadius.circular(AppShape.md),
            onTap: () => setState(() => _briefExpanded = !_briefExpanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Expanded(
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
                  ),
                  Tooltip(
                    message: toggleLabel,
                    child: AnimatedRotation(
                      turns: expanded ? 0.5 : 0,
                      duration: AppMotion.quick,
                      child: Icon(AppIcons.expand, size: 22, color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 今天首场简报还没生成：不把昨天那一版当作今天的简报展示。
  Widget _briefPending(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.digestBriefTitle, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text(
            l10n.digestBriefPending,
            key: const ValueKey('digest-brief-pending'),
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
      padding: const EdgeInsets.only(top: 18, bottom: 2),
      child: Text(switch (section) {
        _Section.breaking => l10n.digestBriefNewBreaking,
        _Section.allMessages => l10n.digestAllMessages,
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
    }
  }

  Widget _statusRow(BuildContext context, _Status status) {
    final l10n = context.l10n;
    switch (status) {
      case _Status.loading:
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 32),
          child: Center(child: CircularProgressIndicator()),
        );
      case _Status.error:
        return EmptyView(
          title: l10n.digestError,
          action: TextButton(
            key: const ValueKey('digest-retry'),
            onPressed: () => unawaited(_retryTimeline()),
            child: Text(l10n.commonRetry),
          ),
        );
      case _Status.emptyDate:
        return EmptyView(
          icon: AppIcons.calendar,
          title: l10n.digestDateEmptyTitle,
          message: l10n.digestDateEmptyDetail,
        );
      case _Status.empty:
        return EmptyView(title: l10n.digestEmptyTitle, message: l10n.digestEmptyDetail);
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
    if (!_hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Center(child: Text(l10n.digestEndOfHistory, style: style)),
      );
    }
    return const SizedBox(height: 24);
  }
}

enum _Section { breaking, allMessages }

enum _BriefAction { done }

enum _Status { loading, error, emptyDate, empty }

sealed class _FeedRow {
  const _FeedRow();
}

class _DateFilterRow extends _FeedRow {
  const _DateFilterRow();
}

class _BriefHeaderRow extends _FeedRow {
  const _BriefHeaderRow({required this.expanded});

  final bool expanded;
}

class _BriefPendingRow extends _FeedRow {
  const _BriefPendingRow();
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

class _StatusRow extends _FeedRow {
  const _StatusRow(this.status);

  final _Status status;
}

class _FooterRow extends _FeedRow {
  const _FooterRow();
}
