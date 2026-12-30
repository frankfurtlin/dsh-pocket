# Threat Model

> 覆盖当前 Android 主路径：SSH 远程主机 + 手机桥（WSS），以及服务端手机桥的暴露面。仓库还包含 iOS/鸿蒙宿主、本机运行时和特权手机操控等代码；它们不在当前发布验收主路径内，但接触同一凭据/权限面，改动时仍需更新本模型。

## 资产

- 凭据：DSH gateway 会话令牌 `dsh_gateway_token`、DSH 登录/attach token、SSH 密码/私钥/口令、远程主机/中继账号与 token、模型/provider API key、分享托管链接密钥；发布签名密钥与 COS/CNB 凭据只应在开发机/CI 的受保护位置，但泄漏同样严重。
- 手机上的数据：屏幕内容/截图、UI 树（含输入框、通知）、剪贴板、相册/媒体、用户授权目录文件、已安装应用列表、设备信息；会话列表、聊天记录、附件与摘要缓存由 App 持有。
- 主机与设备控制权：通过 SSH 访问用户 DSH 主机的能力；通过无障碍/特权通道点按、输入、启动 App、读写手机文件、安装更新的能力；通过手机桥让 Agent 操作手机的能力。
- 服务与可用性：DSH 主机上的 `dsh web`、gateway、手机桥；手机上的 App 及常驻连接。

## 入口与不可信输入

- 公网可达的手机桥 `/bridge/ws`（用户用反向代理发布）：任何网络客户端都可尝试连接，需要 gateway 会话 cookie 认证。
- 手机桥 `/mcp`（默认 `127.0.0.1:3082`）：无会话检查，只按对端地址判断 loopback；供宿主 DSH 的 MCP client 使用。
- 手机桥 `/bridge/download/*`（配置 `DSH_BRIDGE_DOWNLOAD_DIR` 时）：文件下载，与 `/bridge/ws` 使用同一会话校验。
- 端口后面的 `dsh web`：`/api/*`、`/dsh-pocket/v1/*` 等宿主侧接口，依赖 DSH web 自身的登录与 Origin/Host 守卫。
- `phone_*` 工具参数，以及来自 Agent/模型的指令：可能受提示注入或错误推理影响，不能当作可信请求；桥和手机侧必须校验输入。
- 手机回传内容（UI 文本、剪贴板、文件、截图）、远端会话内容、WebView 页面、分享链接与 `.dshpocket` 文件：都按不可信数据解析和渲染。
- App 的外部入口：`dshpocket://` 深链、`ACTION_SEND` 分享、`ACTION_VIEW` 打开文件（`content:`/`file:`）、文件选择器、剪贴板粘贴、网关登录页与 WebView。
- 远端 SSH 主机/服务：首次连接时主机密钥未知，之后仍可能被冒充或替换。更新源 `update.json`/APK 与 GitHub 等网络响应同样不可信。
- 本地其他 App/进程：同设备应用可调用已导出组件或访问共享存储；开发机上任何能访问 loopback 的进程都可能调用 `/mcp`。
- 系统无障碍事件、Shizuku/Sui/root/ADB 通道返回的数据和管理器输出：仅作状态/证据，不作可信指令。

## 信任边界

1. **手机 ↔ 反向代理 ↔ 手机桥**：网络不可信，TLS 终止在用户的反向代理；边界上由 gateway 会话 cookie 认证，生产需校验 Origin。`allowUnauthenticated` 会移除该边界。
2. **手机桥 ↔ 宿主 DSH/本机进程**：loopback 边界。桥信任 loopback 对端调用 `/mcp`，不区分具体本机进程；反向代理或端口转发若把 `/mcp` 带进来，这条边界失效。
3. **App ↔ 远端主机**：SSH 加密并验证主机密钥，之后隧道内是用户自己的 DSH。主机被攻陷时其上的 Agent/会话/服务器都不可信；首次信任前存在 TOFU 风险。
4. **Flutter UI ↔ Android 原生层**：同一 App 进程/沙箱内通过 MethodChannel 通信，互相信任；系统权限、KeyStore、无障碍服务由 Android 保证。
5. **App ↔ Android 系统/其他 App**：通过已导出组件、Intent、共享存储、无障碍、Shizuku/root/ADB 交互；用户授权和系统权限是这里的授权来源。
6. **App ↔ 更新分发**：HTTPS + 清单签名 + APK 签名/SHA-256；发布密钥和更新源被替换会破坏这条链。

## 认证 / 授权假设

- 手机桥不铸造 token，而是把手机提交的 `dsh_gateway_token` 用 loopback 请求发给 `DSH_BRIDGE_GATEWAY` 中的 gateway 核验；成功结果按 token 指纹缓存 15s（`DSH_BRIDGE_SESSION_CACHE_MS` 可调），失败或网关不可达一律拒绝。假设 gateway 自己正确实现会话过期与撤销。
- `/bridge/ws` 的 `Origin` 校验：设置 `DSH_BRIDGE_PUBLIC_ORIGIN` 时要求 `Origin` 与该值精确相等；未设置时，凡带 `Origin` 的升级请求必须与请求 `Host` 同主机同端口（`Origin: null`、畸形值和跨站来源拒绝），不带 `Origin` 的非浏览器客户端放行。假设生产部署显式设置 `DSH_BRIDGE_PUBLIC_ORIGIN`，且反向代理保留 `Host`、不剥离/伪造该头。
- `/mcp` 没有鉴权，安全性完全依赖“只有本机可信进程能连到 loopback”；假设没有本机恶意进程，也没有把 `/mcp` 暴露给代理/端口转发。代码的 loopback 对端检查无法识别本机代理。
- App 的 SSH 主机密钥采用 TOFU：首次连接要求用户确认 fingerprint 后固定，不匹配必须拒绝并需用户显式重置；假设用户核对了指纹。
- Android 无障碍自动化需要系统开启 `BridgeService.A11yService`（或本地手机操控的 `PhoneA11yService`）**且** App 内对应开关打开；假设用户知道开启后的能力范围。桥的自动化动作没有逐次人工确认弹窗。
- 特权通道（Shizuku/Sui/root/ADB）只在用户主动选择/授权后可用；假设 root/管理器/ADB 配对本身可信，App UID 隔离有效。
- 自动更新的自家镜像清单必须携带有效 Ed25519 签名；APK 替换还受 Android 安装器签名约束。假设发布私钥未泄漏，用户安装的是 `CN=DSH Pocket` 签名的 release。
- 主机配置（地址、端口、用户名）不算秘密；密码、私钥、token 一律在安全存储。假设 Android KeyStore 与锁屏保护有效。

## 特权操作与高风险组件

- `app/android/app/src/main/java/top/frankfurtlin/dshpocket/bridge/BridgeService.java`：常驻前台服务，持有已认证 WSS；处理 `files.save`、`files.open`、`fs.*`、剪贴板、通知、启动 App、截图、无障碍操作等。它接受来自桥的 `phone_*` 调用。`files.save` 的 `path`/`url` 来源不限于用户授权根，需在评审时特别关注。
- `app/android/app/src/main/java/top/frankfurtlin/dshpocket/bridge/A11yService.java`：无障碍服务，可读当前窗口树、截图、注入点击/滑动/文本；运行受 App 内 `a11yEnabled` 与系统服务开关两层控制。
- `app/android/app/src/main/kotlin/top/frankfurtlin/dshpocket/phone/`（本地引擎路径）：`PhoneControl`/`SafetyGate`、`PhoneA11yService`、Shizuku/Sui/root/ADB 后台屏与 shell（`WRITE_SECURE_SETTINGS`、特权虚拟屏/输入注入）。这些能力很大；多个设计文档记录其设备矩阵尚未全部真机验收。
- `app/android/app/src/main/kotlin/top/frankfurtlin/dshpocket/update/`：`REQUEST_INSTALL_PACKAGES` 与 Shizuku/ADB 特权安装，需防止被替换的清单/APK 造成降级或提权。
- `app/android/app/src/main/kotlin/top/frankfurtlin/dshpocket/bridge/BridgePlugin.kt`：读取 App WebView 的 `dsh_gateway_token` cookie（`gatewayCookie`）、用账号密码向 gateway 登录（`gatewayLogin`）并把 token 写入 AndroidKeyStore 加密存储；这些路径不得打印密码/token。
- WebView 与深链/分享导入：打开远端页面、读取深链和分享文件；处理不可信 URL/文件/HTML 时不得把宿主凭据或本地文件泄漏出去。
- `tools/pocket/` 发布与更新工具：签名、COS 上传、清单生成；凭据只从本机受保护位置读取，不能进仓库、CI 日志或文档。
- `app/lib/remote/` SSH/远程 transport：处理密码/私钥、主机密钥确认与隧道转发；`packages/bridge-server/src/session.js` 把 token 发给 gateway——两者都接触凭据。

## 代码之外无法确认的假设

- DSH gateway 的身份/会话实现、HTTPS 证书、Caddy/反向代理配置和防火墙由用户负责；仓库不验证线上部署是否安全。
- 宿主 DSH 的 Agent、模型和插件行为不被本仓库控制；模型可能被远程内容提示注入，但“用户已授权 Agent 操作手机”的范围由用户设定。
- Android OEM/ROM 对无障碍、后台保活、Keystore、自启动、虚拟屏的策略无法在本机复现；系统设置与用户授权是外部状态。
- 第三方依赖（Flutter/Dart 包、Node 模块、dartssh2）与工具链二进制来源的完整性；本次未审计所有上游。
- 用户主机的文件系统权限、SSH 配置、密钥保护；若主机已被攻陷，App 的 SSH 会话和主机侧桥都不可信。
- 用户安装的是维护者签名的 release APK，未安装被改造的包，也不处于被 root 的恶意环境。
- `/mcp` 的本地调用方是否确为 DSH 自身无法从网络层证明；本机其他进程或恶意网页可能命中 loopback（见已知限制）。

## 已知限制

- 桥是单用户共享命名空间：没有按用户/设备隔离，所有持有效会话的客户端都能列出并操作在线手机；同一 `device.id` 后连接会替换前连接。**已接受**：单用户、单命名空间的产品设计。
- 手机桥路径的自动化没有逐动作人工确认；只有 App 内总开关 + 系统无障碍开关。开着桥时，被授权 Agent 可以读屏、点按、输入、写文件、发通知。**已接受**：授权粒度就是 App 总开关，调用方是用户自己的 DSH Agent。
- 自动化的长期稳定性、耗电与 OEM 兼容性未验证（见 README 与 `docs/pocket-status.md`），不能视为已完成安全验证。**未验证**。
- 真机验收状态：README 记录 2.0.2 尚未在物理设备验证；UI、无障碍、通知、后台保活等必须按 `docs/verify.md` 在真机或模拟器验证，构建、单测和文档评审不能替代。未验证的系统/ROM 行为（权限、无障碍、Keystore）按外部假设处理。**未验证**。
- 会话校验有正向缓存（默认 15s，`DSH_BRIDGE_SESSION_CACHE_MS` 可调），撤销/过期后新建连接与下载最多可能继续被接受该时长；已建立的 WebSocket 不会因撤销被主动断开，直到断开重连时才重新核验。`DSH_BRIDGE_ALLOW_NO_AUTH=1` 完全关闭认证。**已接受**：`ALLOW_NO_AUTH` 仅限本地开发（部署不得设置）；撤销后主动断开现有连接需要额外的 gateway 周期探活与重连策略，**待产品决策**。
- WebSocket `Origin` 校验不能阻止不带 `Origin` 的非浏览器客户端（能拿到会话 cookie 的本机进程/脚本本来就可直连），也不替代会话认证；未设置 `DSH_BRIDGE_PUBLIC_ORIGIN` 且反向代理改写 `Host` 时，带 `Origin` 的手机连接会被 fail closed 拒绝，需要显式配置。**已接受**：`Origin` 只用于防跨站浏览器，反向代理配置由用户负责。
- `/mcp` 无认证，loopback 对端检查无法防本机恶意进程或本机反向代理；任何能连 `127.0.0.1:3082` 的实体都可能调用 `phone_*`。**已接受**：单用户、默认只绑定 loopback 的本机设计，依赖宿主只让受信进程访问；为多用户或非受信本机进程提供独立鉴权**待产品决策**。
- `files.save` 可指定手机上的任意可读路径或 URL，`files.open` 可打开 content URI/路径；它们的约束来自桥会话和 App 沙箱，不是 `fs.*` 的授权根白名单。**待产品决策**：是否以及如何把这两个 op 收窄到用户授权根或允许目录；新增或修改这些 op 必须单独做安全评审。
- SSH 首次信任是 TOFU，首次连接可能被中间人；之后固定指纹，但主机迁移/重装需要手动重置。指纹核对依赖用户谨慎。**已接受**：用户确认指纹是当前信任锚点。
- 更新签名公钥内置在 App；发布私钥、COS/CNB 凭据和本机发布脚本的存储安全不在仓库内，泄漏可导致供应链攻击。**已接受**：自家镜像清单强制 Ed25519 签名；**待产品决策**：自定义更新 feed / 构建者自有 beta 源是否强制签名及公钥如何分发。
- 本机运行时/rootfs 可能含明文凭据（Manifest 注释已说明），`allowBackup=false`。**已接受**：设备被 root/解锁不在受保护场景内。
- 诊断/日志脱敏由规则匹配实现；未知新格式的密钥仍可能漏脱敏，新增日志字段必须走现有 redactor。**已接受**：尽力而为的启发式脱敏。
- iOS/鸿蒙宿主、Shizuku/Sui/root/ADB 的真机行为，以及桥下载路由的路径与文件范围未在本次文档审计中验证；有变更需单独评审。**未验证**（iOS/鸿蒙是否纳入发布范围**待产品决策**）。
- 宿主侧运行时桥 `/dsh-pocket/v1/*` 的鉴权复用 DSH web 上游的 Connection 与 Host/Origin 守卫（见 `docs/design/bridge-contract.md`），本仓库未独立验证；改其路由或权限需单独风险评审。**已接受**：依赖上游守卫，本仓库不重复实现。

## 更新触发条件

- 改动手机桥入口/路由（`/bridge/ws`、`/mcp`、下载）、认证/会话校验、`allowUnauthenticated`、`publicOrigin`、绑定地址或反向代理方式。
- 新增/修改 `phone_*` op、`BridgeService.CAPS`、`fake-phone`/工具表，尤其文件读写、Shell、应用启动、屏幕/剪贴板/通知等特权操作。
- 改动凭据存储（AndroidKeyStore/CredentialStore/SecretStore/prefs）、`gatewayLogin`/`gatewayCookie`、SSH 主机密钥或认证流程、诊断脱敏与日志字段。
- 改动 AndroidManifest 的权限、导出组件、Intent filter、`network_security_config`、无障碍服务、Shizuku/root/ADB/虚拟屏、更新安装流程或签名验证。
- 改动 WebView/深链/分享/文件导入，新增外部来源；改动更新清单签名、发布脚本、CI 权限或密钥处理。
- 接入新传输（不再只走 SSH/WSS）、引入新的外部服务，或把 `/mcp` 暴露到非 loopback。
