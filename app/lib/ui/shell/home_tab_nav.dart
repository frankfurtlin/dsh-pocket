// 从 home shell 外面切一级 tab（消息 / 设置）。
//
// 谁用：`dshpocket://open/digest` 这条深链（Android 的兴趣推送点开就是它，
// android/.../digest/DigestSync.kt 的 TAP_URI）、设置首页里那一行「兴趣推送」。
// 两个地方都可能站在一个 push 上来的页面里（设置首页自己也会被 push），而 tab
// 只在 shell 里看得见 —— 所以先把上面的页面收回到根，再切。

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/home_tab_state.dart';

/// 切到 [tab]：关掉压在 shell 上的页面，再让 shell 显示这一页。
void showHomeTab(BuildContext context, HomeTab tab) {
  Navigator.of(context).popUntil((route) => route.isFirst);
  ProviderScope.containerOf(context, listen: false).read(homeTabProvider.notifier).select(tab);
}
