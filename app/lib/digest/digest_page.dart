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
import 'digest_tile.dart';

/// 「消息」tab：按你的兴趣方向挑出来的内容。
///
/// 内容由服务器侧的定时任务生成（`tools/pocket/digest.py`），这里只负责展示、
/// 手动刷新和开关。后台拉取与通知在 Kotlin 侧（`DigestSync`），每 6 小时一次；
/// iOS / HarmonyOS 没有那个插件，[DigestApi] 自己把同一份 JSON 拉下来。
///
/// 2026-12-10 起不再有单独的「推送历史」页：这一页就是一条连续的流 —— 最新一批
/// （digest.json）在最上面，往下滑就按批次把 `history/` 里的旧内容接上，滑到底
/// 为止。服务端不再按 30 天删历史（见 `write_history`），所以「滑到底」是真的
/// 全部推送；加载一批失败只在底部出一行重试，已经看到的内容不受影响。
///
/// 它是根页面（和对话、设置一样是 home shell 的一级 tab），用 [AppPage] 当框架：
/// 根路由上没有返回键，被 push 上来时（设置搜索里点那一行）才有。切 tab 时这个
/// widget 整体重建，[initState] 每次进入只跑一次 —— 读取只在 [initState] 里发，
/// 不在 build 里；非 Android 的重复读取由 [DigestApi] 的节流挡掉。
class DigestPage extends StatefulWidget {
  const DigestPage({super.key});

  @override
  State<DigestPage> createState() => _DigestPageState();
}

class _DigestPageState extends State<DigestPage> {
  /// 下拉的那个转圈；顶部那个刷新键借它显示「正在刷新」。
  final _refresher = GlobalKey<RefreshIndicatorState>();

  /// 这一页的滚动位置：快到底时预取下一批。
  final _scroll = ScrollController();

  /// 离底部还有这么多像素就开始加载下一批（约两屏的三分之一，滑动时几乎无感）。
  static const _prefetch = 800;

  DigestSnapshot _snapshot = DigestSnapshot.empty;
  final List<DigestItem> _items = [];
  final Set<String> _seen = {};

  /// 每批在 [_items] 里的那一段（最新一批在前）。列表在批次之间画一条日期 + 未读数
  /// 的分隔，这样「这一批」和「上一批」不混在一起。
  final List<_FeedBatch> _feed = [];

  /// 已经读过（打开过阅读器）的条目 id，[DigestReadStore] 持久化。
  final Set<String> _read = {};
  static const _readStore = DigestReadStore();

  /// 比当前这一批更旧的批次（最新在前），按需一批一批取。
  List<DigestBatch> _batches = const [];
  int _next = 0;

  bool _loading = true;
  bool _refreshing = false;
  bool _loadingMore = false;
  bool _exhausted = false;
  bool _historyUnavailable = false;
  String? _error;
  String? _moreError;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    final position = _scroll.hasClients ? _scroll.position : null;
    if (position == null || position.extentAfter > _prefetch) return;
    if (_canLoadMore) _loadMore();
  }

  /// 还能不能自动往下取：出错后必须由用户点重试，否则「失败 → 立刻再试」
  /// 会在同一帧里转成死循环（页面永远 settle 不下来）。
  bool get _canLoadMore => !_loadingMore && !_exhausted && !_historyUnavailable && _moreError == null;

  /// 首屏：最新一批 + 历史索引。索引拿不到只影响「往下翻」，不影响现在看什么。
  Future<void> _load() async {
    try {
      final snapshot = await DigestApi.load();
      final index = await _readIndex();
      final read = await _readStore.load();
      if (!mounted) return;
      setState(() {
        _snapshot = snapshot;
        _read
          ..clear()
          ..addAll(read);
        _resetFeed(snapshot, index);
        _loading = false;
        _error = null;
      });
      await DigestApi.markSeen();
      _scheduleFill();
      // 缓存先上屏，再悄悄问一次服务器：服务端现在按内容 1–4 小时发一批，
      // 只靠 6 小时的 WorkManager 会一直看到旧批次（2026-12-13 用户）。
      if (DigestApi.isNative) unawaited(_silentRefresh());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<DigestHistoryIndex> _readIndex() async {
    try {
      return await DigestApi.history();
    } catch (_) {
      _historyUnavailable = true;
      return DigestHistoryIndex.empty;
    }
  }

  /// 把「最新一批 + 还没翻的旧批次」摆好；当前批次不重复出现（按 id 跳过）。
  void _resetFeed(DigestSnapshot snapshot, DigestHistoryIndex index) {
    final current = DigestBatch.idOfAt(snapshot.generatedAt);
    _items
      ..clear()
      ..addAll(snapshot.items);
    _seen
      ..clear()
      ..addAll(snapshot.items.map((item) => item.id));
    _feed
      ..clear()
      ..add(_FeedBatch(id: current, at: snapshot.generatedAt, start: 0, count: snapshot.items.length));
    _batches = [
      for (final batch in index.batches)
        if (batch.id != current) batch,
    ];
    _next = 0;
    _exhausted = _batches.isEmpty;
    _moreError = null;
    _historyUnavailable = false;
  }

  /// 一批一批往回取；取到的新条目按 id 去重后接在末尾。
  Future<void> _loadMore() async {
    if (_loadingMore || _exhausted || _next >= _batches.length) return;
    setState(() {
      _loadingMore = true;
      _moreError = null;
    });
    try {
      final batch = _batches[_next];
      final items = await DigestApi.batchItems(batch.id);
      if (!mounted) return;
      setState(() {
        final start = _items.length;
        _next += 1;
        for (final item in items) {
          if (_seen.add(item.id)) _items.add(item);
        }
        // 全是重复条目时这一批没有新内容，不画一个空的分界。
        if (_items.length > start) {
          _feed.add(_FeedBatch(id: batch.id, at: batch.at, start: start, count: _items.length - start));
        }
        _exhausted = _next >= _batches.length;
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

  /// 内容撑不满一屏时不会有人滚动，也就不会触发 [_onScroll]；每加载完一批
  /// 主动看一眼底部还剩多少，短屏幕 / 平板横屏也能一路填下去。
  void _scheduleFill() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final position = _scroll.hasClients ? _scroll.position : null;
      if (position == null || position.extentAfter > _prefetch) return;
      if (_canLoadMore) _loadMore();
    });
  }

  /// 首屏历史索引没拿到时的那次重试：重新读一次索引，从最旧的一头接着翻。
  Future<void> _reloadHistory() async {
    setState(() {
      _historyUnavailable = false;
      _moreError = null;
    });
    final index = await _readIndex();
    if (!mounted) return;
    final current = DigestBatch.idOfAt(_snapshot.generatedAt);
    setState(() {
      _batches = [
        for (final batch in index.batches)
          if (batch.id != current) batch,
      ];
      _next = 0;
      _exhausted = _batches.isEmpty;
    });
    _scheduleFill();
  }

  DateTime? _lastSilentRefresh;

  /// 进页面后的后台刷新：同一分钟内只问一次；内容没变就不重建列表。
  Future<void> _silentRefresh() async {
    final now = DateTime.now();
    final last = _lastSilentRefresh;
    if (last != null && now.difference(last) < const Duration(seconds: 30)) return;
    _lastSilentRefresh = now;
    try {
      final fresh = await DigestApi.refresh();
      if (!mounted || fresh.isEmpty || fresh.generatedAt == _snapshot.generatedAt) return;
      final index = await _readIndex();
      if (!mounted) return;
      setState(() {
        _snapshot = DigestSnapshot(
          items: fresh.items,
          enabled: _snapshot.enabled,
          generatedAt: fresh.generatedAt,
        );
        _resetFeed(_snapshot, index);
        _error = null;
      });
      await DigestApi.markSeen();
      _scheduleFill();
    } catch (_) {
      // 后台刷新失败：旧缓存继续用，下拉或下次进入再试
    }
  }

  Future<void> _refresh() async {
    setState(() => _refreshing = true);
    try {
      final snapshot = await DigestApi.refresh();
      final index = await _readIndex();
      if (!mounted) return;
      setState(() {
        // 刷新没有开关这一项（Kotlin 侧的返回里不带），保留页面上那个，
        // 别让一次下拉把用户关掉的开关弹回去。条目一条都没拿到时继续显示旧的。
        if (!snapshot.isEmpty) {
          _snapshot = DigestSnapshot(
            items: snapshot.items,
            enabled: _snapshot.enabled,
            generatedAt: snapshot.generatedAt,
          );
          _resetFeed(_snapshot, index);
        }
        _refreshing = false;
        _error = null;
      });
      await DigestApi.markSeen();
      _scheduleFill();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _refreshing = false;
        _error = '$error';
      });
    }
  }

  Future<void> _toggle(bool enabled) async {
    await DigestApi.setEnabled(enabled);
    if (!mounted) return;
    setState(() {
      _snapshot = DigestSnapshot(items: _snapshot.items, enabled: enabled, generatedAt: _snapshot.generatedAt);
    });
  }

  /// 刷新键：走下拉那条路（同一个 [_refresh]），按一下也看得见在刷新 ——
  /// 页面顶栏只有圆键，放不下别处那种小转圈。
  Future<void> _refreshFromBar() async {
    final indicator = _refresher.currentState;
    if (indicator == null) return _refresh();
    await indicator.show();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // 下拉刷新要能拉动一个不满一屏的列表（「还没有内容」时就是），所以物理
    // 带上 AlwaysScrollable；灵动档的回弹照旧。
    final physics = AppMotion.scrollPhysics(context) ?? const AlwaysScrollableScrollPhysics();
    return RefreshIndicator(
      key: _refresher,
      onRefresh: _refresh,
      // 转圈落在顶部那条栏下面，不从状态栏里冒出来。
      edgeOffset: MediaQuery.paddingOf(context).top + 56,
      child: AppPage(
        title: l10n.digestTitle,
        physics: physics,
        controller: _scroll,
        actions: [
          GlassIconButton(
            key: const ValueKey('digest-refresh'),
            icon: AppIcons.refresh,
            tooltip: l10n.digestRefresh,
            onPressed: _refreshing ? null : _refreshFromBar,
          ),
        ],
        slivers: [
          if (_loading)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: CircularProgressIndicator()),
            )
          else
            // 这一页是根内容，[AppPage] 的 slivers 只在宽窗口里居中、手机上
            // 左右是 0（`AppPage.sideFor`），所以内容自己留出项目的页面栅格
            // [AppSpace.gutter]。开关行和条目卡片都在这一层里，左右同宽
            // （卡片自己的左右内边距因此是 0，见 [DigestTile]）。
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.gutter),
              sliver: SliverList.builder(
                itemCount: 1 + _rows.length + 1,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    // 左右留白由上面那层 SliverPadding 给；这里再给就是双份，
                    // 开关行会比卡片多缩进一截。
                    return SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _snapshot.enabled,
                      onChanged: _toggle,
                      title: Text(l10n.digestPushTitle),
                      subtitle: Text(l10n.digestPushSubtitle),
                    );
                  }
                  if (index <= _rows.length) {
                    final row = _rows[index - 1];
                    return row is _FeedBatch
                        ? _batchHeader(context, row)
                        : DigestTile(
                            item: row as DigestItem,
                            read: _read.contains(row.id),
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

  /// 每条批次切成「批次头 + 它的条目」，[build] 按下标懒构建。
  List<Object> get _rows => [
    for (final batch in _feed) ...[
      batch,
      for (var i = batch.start; i < batch.start + batch.count; i++) _items[i],
    ],
  ];

  /// 读过没有：打开阅读器就算读过，先更新界面再异步落盘。
  /// 手指按下就算读过：点开阅读器只是读的一种方式，不需要读原文。
  void _markSeen(DigestItem item) {
    if (_read.contains(item.id)) return;
    setState(() => _read.add(item.id));
    unawaited(_readStore.mark(item.id, _read));
    unawaited(DigestApi.reportSeen(item));
  }

  Future<void> _open(DigestItem item) async {
    _markSeen(item);
    // 先把已读落盘再进阅读器：页面回来/切 tab 重建时读到的一定是「已读」，
    // 不会因为写入还在路上又把未读点画回来。
    await _readStore.mark(item.id, _read);
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DigestReaderPage(item: item)));
  }

  int _unreadIn(_FeedBatch batch) {
    var unread = 0;
    for (var i = batch.start; i < batch.start + batch.count; i++) {
      if (!_read.contains(_items[i].id)) unread++;
    }
    return unread;
  }

  /// 批次之间的一条分界：左边是这一批什么时候推的，右边还有几条没读。
  /// 最新一批多一个「最新一批 · 」；读完了显示「已读」，和未读的不是一个颜色。
  Widget _batchHeader(BuildContext context, _FeedBatch batch) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colours = DshColors.of(context);
    final unread = _unreadIn(batch);
    final local = batch.localTime;
    var label = batch.at;
    if (local != null) {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final day = DateTime(local.year, local.month, local.day);
      final diff = today.difference(day).inDays;
      final l10nOf = MaterialLocalizations.of(context);
      final time = l10nOf.formatTimeOfDay(
        TimeOfDay.fromDateTime(local),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      );
      label = switch (diff) {
        0 => '${l10n.digestToday} $time',
        1 => '${l10n.digestYesterday} $time',
        _ => '${l10nOf.formatShortDate(local)} $time',
      };
    }
    if (identical(batch, _feed.first)) label = '${l10n.digestLatestBatch} · $label';
    final badge = unread > 0 ? l10n.digestBatchUnread(unread) : l10n.digestBatchAllRead;
    return Padding(
      key: ValueKey('digest-batch-${batch.id}'),
      padding: EdgeInsets.only(top: identical(batch, _feed.first) ? 8 : 24, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
              Text(
                badge,
                key: ValueKey('digest-batch-unread-${batch.id}'),
                style: theme.textTheme.labelMedium?.copyWith(
                  color: unread > 0 ? theme.colorScheme.primary : colours.textTertiary,
                  fontWeight: unread > 0 ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Divider(height: 1, thickness: 1, color: theme.colorScheme.outlineVariant.withValues(alpha: 0.55)),
        ],
      ),
    );
  }

  /// 列表末尾那一行：错误说明 / 正在取更早的 / 到头了 / 空态。
  Widget _footer(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text(l10n.digestError, style: style),
      );
    }
    if (_items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 40),
        child: EmptyView(title: l10n.digestEmptyTitle, message: l10n.digestEmptyDetail),
      );
    }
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
    if (_historyUnavailable) {
      // 首屏那条索引没拿到：这不是「看完了」，给一行重试，别把话说死。
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          children: [
            Text(l10n.digestLoadMoreFailed, style: style, textAlign: TextAlign.center),
            TextButton(
              key: const ValueKey('digest-history-retry'),
              onPressed: _reloadHistory,
              child: Text(l10n.commonRetry),
            ),
          ],
        ),
      );
    }
    if (_exhausted) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Center(child: Text(l10n.digestEndOfHistory, style: style)),
      );
    }
    // 还有下一批没取：留一条底边，滑到这里时预取已经开始。
    return const SizedBox(height: 24);
  }
}


/// 一批推送在 [_DigestPageState._items] 里占的那一段：最新一批在最前面。
class _FeedBatch {
  const _FeedBatch({required this.id, required this.at, required this.start, required this.count});

  final String id;

  /// `generatedAt` 原文（ISO 8601）。
  final String at;

  /// 这一批第一条在 [_DigestPageState._items] 的下标，和条数。
  final int start;
  final int count;

  DateTime? get localTime => DateTime.tryParse(at)?.toLocal();
}
