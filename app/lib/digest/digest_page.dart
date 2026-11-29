import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../ui/common/empty_view.dart';
import '../ui/shell/page_frame.dart' show AppPage, GlassIconButton;
import '../ui/theme/app_icons.dart';
import '../ui/theme/theme.dart';
import 'digest_api.dart';
import 'digest_history_page.dart';
import 'digest_tile.dart';

/// 「消息」tab：按你的兴趣方向挑出来的内容。
///
/// 内容由服务器侧的定时任务生成（`/root/scripts/pocket/digest.py`），这里只负责
/// 展示、手动刷新和开关。后台拉取与通知在 Kotlin 侧（`DigestSync`），每 6 小时一次；
/// iOS / HarmonyOS 没有那个插件，[DigestApi] 自己把同一份 JSON 拉下来。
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

  DigestSnapshot _snapshot = DigestSnapshot.empty;
  bool _loading = true;
  bool _refreshing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final snapshot = await DigestApi.load();
      if (!mounted) return;
      setState(() {
        _snapshot = snapshot;
        _loading = false;
      });
      await DigestApi.markSeen();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _refresh() async {
    setState(() => _refreshing = true);
    try {
      final snapshot = await DigestApi.refresh();
      if (!mounted) return;
      setState(() {
        // 刷新没有开关这一项（Kotlin 侧的返回里不带），保留页面上那个，
        // 别让一次下拉把用户关掉的开关弹回去。条目一条都没拿到时继续显示旧的。
        _snapshot = snapshot.isEmpty
            ? _snapshot
            : DigestSnapshot(
                items: snapshot.items,
                enabled: _snapshot.enabled,
                generatedAt: snapshot.generatedAt,
              );
        _refreshing = false;
        _error = null;
      });
      await DigestApi.markSeen();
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

  void _openHistory() {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DigestHistoryPage()));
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
        actions: [
          GlassIconButton(
            key: const ValueKey('digest-history'),
            icon: AppIcons.time,
            tooltip: l10n.digestHistory,
            onPressed: _openHistory,
          ),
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
              sliver: SliverList.list(
                children: [
                  // 左右留白由上面那层 SliverPadding 给；这里再给就是双份，
                  // 开关行会比卡片多缩进一截。
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _snapshot.enabled,
                    onChanged: _toggle,
                    title: Text(l10n.digestPushTitle),
                    subtitle: Text(l10n.digestPushSubtitle),
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(l10n.digestError, style: Theme.of(context).textTheme.bodySmall),
                    ),
                  if (_snapshot.items.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 40),
                      child: EmptyView(title: l10n.digestEmptyTitle, message: l10n.digestEmptyDetail),
                    )
                  else
                    for (final item in _snapshot.items) DigestTile(item: item),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
