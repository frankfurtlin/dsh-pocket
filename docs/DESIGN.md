# DESIGN

改代码前先看；更细的代码地图与逐目录入口见 [docs/architecture.md](architecture.md)。本文只留判断与约束，文档与源码冲突时以源码为准。

## 架构与模块边界

- Android App（对外发布路径）：`app/lib/` 是 Flutter UI、Riverpod 状态和 l10n；`app/android/` 是 Kotlin/Java 宿主，含 `bridge/BridgeService`（WSS）、`phone/` 手机操控、`runtime/` 引擎、`update/`、`files/`、`notify/` 等。
- 网络客户端：`packages/dsh_client` 是纯 Dart 的 DSH API 客户端（HTTP、mux WebSocket、会话/工作区/审批等），不依赖 Flutter；`packages/dsh_remote` 是远程传输；`packages/dartssh2` 是 vendored 的 SSH 实现。
- 服务器与运行时：`packages/bridge-server` 是独立的 Node 手机桥，提供 `/mcp`（Streamable HTTP，供宿主 DSH 调用 `phone_*`）和 `/bridge/ws`（手机出站 WebSocket）；`runtime/` 是随 App/宿主分发的 DSH 运行时、补丁和宿主侧桥（`/dsh-pocket/v1/*`）；`tools/pocket/` 是服务端脚本与发布工具。
- 远程链路：App 用 SSH 连接用户主机，把远端 `dsh web` 端口转发到本机并用登录令牌连接；手机桥是另一条手机出站的 WSS，反向让 Agent 操作手机。两条链路互相独立。
- 边界：`ui/` 可以依赖任何目录，`ui/` 以外不能 import `ui/`（架构约定见 `docs/architecture.md` §2.5）；跨页状态只能在 `app/lib/state/`；`dsh_client` 不依赖 Flutter。

## 必须保持的不变量

- 一个状态只有一个 owner（见 `docs/architecture.md` §2.3）；UI 通过 notifier 方法改，不直接写状态；全局 provider 放 `app/lib/state/`。
- 生成物不手改：`app/lib/l10n/gen/*`、`app/lib/l10n/app_*.arb`、`app/build/`、`.dart_tool/`。l10n 只改 `app/lib/l10n/parts/*_{zh,en}.arb`，再跑 `python3 app/tool/l10n_merge.py`（只校验用 `--check`）。
- 手机桥能力一致：`BridgeService.CAPS` 的每项在 `BridgeService` 有 `case`、`packages/bridge-server/src/tools.js` 有对应工具、`packages/bridge-server/tools/fake-phone.mjs` 有同步行为；少一处就会“宣告了但调用失败”。
- 手机桥鉴权：`/bridge/ws` 默认必须由 DSH gateway 验证 `dsh_gateway_token`；`/mcp` 无独立鉴权，只允许 loopback 对端。`DSH_BRIDGE_ALLOW_NO_AUTH=1` 仅用于本地开发，部署不得设置。WebSocket `Origin` 在设置 `DSH_BRIDGE_PUBLIC_ORIGIN` 时精确匹配，未设置时按请求 `Host` 同主机同端口校验（缺 `Origin` 的非浏览器客户端放行）；生产仍应显式设置 `DSH_BRIDGE_PUBLIC_ORIGIN`。
- 凭据：SSH 密码/私钥/口令、attach token、gateway token、API key 只存安全存储；日志、诊断、分享、错误文案不出现完整凭据。Android 桥的 gateway token 由 AndroidKeyStore AES-GCM 加密保存。
- SSH 主机密钥：首次连接请求用户确认指纹并固定，之后不匹配必须 fail closed，直到用户显式重置（`hostKeyFingerprint` / `checkHostKey`）。
- 版本：App 改动同时改 `app/pubspec.yaml` 与 `app/lib/state/app_info.dart` 的默认版本；用户可见变化写进 `CHANGELOG.md`。
- 平台：Android 明文 HTTP 仅允许 loopback（`app/android/app/src/main/res/xml/network_security_config.xml`）；公网桥/网关必须 HTTPS/WSS。
- 构建：本地构建禁用；APK 只从 CNB 云端构建并经本机 release 密钥签名，发布脚本只接受签名后的 `dist/` 产物。

## 关键取舍

- 远程主机新建时默认 attach-only，同时保留 managed 模式（经 SSH 在用户主机上启动 `dsh web`）：默认不动用户已在运行的实例；代价是 attach-only 下 `dsh web` 没跑就连不上，需要用户手动启动或改用 managed。
- 手机桥是宿主上的独立 Node 服务，而不是让手机监听入站端口：手机主动 WSS 出站，手机无需公网暴露；代价是用户要部署桥和反向代理。
- 桥用 DSH gateway 的会话 cookie 鉴权，而不是自建账号体系：复用已有登录；代价是依赖 gateway 的会话语义与可达性。
- 原生 Flutter UI 而不是内嵌 DSH Web：更适合手机交互并支持原生能力；代价是 API 与交互的双端同步成本。
- 本机只跑 analyze/test 与签名，不构建 APK：避免打爆 2 核开发机；代价是每次构建要推 CNB 并等待云端。
- 自更新用自己托管、签名校验的清单加 APK 签名/SHA-256 校验，而不是只信下载页面：防止清单被替换；代价是密钥与发布流程要严格维护。
- 单用户桥，不做队列/多租户：实现简单可审计；代价是手机离线即失败、共用同一命名空间。

## 数据流 / 状态归属

- 对话：`ChatController.send()` → `DshClient.prompt()`（经 HTTP/SSH 隧道或 carrier）→ 宿主 `$events` → `DshMux` → `ChatTranscript` → `ChatState` → UI。重连后重开 follow 并取快照；审批/提问应答走同一事件流。
- 手机桥：Agent 调 MCP `phone_*` → `bridge-server` 的 `PhoneRegistry` 选择在线手机 → WSS `{t:'call', op, args}` → `BridgeService` 执行 → `{t:'res', ...}` 回桥 → MCP 返回。桥只在内存保存在线手机与待应答请求，不持久化手机数据。
- 状态归属（详见 `docs/architecture.md` §2.3）：主机/SSH/当前主机在 `state/hosts_state.dart`；连接装配在 `state/connection_state.dart`；单会话聊天在 `state/chat_state.dart`；会话列表在 `state/sessions_state.dart`；设置/密钥在 `state/settings_state.dart`；插件在 `state/plugins_state.dart`；更新在 `state/update_state.dart`；本机运行时是 `runtime/`（事实源在 Kotlin `RuntimeController`）；手机操控在 `state/phone_state.dart`（原生 `SafetyGate` 是最终门）。
- 凭据存放：SSH 密码/私钥、attach token 等由 `SecureSecretStore`（`flutter_secure_storage`）按 host id 存储；主机配置（不含密钥）在 SharedPreferences；Android 桥的 gateway token 存在 `dsh_mobile_creds`，值由 AndroidKeyStore AES-GCM 封装。
- 更新：`update.json` 清单与 APK 做 size/SHA-256/签名校验（自家镜像清单要求 Ed25519 签名）；下载与安装状态在 `state/update_state.dart`。

## 相关文档

- 全局代码地图：[docs/architecture.md](architecture.md)
- 子系统设计：[docs/design/](design/)、[docs/design/bridge-contract.md](design/bridge-contract.md)、[docs/design/privileged-paths.md](design/privileged-paths.md)、[docs/design/background-execution.md](design/background-execution.md)、[docs/design/new-chat-suggestions.md](design/new-chat-suggestions.md)
- 验证：[docs/testing.md](testing.md)、[docs/verify.md](verify.md)、[docs/regression-checklist.md](regression-checklist.md)
- 安全：[SECURITY.md](../SECURITY.md)、[docs/security/threat-model.md](security/threat-model.md)
- 构建/发布：[docs/build.md](build.md)、[docs/release.md](release.md)
