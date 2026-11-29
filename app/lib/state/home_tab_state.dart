// The home shell's three level-1 tabs: 对话 / 消息 / 设置.
//
// The chosen tab lives here rather than in HomeShell's own state because more
// than the bar writes it: the drawer's 设置 entry and the rail's ⚙ switch to
// the settings tab, and a deep link will be able to do the same later.

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One of the home shell's three tabs, in the bar's order.
enum HomeTab {
  /// The conversation (and its list): what the app opens on.
  chats,

  /// 兴趣推送 — a placeholder until its page lands.
  messages,

  /// Settings as a root page (SettingsScreen), not a pushed one.
  settings,
}

/// Which tab the shell shows; HomeTab.chats until someone picks another.
///
/// Not persisted: a launch starts on the conversation, as before.
class HomeTabController extends Notifier<HomeTab> {
  @override
  HomeTab build() => HomeTab.chats;

  /// Shows [tab]. Anyone may call this (a deep link included).
  void select(HomeTab tab) {
    if (state != tab) state = tab;
  }

  /// Back to the conversation: the back key on another tab.
  void showChats() => select(HomeTab.chats);
}

final homeTabProvider = NotifierProvider<HomeTabController, HomeTab>(HomeTabController.new);
