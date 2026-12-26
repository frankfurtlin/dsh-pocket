// The tabs on 对话详情. The side panel always shows ConversationOverview, so
// it no longer needs a pane registry of its own.

import 'package:material_ui/material_ui.dart';

import '../plugins/seats/session_plugins_tab.dart';
import 'session_detail_page.dart';
import 'workspace_files.dart';

abstract final class ConversationTabs {
  /// The body behind [tab] for [sessionId].
  static Widget build(SessionTab tab, String sessionId) => switch (tab) {
    SessionTab.files => WorkspaceFilesTab(sessionId: sessionId),
    SessionTab.trajectory => TrajectoryTab(sessionId: sessionId),
    SessionTab.changes => ChangesTab(sessionId: sessionId),
    SessionTab.progress => ProgressTab(sessionId: sessionId),
    SessionTab.context => ContextTab(sessionId: sessionId),
    SessionTab.subagents => SubagentsTab(sessionId: sessionId),
    SessionTab.plugins => SessionPluginsTab(sessionId: sessionId),
  };
}
