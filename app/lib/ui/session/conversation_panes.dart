// What can be shown about a conversation, in one place: the tabs on 对话详情
// (the side panel now always shows its overview directly).

import 'package:material_ui/material_ui.dart';

import '../plugins/seats/session_plugins_tab.dart';
import '../theme/app_icons.dart';
import 'session_detail_page.dart';
import 'workspace_files.dart';

/// One thing to see about a conversation.
class ConversationPane {
  const ConversationPane({required this.id, required this.icon, required this.label, required this.build, this.tab});

  final String id;
  final IconData icon;
  final String Function() label;
  final Widget Function(String sessionId) build;

  /// Its tab on 对话详情.
  final SessionTab? tab;

  static ConversationPane _ofTab(SessionTab tab, IconData icon, Widget Function(String) build) =>
      ConversationPane(id: tab.name, icon: icon, label: () => tab.label, build: build, tab: tab);

  static final Map<SessionTab, ConversationPane> _tabs = {
    SessionTab.files: _ofTab(SessionTab.files, AppIcons.files, (id) => WorkspaceFilesTab(sessionId: id)),
    SessionTab.trajectory: _ofTab(SessionTab.trajectory, AppIcons.trajectory, (id) => TrajectoryTab(sessionId: id)),
    SessionTab.changes: _ofTab(SessionTab.changes, AppIcons.diff, (id) => ChangesTab(sessionId: id)),
    SessionTab.progress: _ofTab(SessionTab.progress, AppIcons.todo, (id) => ProgressTab(sessionId: id)),
    SessionTab.context: _ofTab(SessionTab.context, AppIcons.file, (id) => ContextTab(sessionId: id)),
    SessionTab.subagents: _ofTab(SessionTab.subagents, AppIcons.subagents, (id) => SubagentsTab(sessionId: id)),
    SessionTab.plugins: _ofTab(SessionTab.plugins, AppIcons.plugin, (id) => SessionPluginsTab(sessionId: id)),
  };

  /// The pane behind [tab].
  static ConversationPane ofTab(SessionTab tab) => _tabs[tab]!;
}
