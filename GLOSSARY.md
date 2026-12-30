# GLOSSARY

DSH Pocket 的领域语言：在手机上使用自己的 DSH 主机，并让宿主 Agent 操作这台手机。

## 术语

| 术语 | 定义 | 不要叫成 |
|---|---|---|
| DSH Pocket | 本项目的产品名：Android 端 Flutter App + 服务器端手机桥与主机桥，2.0.0 起使用独立标识 `top.frankfurtlin.dshpocket`。 | DSH Mobile、DSH 手机版 |
| 本机引擎 | 在手机本机运行的 DSH 引擎（Android 经 PRoot 跑 Ubuntu + Node）；Android 侧状态事实源是 Kotlin `RuntimeController`。 | 本地服务器、内置服务器 |
| 远程主机 | 用户自己运行 DSH 的主机；App 经 SSH 或中继连接它，与「本机引擎」相对。 | 云端主机、托管主机 |
| 远程主机接入模式 | attach-only 只连接已运行的 `dsh web`（默认）；managed 经 SSH 在用户主机上启动 `dsh web`。 | 自动模式、代理模式 |
| 手机桥 | 宿主上的独立 Node 服务 `packages/bridge-server`：`/mcp` 给宿主 Agent 调 `phone_*`，`/bridge/ws` 供手机主动出站连接。 | 主机桥、手机代理、ADB 桥 |
| 主机桥 | 跑在宿主 DSH 进程内的 Cordis 插件（`/dsh-pocket/v1/*`），给 App 提供能力协商、原生插件协议、会话删除等。 | 手机桥、bridge-server、设备桥 |
| `phone_*` 工具 | 宿主 Agent 经手机桥 `/mcp` 调用的手机能力工具（`phone_list`、`phone_tap` 等），由在线手机的 `BridgeService` 执行。 | 手机 API、ADB 指令 |
| 能力清单（CAPS） | `BridgeService.CAPS` 宣告的手机桥能力集合；每项必须在 `BridgeService` 有执行分支，并与服务端 `tools.js`、`fake-phone.mjs` 对齐。 | 权限列表、功能开关 |
| SafetyGate | Android 本地手机操控路径在原生层的最终审批门，按用户开关与策略决定动作能否执行。 | 权限弹窗、确认对话框 |
| 兴趣推送（digest） | 服务端按兴趣方向定时生成的中文资讯（AI 摘要 + 全文提炼 + 延伸阅读）与每日简报，在 App「消息」页展示。 | RSS 阅读器、新闻抓取 |
| 宠物包 | 内置或用户导入的宠物资源包（`pack.json` + 平铺 PNG），由 `pet_pack_validator.dart` 唯一裁决，随会话状态联动。 | 主题皮肤、桌宠模组 |
| 分享码 | 把插件或 DSH 配置做成 `dshpocket://` 链接或 `.dshpocket` 文件来分享、导入的机制。 | 备份文件、安装包 |

## 维护规则

- 代码、文档、提交、对话用同一个词；出现新术语当场补。
- 定义变了就改这里，不留两套说法。
- 只收本项目特有的词；通用词不收。
