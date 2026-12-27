// The home shell's three level-1 tabs: 对话 / 消息 / 设置.
//
// The chosen tab lives here rather than in HomeShell's own state because more
// than the bar writes it: the drawer's 设置 entry, the rail's and the identity
// bar's 消息 / ⚙ keys, the settings hub's 兴趣推送 row and the `dshpocket://open/
// digest` deep link (the interest push's notification) all switch tabs.

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One of the home shell's three tabs, in the bar's order.
enum HomeTab {
  /// The conversation (and its list): what the app opens on.
  chats,

  /// 兴趣推送 (DigestPage): the interest feed, the root page the second tab
  /// shows.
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
