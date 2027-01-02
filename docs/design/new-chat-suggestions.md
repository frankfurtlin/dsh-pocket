# 新对话建议（2027-01-02）

> 对象：对话页新会话空状态的四张建议卡（`app/lib/ui/chat/new_chat_suggestions.dart`、
> `newChatSuggestionInputsProvider`、`sessionReferenceSupportProvider`）。

## 目标

让新会话页不再固定展示「看看工作区 / 写个小脚本 / 新建项目 / 讲讲 Git」这类通用示例，
而是直接接着用户自己的工作：最近在做什么、什么置顶了、当前工作区是哪个项目。

## 信息来源与边界

- 不调用模型、不访问外网、不增加定时器；只读取本地状态并向当前 Host 发一次引用能力探测：
  - `sessionsProvider`（当前主机可见会话：排除 blank、subagent、归档，按更新时间倒序）；
  - `workspacesProvider.pinnedSessionIds`；
  - `selectedWorkspaceProvider ?? recentWorkspaceForNewChatProvider`；
  - 引用能力由 `sessionReferenceSupportProvider` 探测：只在有会话列表且新会话建议启用时，
    取一条可见会话调一次 `sessionReferenceResolver/candidates`。Host 的该端点按 live Agent
    查会话，冷会话会返回 `gateway/lookup-not-found`——这证明端点存在，按支持处理；成功则把
    `@[标题](dsh-session:…)` 写进 prompt。旧 Host 端点缺失（`gateway/invocation-unavailable`
    等）或 HTTP 404/405 判为明确不支持，退回纯文本标题。成功/明确不支持按 client 缓存；
    瞬时失败（网络、`gateway/internal` 等）不缓存，下次进入新会话页/重建 provider 时重试。
- 会话引用用 `formatSessionMention(sessionId, title)`：`@[标题](dsh-session:<base64url(JSON id)>)`。
  这是 Host 在 `agent/pre-step` 认识的格式，会把旧会话作为只读快照带入；输入框
  `MentionTextController` 会把整段引用解析成 chip。
- 文案在 `ChatScreen.build` 里用 `context.l10n` 生成（输入由 provider 提供），跟随系统语言
  切换也会更新；会话列表还没读完（无缓存且 loading）时先不显示建议卡，避免先闪一组兜底。
  工作区名称只在卡片详情截断，prompt 里保留完整名称。
- 点击建议只填输入框并聚焦，不自动发送；用户检查后自己决定。

## 选卡规则

有历史会话时按顺序取，最多 4 张：

1. **接着上次**（最近一条会话；如果它正在跑则改为 **盯下进度**）——引用该会话，要求概述
   已完成/未收尾并问下一步。
2. **复盘最近**——只看最近 48 小时内更新过的会话（至少 2 条），取最新最多 3 条（Host 每条
   消息 `maxReferences` 上限为 3），按主题归类、找卡点和待办，给今天最值得推进的 3 件事；
   近 2 天没有足够会话时省略这张卡。
3. **回看置顶**（存在置顶且不是最近那条）否则 **回到项目**（当前工作区）否则 **看看这里**。
4. **给点新点子**——同样只看最近 48 小时内更新过的会话，取最新最多 3 条，给 3 个能马上动手的
   新方向，按价值/耗时排序；近 2 天没有会话时省略，由兜底卡补位。

不够 4 张时用「找点活干」「检查 Git」「看看这里」「写个小脚本」补齐；完全没有历史会话时直接
返回这组四个兜底建议。

## UI 约束

- 仍用 `SuggestionCards` 的 2×2 卡片；副标题按视觉宽度截断（全角 2、半角 1，上限 14），
  避免一张卡放不下时整个网格一起隐藏详情。
- 语言切换时由 `appLanguageProvider` 触发重建；会话列表、置顶或工作区变化也会更新。
- 关闭入口沿用 设置 › 界面 › 聊天建议（`settings.chatSuggestions`）。

## 测试

- `app/test/chat/new_chat_suggestions_test.dart`：历史/工作区选卡与规范引用、运行中、置顶、
  无历史兜底、无引用能力退回纯文本、标题压缩、多引用 chip 解析、中英文、provider 组合、
  冷会话 `lookup-not-found` 判为支持、端点缺失/瞬时失败/缓存与重试、加载中不闪兜底、
  长工作区名保留在 prompt、乱序会话与括号转义、48 小时窗口与最多 3 条引用、无近两天会话
  隐藏复盘/点子、卡片渲染与点击回调。
