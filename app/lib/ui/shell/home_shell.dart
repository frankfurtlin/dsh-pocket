// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../links/app_links.dart';
import '../../pets/overlay_channel.dart' show petOverlayChannelProvider;
import '../../pets/pet_overlay_bridge.dart';
import '../../state/adaptive_layout_state.dart';
import '../../state/android_features.dart';
import '../../state/drawer_view_state.dart' show drawerSelectionProvider;
import '../../state/home_tab_state.dart';
import '../../state/quick_panel_state.dart';
import '../../state/sessions_state.dart' show currentSessionProvider, sessionsProvider;
import '../../digest/digest_page.dart';
import '../bots/bot_alerts.dart';
import '../chat/chat_screen.dart';
import '../chat/composer_toast.dart' show composerToastGap;
import '../features/all_features_page.dart';
import '../notify/chat_alert_host.dart';
import '../plugins/plugins_screen.dart';
import '../pets/pet_settings_page.dart';
import '../phone/phone_stop_watcher.dart';
import '../phone/system_actions_host.dart';
import '../remote/host_switcher.dart' show showHostSheet;
import '../remote/remote_screen.dart';
import '../session/session_detail_page.dart';
import '../settings/search/settings_search_page.dart';
import '../settings/settings_screen.dart';
import '../web/dsh_web_launcher.dart' show openDshWeb;
import '../share_code/share_code_host.dart';
import '../theme/theme.dart';
import '../wallpaper/wallpaper_backdrop.dart';
import 'adaptive/adaptive_layout.dart';
import 'adaptive/adaptive_rail.dart';
import 'adaptive/adaptive_scaffold.dart';
import 'drawer_drag.dart';
import 'home_tab_bar.dart';
import 'quick_panel.dart';
import 'session_search_page.dart' show showSessionSearch;
import 'sessions_drawer.dart';
import 'system_entry_host.dart';
import '../update/update_launch_check.dart';

/// Home: the chat screen, with the sessions drawer pulled over it from the left.
///
/// The drawer is driven by one [AnimationController] that a swipe moves
/// continuously (right to open, left to push back, same finger), so the drawer
/// follows the hand instead of playing a canned animation. Only the overlay
/// rebuilds per frame; the chat underneath never does.
///
/// From 840dp wide ([AdaptiveLayout]) the list stays on screen as a rail or a
/// sidebar and 对话详情 is a column beside the chat; ≡ then folds and unfolds
/// the list, and the drawer is only pulled over when the sidebar doesn't fit.
/// Narrower than that, the shell also has a bar of three level-1 tabs (对话 /
/// 消息 / 设置, [HomeTabBar]) at the bottom; from 840dp the rail (or the
/// sidebar's identity bar) is the level-1 navigation instead, so the bar goes.
/// 消息 is 兴趣推送 ([DigestPage]): the feed the interest push fills, read as a
/// root page like the chat and the settings hub.
/// The drawer and the quick panel lie over whichever tab shows, and back on
/// another tab returns to 对话 first.
///
/// A left swipe pulls [QuickPanel] over from the right the same way, wherever
/// the drawer's swipe works and what's under the finger has no horizontal drag
/// of its own. Each panel keeps the finger that moved it: neither becomes the
/// other mid-gesture, and open, one covers the chat and the other's swipe.
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key, this.chatBuilder, this.initiallyOpen = false});

  /// Replaces [ChatScreen] (widget tests use a stand-in).
  @visibleForTesting
  final Widget Function(VoidCallback openDrawer)? chatBuilder;

  /// Starts with the drawer fully open (goldens).
  @visibleForTesting
  final bool initiallyOpen;

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> with TickerProviderStateMixin {
  late final AnimationController _drawer = AnimationController(
    vsync: this,
    duration: AppMotion.emphasized,
    value: widget.initiallyOpen ? 1 : 0,
  );

  late final AnimationController _quickPanel = AnimationController(vsync: this, duration: AppMotion.emphasized);

  /// Mirrors "drawer at all open" so PopScope rebuilds only on the 0 ↔ >0 edge.
  late bool _open = widget.initiallyOpen;

  /// The same for [_quickPanel].
  bool _quickPanelOpen = false;

  /// The pulled-over drawer's identity bar height: its notices stand above it.
  final _identityBar = ValueNotifier<double>(0);

  /// 「宠物设置」 from the floating pet's menu (every tap, not deduplicated).
  StreamSubscription<void>? _petSettings;

  @override
  void initState() {
    super.initState();
    _drawer.addListener(() {
      final open = _drawer.value > 0;
      if (open != _open) {
        // A phone drawer open asks for a freshness check, not a forced full
        // read: the mux events already update rows in place, and every open
        // inside the 20 s throttle must not resend all sessions.
        if (open) unawaited(ref.read(sessionsProvider.notifier).refresh(trigger: 'drawer'));
        setState(() => _open = open);
      }
    });
    _quickPanel.addListener(() {
      final open = _quickPanel.value > 0;
      if (open != _quickPanelOpen) setState(() => _quickPanelOpen = open);
    });
    _petSettings = ref.read(petOverlayChannelProvider).settingsRequests.listen((_) {
      if (mounted) unawaited(PetSettingsPage.open(context));
    });
  }

  @override
  void dispose() {
    unawaited(_petSettings?.cancel());
    _drawer.dispose();
    _quickPanel.dispose();
    _identityBar.dispose();
    super.dispose();
  }

  /// 320 of list, plus the cutout or navigation bar it covers on a phone on
  /// its side (the drawer's content keeps clear of it), like the sidebar.
  double _drawerWidth(BuildContext context) => math.min(
    AdaptiveMetrics.sidebarWidth + MediaQuery.paddingOf(context).left,
    MediaQuery.sizeOf(context).width - 56,
  );

  /// [QuickPanel.width], plus what it covers on a phone on its side.
  double _quickPanelWidth(BuildContext context) => math.min(
    (ref.read(currentSessionProvider) == null ? QuickPanel.width : QuickPanel.conversationWidth) +
        MediaQuery.paddingOf(context).right,
    MediaQuery.sizeOf(context).width - 56,
  );

  void _slideOpen(AnimationController side) {
    FocusManager.instance.primaryFocus?.unfocus();
    side.animateTo(1, curve: AppMotion.glide, duration: AppMotion.of(context, AppMotion.emphasized));
  }

  void _slideClosed(AnimationController side) {
    FocusManager.instance.primaryFocus?.unfocus();
    side.animateBack(0, curve: AppMotion.glide, duration: AppMotion.of(context, AppMotion.standard));
  }

  void _openDrawer() => _slideOpen(_drawer);

  void _closeDrawer() => _slideClosed(_drawer);

  void _closeQuickPanel() => _slideClosed(_quickPanel);

  /// Closes the pulled-over sides ([animate] false: at once).
  void _closePanels({required bool animate}) {
    for (final side in [_drawer, _quickPanel]) {
      if (side.value == 0) continue;
      if (animate) {
        _slideClosed(side);
      } else {
        side.value = 0;
      }
    }
  }

  /// The conversation is what to see: close the sides and show its tab (a
  /// notification tap, a share, a launcher shortcut).
  void _revealChat(bool animate) {
    ref.read(homeTabProvider.notifier).showChats();
    _closePanels(animate: animate);
  }

  /// The columns as last built; what ≡ does depends on them.
  AdaptiveLayout _layout = const AdaptiveLayout.compact();

  /// ≡ (the header's, or the rail's): pull the drawer over, or fold / unfold
  /// the sidebar of a wide window.
  void _onMenu() {
    final prefs = ref.read(layoutPrefsProvider.notifier);
    switch (_layout.menuAction) {
      case MenuAction.overlay:
        _openDrawer();
      case MenuAction.expand:
        prefs.setSidebarOpen(true);
      case MenuAction.collapse:
        prefs.setSidebarOpen(false);
    }
  }

  Future<void> _search() async {
    final sessionId = await showSessionSearch(context);
    if (sessionId == null || !mounted) return;
    ref.read(currentSessionProvider.notifier).select(sessionId);
  }

  void _onDragStart(AnimationController side) {
    side.stop();
    FocusManager.instance.primaryFocus?.unfocus();
  }

  /// [opening]: pixels towards fully open.
  void _onDragDelta(AnimationController side, double width, double opening) {
    if (width <= 0) return;
    side.value = (side.value + opening / width).clamp(0.0, 1.0);
  }

  /// [velocity]: pixels a second towards fully open.
  void _onDragEnd(AnimationController side, double width, double velocity) {
    if (velocity.abs() >= kMinFlingVelocity && width > 0) {
      final target = velocity > 0 ? 1.0 : 0.0;
      if (AppMotion.reduced(context)) {
        side.value = target;
        return;
      }
      // Not `fling`, which refuses a spring with any bounce. The controller's
      // bounds clip it: the bounce shapes the arrival, nothing goes past the edge.
      final spring = AppMotion.settle(AppMotion.flingSpring, side.value, target, velocity / width, landing: false);
      if (velocity > 0) {
        side.animateWith(spring);
      } else {
        side.animateBackWith(spring);
      }
      return;
    }
    if (side.value >= 0.5) {
      _slideOpen(side);
    } else {
      _slideClosed(side);
    }
  }

  /// A level-1 tab picked from a side (消息, 设置): it shows in place under the
  /// shell, so the side closes over nothing.
  void _showTab(HomeTab tab) {
    ref.read(homeTabProvider.notifier).select(tab);
    _closePanels(animate: true);
  }

  void _openDestination(DrawerDestination destination) {
    if (destination == DrawerDestination.web) {
      // 手机本地引擎已删除：网页入口打开当前主机的 DSH Web（没有网页的主机给出说明）。
      openDshWeb(context, ref);
      Future<void>.delayed(AppMotion.slow, () {
        if (!mounted) return;
        _drawer.value = 0;
        _quickPanel.value = 0;
      });
      return;
    }
    if (destination == DrawerDestination.settings) {
      // 设置 is the third tab now: it shows in place, under the same shell,
      // instead of as a pushed page over it. The bar and back stay put.
      _showTab(HomeTab.settings);
      return;
    }
    final Widget? page = switch (destination) {
      // web 已在上面的分支里打开当前主机的 DSH Web。
      DrawerDestination.web => null,
      DrawerDestination.remote => const RemoteScreen(),
      DrawerDestination.plugins => const PluginsScreen(),
      // Handled above: it switches tabs instead of pushing a page.
      DrawerDestination.settings => null,
      DrawerDestination.settingsSearch => const SettingsSearchPage(),
      DrawerDestination.features => const AllFeaturesPage(),
    };
    if (page == null) return;
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    // Close once the new page covers us, so "back" lands on the chat.
    Future<void>.delayed(AppMotion.slow, () {
      if (!mounted) return;
      _drawer.value = 0;
      _quickPanel.value = 0;
    });
  }

  /// The drawer's swipe (right to open, left to push back).
  Map<Type, GestureRecognizerFactory> get _drawerGestures => {
    DrawerDragRecognizer: GestureRecognizerFactoryWithHandlers<DrawerDragRecognizer>(
      () => DrawerDragRecognizer(
        isOpen: () => _drawer.value > 0,
        onStart: () => _onDragStart(_drawer),
        onDelta: (dx) => _onDragDelta(_drawer, _drawerWidth(context), dx),
        onEnd: (velocity) => _onDragEnd(_drawer, _drawerWidth(context), velocity),
        debugOwner: this,
      ),
      (_) {},
    ),
  };

  /// The quick panel's swipe (left to open, right to push back).
  Map<Type, GestureRecognizerFactory> get _quickPanelGestures {
    final settings = MediaQuery.maybeGestureSettingsOf(context);
    return {
      QuickPanelDragRecognizer: GestureRecognizerFactoryWithHandlers<QuickPanelDragRecognizer>(
        () => QuickPanelDragRecognizer(
          isOpen: () => _quickPanel.value > 0,
          onStart: () => _onDragStart(_quickPanel),
          onDelta: (dx) => _onDragDelta(_quickPanel, _quickPanelWidth(context), -dx),
          onEnd: (velocity) => _onDragEnd(_quickPanel, _quickPanelWidth(context), -velocity),
          debugOwner: this,
        ),
        (recognizer) => recognizer.gestureSettings = settings,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final width = _drawerWidth(context);
    final sessionId = ref.watch(currentSessionProvider);
    final prefs = ref.watch(layoutPrefsProvider);
    // Multi-select in a list on screen (the open drawer, or the sidebar):
    // back ends it before anything else.
    final selecting = ref.watch(drawerSelectionProvider.select((s) => s != null));
    final layout = _layout = AdaptiveLayout.resolve(
      window: MediaQuery.sizeOf(context),
      padding: MediaQuery.paddingOf(context),
      hasSession: sessionId != null,
      sidebarOpen: prefs.sidebarOpen,
      panelOpen: prefs.panelOpen,
    );
    final tab = ref.watch(homeTabProvider);
    // No quick panel beside a sidebar (the swipes are off there), or once
    // it's turned off: one left open goes, at once, as the window changes.
    final sidebar = layout.left == LeftPane.sidebar;
    // 快捷入口只属于对话页。消息 / 设置是根页面，左滑不再拉出会话详情的
    // 快捷侧栏；留着的面板也会在切 tab 时收起。
    final quickPanelOn =
        tab == HomeTab.chats &&
        !sidebar &&
        ref.watch(quickPanelProvider.select((p) => p.available || (p.swipe && sessionId != null)));
    if (!quickPanelOn && _quickPanel.value > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _quickPanel.value = 0;
      });
    }
    // The level-1 tab on show. A wide window keeps its navigation on the rail
    // (or the sidebar's identity bar), so the bar is a narrow-window thing.
    //
    // It stays mounted while the keyboard is up: this Scaffold does not resize
    // for the keyboard, so the bar is simply covered by it. Hiding and bringing
    // the bar back made the page under it move by the bar's height twice per
    // keyboard (2026-12-11 用户: 弹出来导致视觉跳跃); keeping it put means the
    // keyboard slides over a still page, as WeChat / Telegram / Discord do.
    final barShown = !layout.isExpanded;
    // The bar stays mounted under the keyboard, and the page above it gives up the
    // bar's strip *in step with the keyboard*: the composer rides the keyboard down
    // and stops exactly on the bar, instead of dropping to the screen bottom first
    // and being pushed back up by the bar (2026-12-11 用户: 弹到最底下又被挤上来).
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final keyboardUp = keyboardInset > 0;
    final content = switch (tab) {
      HomeTab.chats => widget.chatBuilder?.call(_onMenu) ?? ChatScreen(onOpenDrawer: _onMenu, backdrop: false),
      // 消息 = 兴趣推送: a root page of its own, like the chat and the settings hub.
      HomeTab.messages => const DigestPage(),
      HomeTab.settings => const SettingsScreen(rootTab: true),
    };
    // The floating pet outside the app hears every pet state.
    ref.listen<void>(petOverlayBridgeProvider, (_, _) {});
    // A conversation picked anywhere (the drawer, the persistent sidebar, a
    // search, a notification) is what to see: back to 对话, from any tab.
    ref.listen<String?>(currentSessionProvider, (previous, next) {
      if (previous != next) ref.read(homeTabProvider.notifier).showChats();
    });
    return PhoneStopWatcher(
      child: PopScope(
        canPop: tab == HomeTab.chats && !_open && !_quickPanelOpen && !(selecting && sidebar),
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          // Another tab: back goes to the conversation first, before the
          // quick panel, multi-select and the drawer.
          if (tab != HomeTab.chats) {
            ref.read(homeTabProvider.notifier).showChats();
            return;
          }
          final selection = ref.read(drawerSelectionProvider.notifier);
          if (_quickPanelOpen) {
            _closeQuickPanel();
          } else if (selection.active) {
            selection.end();
          } else {
            _closeDrawer();
          }
        },
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: dshSystemOverlay(Theme.of(context).brightness),
          // 首页 / 对话 and the drawer: the custom wallpaper when one is in use.
          child: WallpaperBackdrop(
            child: _DrawerNoticeTheme(
              drawer: _drawer,
              identityBar: _identityBar,
              width: width,
              child: Scaffold(
                backgroundColor: Colors.transparent,
                // The chat screen handles the keyboard itself.
                resizeToAvoidBottomInset: false,
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    // Notifications: routes taps, raises the in-app banner (draws nothing here).
                    ChatAlertHost(onReveal: _revealChat),
                    // 手机本地引擎已删除：后台被切断/挂起的本机提示随之删除。
                    if (ref.watch(operatingSystemProvider) == 'ohos' && !ref.watch(androidSystemFeaturesProvider)) ...[
                      // 系统操作: its session and a handoff's prompt (draws nothing here).
                      const SystemActionsHost(),
                    ],
                    // 每日更新检查：读的是我们自己的清单（COS / update.json），不是上游仓库。
                    // 启动 6 秒后跑一次，24 小时内不重复；有新版本时弹更新页（绘制层为空）。
                    const UpdateLaunchCheck(),
                    // App links / shared files: routes them to their feature (draws nothing).
                    const LinkHost(),
                    // Share codes (分享码): registers its links and files with the router.
                    const ShareCodeHost(),
                    // Share sheet, launcher shortcuts, the tile: into the chat (draws nothing).
                    SystemEntryHost(onReveal: _revealChat),
                    // Forum links (sign-in return, topics): registers them with the router.
                    // DS Bot: keeps its feed and notifications alive with the shell.
                    const BotAlertsHost(),
                    ExcludeSemantics(
                      excluding: _open || _quickPanelOpen,
                      child: _SideParallax(
                        drawer: _drawer,
                        drawerWidth: width,
                        quickPanel: _quickPanel,
                        quickPanelWidth: _quickPanelWidth(context),
                        child: AdaptiveScaffold(
                          layout: layout,
                          // Stored choices arriving at launch snap into place.
                          animate: prefs.loaded,
                          body: Padding(
                            // The bar floats over the page: its strip stays the
                            // page's. The chat composer pays the system inset
                            // itself, so the two land exactly together.
                            padding: EdgeInsets.only(
                              bottom: barShown
                                  ? (HomeTabBar.barHeight - keyboardInset).clamp(0.0, HomeTabBar.barHeight)
                                  : 0,
                            ),
                            child: RawGestureDetector(
                              // translucent: join the hit chain without swallowing taps
                              // meant for the page on show; wraps the whole column so
                              // empty areas still drag. Not 对话详情 beside it: its tabs swipe.
                              // No drawer to pull while the sidebar shows.
                              behavior: HitTestBehavior.translucent,
                              gestures: {if (!sidebar) ..._drawerGestures, if (quickPanelOn) ..._quickPanelGestures},
                              child: content,
                            ),
                          ),
                          sidebar: SessionsDrawer(
                            key: const ValueKey('persistent-sidebar'),
                            // It stays: picking a conversation just shows it.
                            onClose: () {},
                            onOpen: _openDestination,
                            onMessages: () => _showTab(HomeTab.messages),
                          ),
                          rail: AdaptiveRail(
                            onMenu: _onMenu,
                            menuTooltip: AdaptiveChrome.menuTooltipFor(layout),
                            onSearch: _search,
                            onHost: () =>
                                showHostSheet(context, onManage: () => _openDestination(DrawerDestination.remote)),
                            onWeb: () => _openDestination(DrawerDestination.web),
                            onMessages: () => _showTab(HomeTab.messages),
                            onSettings: () => _openDestination(DrawerDestination.settings),
                          ),
                          panel: layout.panelAvailable && sessionId != null
                              ? SessionDetailPage.panel(key: ValueKey(sessionId), sessionId: sessionId)
                              : null,
                        ),
                      ),
                    ),
                    // The tabs: over the page, under the sides pulled over it
                    // (the drawer and the quick panel must cover the bar).
                    if (barShown)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: ExcludeSemantics(
                          // Behind an open side the bar is covered, as the page
                          // under it is; a tap closes the side instead.
                          excluding: _open || _quickPanelOpen || keyboardUp,
                          child: const HomeTabBar(),
                        ),
                      ),
                    Positioned.fill(
                      // The open drawer and its scrim take the swipe that pushes it
                      // back; closed, nothing here is hit.
                      child: RawGestureDetector(
                        behavior: HitTestBehavior.deferToChild,
                        gestures: _drawerGestures,
                        child: _DrawerOverlay(
                          animation: _drawer,
                          width: width,
                          drawer: SessionsDrawer(
                            onClose: _closeDrawer,
                            onOpen: _openDestination,
                            onMessages: () => _showTab(HomeTab.messages),
                            identityBarHeight: _identityBar,
                            drawerMotion: _drawer,
                            showIdentityBar: false,
                          ),
                          onClose: _closeDrawer,
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: RawGestureDetector(
                        behavior: HitTestBehavior.deferToChild,
                        gestures: quickPanelOn ? _quickPanelGestures : const {},
                        child: _DrawerOverlay(
                          animation: _quickPanel,
                          width: _quickPanelWidth(context),
                          fromRight: true,
                          drawer: QuickPanel(
                            motion: _quickPanel,
                            onOpen: _openDestination,
                            onClose: _closeQuickPanel,
                            sessionId: _quickPanelOpen ? sessionId : null,
                          ),
                          onClose: _closeQuickPanel,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// While the drawer is pulled over, notices (floating SnackBars without a
/// margin of their own) stand inside it: [SessionsDrawer.contentEdge] in from
/// either side of its content and [composerToastGap] above its identity bar,
/// clear of every key. Closed, the theme's placement is untouched; in
/// between they follow the drawer. Only SnackBars depend on this, so the
/// chat underneath still never rebuilds while the drawer moves.
class _DrawerNoticeTheme extends StatelessWidget {
  const _DrawerNoticeTheme({required this.drawer, required this.identityBar, required this.width, required this.child});

  final Animation<double> drawer;
  final ValueListenable<double> identityBar;

  /// The drawer's width, its content starting after the left inset.
  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final base = SnackBarTheme.of(context);
    final closed = base.insetPadding;
    final screen = MediaQuery.sizeOf(context).width;
    final padding = MediaQuery.paddingOf(context);
    return AnimatedBuilder(
      animation: Listenable.merge([drawer, identityBar]),
      child: child,
      builder: (context, child) {
        final progress = drawer.value;
        var data = base;
        if (closed != null && progress > 0 && identityBar.value > 0) {
          // A floating SnackBar's margin lies inside the side insets (its
          // SafeArea) and stands on the bottom one, as the drawer's content does.
          final open = EdgeInsets.fromLTRB(
            SessionsDrawer.contentEdge,
            closed.top,
            math.max(0.0, screen - padding.right - width + SessionsDrawer.contentEdge),
            identityBar.value + composerToastGap,
          );
          data = base.copyWith(insetPadding: EdgeInsets.lerp(closed, open, progress));
        }
        return SnackBarTheme(data: data, child: child!);
      },
    );
  }
}

/// Scrim + drawer panel; the only part that rebuilds while the drawer moves. The
/// panel keeps its state when closed, while Visibility suppresses painting,
/// semantics and tickers until the first drag frame reveals it. [QuickPanel]
/// comes the same way, [fromRight].
/// The fluid tier: as a side panel slides over, the page below drifts a little the
/// same way. Only a translation: scaling would make its glass re-sample at a new size.
class _SideParallax extends StatelessWidget {
  const _SideParallax({
    required this.drawer,
    required this.drawerWidth,
    required this.quickPanel,
    required this.quickPanelWidth,
    required this.child,
  });

  final Animation<double> drawer;
  final double drawerWidth;
  final Animation<double> quickPanel;
  final double quickPanelWidth;
  final Widget child;

  static const _share = 0.14;

  @override
  Widget build(BuildContext context) {
    final fluid = AppMotion.fluid(context);
    return AnimatedBuilder(
      animation: Listenable.merge([drawer, quickPanel]),
      child: child,
      builder: (context, child) => Transform.translate(
        offset: Offset(fluid ? _share * (drawer.value * drawerWidth - quickPanel.value * quickPanelWidth) : 0, 0),
        child: child,
      ),
    );
  }
}

class _DrawerOverlay extends StatelessWidget {
  const _DrawerOverlay({
    required this.animation,
    required this.width,
    required this.drawer,
    required this.onClose,
    this.fromRight = false,
  });

  final Animation<double> animation;
  final double width;
  final Widget drawer;
  final VoidCallback onClose;
  final bool fromRight;

  @override
  Widget build(BuildContext context) {
    final scrim = DshSurfaces.of(context).scrim;
    return AnimatedBuilder(
      animation: animation,
      child: RepaintBoundary(child: drawer),
      builder: (context, drawer) {
        final progress = animation.value;
        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: IgnorePointer(
                ignoring: progress == 0,
                child: GestureDetector(
                  onTap: onClose,
                  child: ColoredBox(color: scrim.withValues(alpha: scrim.a * progress)),
                ),
              ),
            ),
            // 面板位置用 Transform 走(paint-only):每帧改 Positioned.left 会让
            // Stack 和整块抽屉重新布局,拖动时白白多一层成本。
            Positioned(
              left: fromRight ? null : 0,
              right: fromRight ? 0 : null,
              top: 0,
              bottom: 0,
              width: width,
              child: Visibility(
                visible: progress > 0,
                maintainState: true,
                child: Transform.translate(
                  offset: Offset((progress - 1) * (width + 24) * (fromRight ? -1 : 1), 0),
                  child: drawer!,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
