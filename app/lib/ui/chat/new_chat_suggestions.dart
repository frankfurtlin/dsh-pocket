// 新会话页的四个建议：结合最近会话、置顶会话和当前工作区在本地即时生成，
// 不调模型、不联网。历史会话在 Host 支持引用时写成规范引用
// （`@[标题](dsh-session:…)`），点一下只是填进输入框，用户检查后自己发送。

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show IconData;

import '../../l10n/l10n.dart';
import '../../state/connection_state.dart';
import '../../state/sessions_state.dart' show recentWorkspaceForNewChatProvider, sessionsProvider;
import '../../state/workspaces_state.dart' show selectedWorkspaceProvider, workspaceTitle, workspacesProvider;
import '../theme/app_icons.dart';
import 'empty_actions.dart' show SuggestionTint;
import 'empty_state.dart';

/// 卡片副标题的最大视觉宽度（全角按 2、半角按 1 计）：两列时保证详情一行放得下。
const suggestionDetailUnits = 14;

/// 「复盘最近」和「给点新点子」只看最近两天的会话；Host 每条消息最多带 3 条会话引用。
const suggestionRecentWindow = Duration(hours: 48);
const suggestionMaxSessionRefs = 3;

/// 把会话标题/工作区名压成副标题长度；放不下时截断并补省略号。
String compactSuggestionText(String text, {int maxUnits = suggestionDetailUnits}) {
  final cleaned = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (cleaned.isEmpty) return '';
  final runes = cleaned.runes.toList(growable: false);
  int widthOf(int rune) => _isWideRune(rune) ? 2 : 1;
  final total = runes.fold<int>(0, (sum, rune) => sum + widthOf(rune));
  if (total <= maxUnits) return cleaned;
  final limit = maxUnits - 1;
  var used = 0;
  var end = 0;
  for (var i = 0; i < runes.length; i++) {
    final width = widthOf(runes[i]);
    if (used + width > limit) break;
    used += width;
    end = i + 1;
  }
  if (end == 0) return '…';
  return '${String.fromCharCodes(runes.take(end))}…';
}

bool _isWideRune(int rune) =>
    (rune >= 0x1100 && rune <= 0x115F) ||
    (rune >= 0x2E80 && rune <= 0xA4CF) ||
    (rune >= 0xAC00 && rune <= 0xD7A3) ||
    (rune >= 0xF900 && rune <= 0xFAFF) ||
    (rune >= 0xFE30 && rune <= 0xFE6F) ||
    (rune >= 0xFF00 && rune <= 0xFF60) ||
    (rune >= 0xFFE0 && rune <= 0xFFE6) ||
    (rune >= 0x20000 && rune <= 0x3FFFD);

class _Draft {
  const _Draft(this.icon, this.label, this.prompt, {this.detail});

  final IconData icon;
  final String label;
  final String prompt;
  final String? detail;
}

String _titleOf(SessionSummary session) => (session.title ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();

String _mentionOf(SessionSummary session, {required bool canonical, required L10n l}) {
  final title = _titleOf(session);
  return canonical ? formatSessionMention(session.sessionId, title) : l.viewSuggestPlainTitle(title);
}

String _mentionsOf(Iterable<SessionSummary> sessions, {required bool canonical, required L10n l}) =>
    sessions.map((s) => _mentionOf(s, canonical: canonical, l: l)).join(' ');

List<SessionSummary> _titledSessions(List<SessionSummary> sessions) {
  final list = [
    for (final session in sessions)
      if (session.sessionId.isNotEmpty && _titleOf(session).isNotEmpty) session,
  ]..sort((a, b) {
      final byTime = b.updatedAt.compareTo(a.updatedAt);
      return byTime != 0 ? byTime : a.sessionId.compareTo(b.sessionId);
    });
  return list;
}

SessionSummary? _firstPinned(List<SessionSummary> titled, List<String> pinnedIds, {String? excludeId}) {
  if (pinnedIds.isEmpty) return null;
  final byId = {for (final session in titled) session.sessionId: session};
  for (final id in pinnedIds) {
    if (id == excludeId) continue;
    final session = byId[id];
    if (session != null) return session;
  }
  return null;
}

/// 生成新会话页的四条建议（最多四条）：
/// 1. 接着最近一次会话 / 盯住正在跑的那条；
/// 2. 串起最近三个会话复盘；
/// 3. 回看置顶会话，或回到当前项目；没有会话时看看这里；
/// 4. 基于最近工作给新点子；
/// 没有历史时用四个具体的兜底起点。
List<ChatSuggestion> buildNewChatSuggestions({
  required List<SessionSummary> sessions,
  required Workspace? currentWorkspace,
  List<String> pinnedSessionIds = const [],
  bool canReferenceSessions = false,
  L10n? l10n,
  DateTime? now,
}) {
  final l = l10n ?? appL10n;
  final nowDt = now ?? DateTime.now();
  final titled = _titledSessions(sessions);
  final recent = titled.where((s) => nowDt.difference(s.updatedAt) <= suggestionRecentWindow).toList();
  final drafts = <_Draft>[];
  final usedLabels = <String>{};

  void add(_Draft draft) {
    if (usedLabels.contains(draft.label)) return;
    usedLabels.add(draft.label);
    drafts.add(draft);
  }

  if (titled.isEmpty) {
    add(_Draft(AppIcons.folderOpen, l.viewSuggestInspect, l.viewSuggestInspectPrompt, detail: l.viewSuggestInspectHint));
    add(_Draft(AppIcons.tool, l.viewSuggestBuild, l.viewSuggestBuildPrompt, detail: l.viewSuggestBuildHint));
    add(_Draft(AppIcons.fork, l.viewSuggestGitCheck, l.viewSuggestGitCheckPrompt, detail: l.viewSuggestGitCheckHint));
    add(_Draft(AppIcons.terminal, l.viewSuggestScript, l.viewSuggestScriptPrompt, detail: l.viewSuggestScriptHint));
  } else {
    final latest = titled.first;
    if (latest.running) {
      add(
        _Draft(
          AppIcons.running,
          l.viewSuggestRunning,
          l.viewSuggestRunningPrompt(_mentionOf(latest, canonical: canReferenceSessions, l: l)),
          detail: l.viewSuggestRunningHint,
        ),
      );
    } else {
      add(
        _Draft(
          AppIcons.history,
          l.viewSuggestContinue,
          l.viewSuggestContinuePrompt(_mentionOf(latest, canonical: canReferenceSessions, l: l)),
          detail: compactSuggestionText(_titleOf(latest)),
        ),
      );
    }

    final recapPool = recent.take(suggestionMaxSessionRefs).toList();
    if (recapPool.length >= 2) {
      add(
        _Draft(
          AppIcons.summary,
          l.viewSuggestRecap,
          l.viewSuggestRecapPrompt(_mentionsOf(recapPool, canonical: canReferenceSessions, l: l)),
          detail: l.viewSuggestRecapHint(recapPool.length),
        ),
      );
    }

    final pinned = _firstPinned(titled, pinnedSessionIds, excludeId: latest.sessionId);
    if (pinned != null) {
      add(
        _Draft(
          AppIcons.pin,
          l.viewSuggestPinned,
          l.viewSuggestPinnedPrompt(_mentionOf(pinned, canonical: canReferenceSessions, l: l)),
          detail: compactSuggestionText(_titleOf(pinned)),
        ),
      );
    } else if (currentWorkspace != null) {
      final workspace = workspaceTitle(currentWorkspace);
      add(
        _Draft(
          AppIcons.folderOpen,
          l.viewSuggestProject,
          l.viewSuggestProjectPrompt(workspace),
          detail: compactSuggestionText(workspace),
        ),
      );
    } else {
      add(
        _Draft(
          AppIcons.folderOpen,
          l.viewSuggestInspect,
          l.viewSuggestInspectPrompt,
          detail: l.viewSuggestInspectHint,
        ),
      );
    }

    final ideaPool = recent.take(suggestionMaxSessionRefs).toList();
    if (ideaPool.isNotEmpty) {
      add(
        _Draft(
          AppIcons.tip,
          l.viewSuggestIdeas,
          l.viewSuggestIdeasPrompt(_mentionsOf(ideaPool, canonical: canReferenceSessions, l: l)),
          detail: l.viewSuggestIdeasHint,
        ),
      );
    }

    if (drafts.length < 4) {
      add(_Draft(AppIcons.tool, l.viewSuggestBuild, l.viewSuggestBuildPrompt, detail: l.viewSuggestBuildHint));
    }
    if (drafts.length < 4) {
      add(
        _Draft(AppIcons.fork, l.viewSuggestGitCheck, l.viewSuggestGitCheckPrompt, detail: l.viewSuggestGitCheckHint),
      );
    }
    if (drafts.length < 4) {
      add(
        _Draft(AppIcons.folderOpen, l.viewSuggestInspect, l.viewSuggestInspectPrompt, detail: l.viewSuggestInspectHint),
      );
    }
    if (drafts.length < 4) {
      add(
        _Draft(AppIcons.terminal, l.viewSuggestScript, l.viewSuggestScriptPrompt, detail: l.viewSuggestScriptHint),
      );
    }
  }

  const tints = [SuggestionTint.teal, SuggestionTint.violet, SuggestionTint.amber, SuggestionTint.blue];
  return [
    for (var i = 0; i < drafts.length && i < 4; i++)
      ChatSuggestion(drafts[i].icon, drafts[i].label, drafts[i].prompt, detail: drafts[i].detail, tint: tints[i]),
  ];
}

/// 新会话建议需要的数据；文案在界面构建时随当前语言生成，系统语言切换也能跟上。
class NewChatSuggestionInputs {
  const NewChatSuggestionInputs({
    required this.sessions,
    required this.currentWorkspace,
    required this.pinnedSessionIds,
    required this.canReferenceSessions,
    required this.sessionsReady,
  });

  final List<SessionSummary> sessions;
  final Workspace? currentWorkspace;
  final List<String> pinnedSessionIds;
  final bool canReferenceSessions;

  /// 会话列表已读完（或已有缓存）才展示建议，避免加载中先闪一组兜底卡。
  final bool sessionsReady;
}

/// 每个连接只探测一次对话引用能力：Host 有 `sessionReferenceResolver/candidates`
/// 且能应答才使用 `@[标题](dsh-session:…)`，旧 Host/端点不可用则退回纯文本标题。
///
/// 该端点按 live Agent 查找会话：冷会话（包括刚重启的 Host）会返回
/// `gateway/lookup-not-found`——这恰好证明端点存在，按支持处理。成功/明确不支持
/// 按 client 缓存；瞬时失败不缓存，下次进入新会话页或会话列表刷新时会再试。
enum _ReferenceSupportDecision { supported, unsupported, unknown }

class _ProbeSlot {
  Future<_ReferenceSupportDecision>? future;
}

final _referenceSupportCache = Expando<_ProbeSlot>('dsh-session-reference-support');

Future<_ReferenceSupportDecision> _classifyReferenceProbe(DshClient client, String sessionId) async {
  try {
    await client.sessionReferences(sessionId, '');
    return _ReferenceSupportDecision.supported;
  } on DshRemoteException catch (error) {
    if (error.code == 'gateway/lookup-not-found') {
      return _ReferenceSupportDecision.supported;
    }
    if (const {
      'gateway/invocation-unavailable',
      'gateway/definition-unavailable',
      'gateway/method-unavailable',
      'METHOD_NOT_ALLOWED',
    }.contains(error.code)) {
      return _ReferenceSupportDecision.unsupported;
    }
    return _ReferenceSupportDecision.unknown;
  } on DshHttpException catch (error) {
    if (error.statusCode == 404 || error.statusCode == 405) {
      return _ReferenceSupportDecision.unsupported;
    }
    return _ReferenceSupportDecision.unknown;
  } on Object {
    return _ReferenceSupportDecision.unknown;
  }
}

Future<bool> _probeSessionReferenceSupport(DshClient client, String sessionId) {
  if (!client.canListReferences) return Future<bool>.value(false);
  final slot = _referenceSupportCache[client] ??= _ProbeSlot();
  final cached = slot.future;
  if (cached != null) return cached.then((decision) => decision == _ReferenceSupportDecision.supported);
  final probe = _classifyReferenceProbe(client, sessionId).then((decision) {
    if (decision == _ReferenceSupportDecision.unknown) slot.future = null;
    return decision;
  });
  slot.future = probe;
  return probe.then((decision) => decision == _ReferenceSupportDecision.supported);
}

final sessionReferenceSupportProvider = FutureProvider.autoDispose<bool>((ref) async {
  final client = ref.watch(activeConnectionProvider).value?.client;
  if (client == null || !client.canListReferences) return false;
  final sessions = ref.watch(sessionsProvider).value ?? const <SessionSummary>[];
  final probe = sessions.where((s) => s.sessionId.isNotEmpty).firstOrNull;
  if (probe == null) return false;
  return _probeSessionReferenceSupport(client, probe.sessionId);
});

final newChatSuggestionInputsProvider = Provider.autoDispose<NewChatSuggestionInputs>((ref) {
  final sessionsAsync = ref.watch(sessionsProvider);
  final registry = ref.watch(workspacesProvider);
  final workspace = ref.watch(selectedWorkspaceProvider) ?? ref.watch(recentWorkspaceForNewChatProvider);
  final canReference = ref.watch(sessionReferenceSupportProvider).value ?? false;
  return NewChatSuggestionInputs(
    sessions: sessionsAsync.value ?? const <SessionSummary>[],
    currentWorkspace: workspace,
    pinnedSessionIds: registry.pinnedSessionIds,
    canReferenceSessions: canReference,
    sessionsReady: sessionsAsync.hasValue || !sessionsAsync.isLoading,
  );
});
