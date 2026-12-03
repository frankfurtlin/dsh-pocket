# server — DSH Pocket 依赖的服务端能力

App 连的是**你自己的 DSH 主机**（`dsh.frankfurtlin.top`，DSH 本体，不在本仓库）。
这里放的是「DSH 之外、但 App 离不开」的那几块，全部由本机 systemd / cron / Caddy 承载：

| 能力 | 位置 | 跑在哪 | App 侧入口 |
|---|---|---|---|
| 手机桥（HTTP + WebSocket） | `packages/bridge-server/` | `dsh-pocket-bridge.service` | `dsh.frankfurtlin.top/bridge/ws` |
| 兴趣推送生成 | `tools/pocket/digest.py`（cron `17 */6 * * *`） | 本机 cron | `hermes.frankfurtlin.top/pocket/<secret>/digest.json` + `history/` |
| 推送摘要 / 全文提炼 | `tools/pocket/llm-bridge/`（DSH 主机插件，通用模型桥） | 你的 DSH profile（`cordis.patch.yml` 里 link 一行） | App 不直连；由 `digest.py` 在生成时调用 |
| 更新分发 | `tools/pocket/{release.py,publish_*.py,manifest_sign.py}` | 手动执行 | `static.frankfurtlin.top/apps/pocket/apk/…` + `update.json` |
| 日志接收 | `tools/pocket/log_server.py` + `upload_logs.py` | `pocket-log.service` | App 崩溃/诊断日志上报 |

## llm-bridge（DSH 主机插件）

把 DSH 已经配置好的模型路由借给本机脚本用：一次调用进、一段文本出，不建会话、不带历史。
摘要的提示词与结果解析全部在 `digest.py`，所以改提示词/字数上限不需要重启 DSH。

装法：

```yaml
# ~/.dsh/profiles/<profile>/cordis.patch.yml
- id: pocket-llm
  name: dsh-pocket-llm           # link 到本目录
  config:
    provider: gw                 # 走 llm-pi-ai
    model: deepseek-v4.1-flash
```

接口：`pocketLlm/info`、`pocketLlm/complete`（`{system, messages, maxOutputTokens?}`）。
桥的宿主代码改动才需要重启 DSH；摘要风格改 `digest.py` 的 `build_summary_system_prompt`。

## 注意

- 这份插件是**生产依赖**：它挂了，推送的摘要与全文提炼就退化回原文摘要。
- 模型 id 会变（`qwen3.8-flash` 就下过线）：换型号要改这里 two places——profile 的 `model` 与
  `tools/pocket/interests.json` 的 `summary.model`，两边不一致时 `digest.py` 会 warn。
