# server — DSH Pocket 依赖的服务端能力

App 连的是**你自己的 DSH 主机**（`dsh.frankfurtlin.top`，DSH 本体，不在本仓库）。
这里放的是「DSH 之外、但 App 离不开」的那几块，全部由本机 systemd / cron / Caddy 承载：

| 能力 | 位置 | 跑在哪 | App 侧入口 |
|---|---|---|---|
| 手机桥（HTTP + WebSocket） | `packages/bridge-server/` | `dsh-pocket-bridge.service` | `dsh.frankfurtlin.top/bridge/ws` |
| 兴趣推送生成 | `tools/pocket/digest.py`（cron `17 */6 * * *`） | 本机 cron | `hermes.frankfurtlin.top/pocket/<secret>/digest.json` + `history/` |
| 推送历史归档 | `tools/pocket/archive_history.py`（cron `27 */6 * * *`） | 本机 cron | 无（备份到 COS `pocket/digest/<secret>/`，App 读本地那份） |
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
- 摘要（`aiSummary`）与全文提炼（`aiDetail`）**一律输出简体中文**（提示词写死
  `SUMMARY_LANGUAGE = '简体中文'`；解析层还有一道 `is_chinese` 硬校验，整句英文会
  判不合格并重试一次；英文原文也一样）。App 端因此不提供翻译，要看原文点「阅读原文」。
- 模型 id 会变（`qwen3.8-flash` 就下过线）：换型号要改这里 two places——profile 的 `model` 与
  `tools/pocket/interests.json` 的 `summary.model`，两边不一致时 `digest.py` 会 warn。
- **思考型模型会先开 reasoning 块**（`deepseek-v4.1-flash` 就是）：桥只忽略 reasoning，
  tool-call 仍然报 `pocket-llm/non-text-output`。2026-12-04 那次把 reasoning 当成非文本，
  导致几乎每条摘要失败，改这里之前先跑 `npm test`。
- 桥的 `maxChars` 默认 20000：`digest.py` 会在发请求前把一条 prompt 压到
  `SUMMARY_INPUT_MAX`（18000），超长会是 `pocket-llm/too-long`。

## 推送历史与归档（2026-12-10）

- `history/<id>.json` **不再按 30 天删**：App 的消息页往下滑就是全部历史。
  `HISTORY_MAX_BATCHES` 只是防呆（20000 批 ≈ 13 年）。
- `archive_history.py` 每 6 小时把 `digest.json` 与 `history/*.json` 传到 COS
  `pocket/digest/<secret>/`，按本地记录的字节数跳过没变的文件；本地一份都不删，
  App 始终读本地。
- 已经发出去的批次缺 `aiSummary` / `aiDetail` 时，用 `python3 backfill_summary.py`
  回填（`--dry-run` 先看，`--limit N` 试水）：它只补模型字段，不动条目与排序。
- 改了桥的代码（`llm-bridge/lib/*.js`）之后**先热重载**：用 DSH 的 `plugin_manager`
  把 `include:pocket-llm` 停用再启用（2026-12-10 实测即时加载新代码，不重启、令牌不变）；
  热重载不生效再跑 `tools/pocket/repair_summaries.sh`（等空闲 → 重启 → 回填；重启会换
  `dsh web` 令牌，SSH 主机要重填一次）。
