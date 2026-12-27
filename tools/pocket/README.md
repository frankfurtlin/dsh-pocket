# server — DSH Pocket 依赖的服务端能力

App 连的是**你自己的 DSH 主机**（`dsh.frankfurtlin.top`，DSH 本体，不在本仓库）。
这里放的是「DSH 之外、但 App 离不开」的那几块，全部由本机 systemd / cron / Caddy 承载：

| 能力 | 位置 | 跑在哪 | App 侧入口 |
|---|---|---|---|
| 手机桥（HTTP + WebSocket） | `packages/bridge-server/` | `dsh-pocket-bridge.service` | `dsh.frankfurtlin.top/bridge/ws` |
| 兴趣推送生成 | `tools/pocket/digest.py`（cron 每小时 17 分） | 本机 cron | `hermes.frankfurtlin.top/pocket/<secret>/digest.json` + `history/` |
| 消息时间线 / 搜索 | `tools/pocket/log_server.py` | `pocket-log.service` | `/pocket/<secret>/timeline`（游标分页 20 条；可加 `date=YYYY-MM-DD` 选一天）、`/pocket/<secret>/search` |
| 推送历史归档 | `tools/pocket/archive_history.py`（cron `27 */6 * * *`） | 本机 cron | 无（备份到 COS `pocket/digest/<secret>/`，App 读本地那份） |
| 每日简报 | `tools/pocket/daily_summary.py`（cron 08:15 / 18:15） | 本机 cron | `summary.json`；App 消息页默认当天，简报置顶且可折叠，下面按日期显示当天全部消息 |
| 推送摘要 / 全文提炼 | `tools/pocket/llm-bridge/`（DSH 主机插件，通用模型桥） | 你的 DSH profile（`cordis.patch.yml` 里 link 一行） | App 不直连；由 `digest.py` 在生成时调用 |
| 更新分发 | `tools/pocket/{cnb_release.py,cnb_fetch_sign.py,release.py,manifest_sign.py}` | 手动执行（APK 只由 CNB 云端编译） | `static.frankfurtlin.top/apps/pocket/apk/…` + `update.json` |
| 日志接收 | `tools/pocket/log_server.py` + `upload_logs.py` | `pocket-log.service` | App 崩溃/诊断日志上报 |

## 构建与发布（2026-12-17）

- 本地 Android 构建已彻底禁用：`tools/build-apk.sh` / `tooling/build-apk.sh` 会直接报错退出；
  `publish_local.sh` 已删除。
- APK 只在 CNB 云端编译：`git push origin main` 触发 `.cnb.yml`，未签名包作为提交附件回传。
- 本机只做签名与发布：`python3 tools/pocket/cnb_release.py` 一条命令（等附件 → 下载 → 用
  release 密钥签名 → 发布）；也可以分步 `cnb_fetch_sign.py` → `release.py`。
- `release.py` 只接受 `dist/app-arm64-release.apk`（或 `--apk` 指定的已签名包），拒绝 `app/build/`
  里的本地构建产物。
- 完整流程与坑见 [`docs/build.md`](../../docs/build.md)。

## 推送选材与权重（2026-12-27）

- GitHub Trending 是重点源：`interests.json` 的 `source_kinds` 映射到 `trending`
  （源质量倍数 1.6，高于 official 1.4）；Product Hunt 映射到 `producthunt`（1.4），
  两者都不再按 `media` 的 1.0 计。
- `quotas.always_include` 目前是 `["GitHub Trending"]`：state 15 天去重后的每个新项目
  都进本批，不占 `max_items` 名额；同事件合并和跨批 simhash 不丢它，GitHub 条目之间
  也不互相合并。所有 GitHub 条目固定 `tier=P1`（App 的「重要」），优先进入每日简报。
- 15 天规则不变：同一个 GitHub 项目 id 在 `state.json` 里就跳过，不因每天热榜再次出现
  而重复推送。Product Hunt 只提权重，仍走普通配额/去重。
- 改这些配置或去重逻辑后跑 `python3 -m pytest tools/pocket/tests -q`，其中
  `test_digest_trending.py` 覆盖权重、全收、跨批去重、P1 和关闭 GitHub 时移除
  `always_include`；`--dry-run` 可看当轮实际入选表（不写 state/digest）。
- 混合语言的小 simhash 修复：像 `（今日 +N stars）` 这类少量中文后缀不再盖掉英文正文的
  token（只有中文 2-gram 很少时才改用英文词；真实中文正文仍只按中文 2-gram）。

## 摘要语言硬要求（2026-12-15 用户口径，两个都重要）

- 消息里的 **AI 摘要**（`aiSummary` 的 `tldr/points/why`）和 **AI 全文提炼**
  （`aiDetail.sections[].h/p`）都必须是**简体中文**，不管原文是英语、日语还是中文；
  只有模型名、产品名、数据集名、版本号等专有名词可以保留原文。
- 提示词要求中文不够，`digest.py` 必须在第一次返回、重试（`strict=false` 也不放松）、
  缓存命中三条路径都校验语言；英文结果不落库。App 没有 `aiSummary` 时退回的是原文摘要，
  不能拿它当 AI 摘要。
- 改 `summary-v3` 提示词 / 校验 / 缓存时同步跑 `tools/pocket/tests/test_digest_summary.py`；
  该测试会检查顶层定义不重复、只有一个 `__main__`（cron 跑脚本，测试 import，必须是同一份）。
- 模型通道：DSH 桥从 journal 的 `dsh web:` 行取 launch token（必须 `--grep` 过滤，不能只
  `tail 2000` 行——wallstreet 日志会把启动行挤掉）；`Connection` 热重载后旧 token 会 401，
  因此 `generate_summaries` 在桥认证失败时回退到本机 `gw` 网关（`DSH_GATEWAY_KEY`）。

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
- 链接下钻规则升级后（例如新增 X / 知乎解析），用 `python3 backfill_summary.py --refresh-links`
  重写当前批次的 X/知乎条目；加 `--history N` 连同最近 N 批历史。抓不到正文时不清空旧摘要。
- 改了桥的代码（`llm-bridge/lib/*.js`）之后**先热重载**：用 DSH 的 `plugin_manager`
  把 `include:pocket-llm` 停用再启用（2026-12-10 实测即时加载新代码，不重启、令牌不变）；
  热重载不生效再跑 `tools/pocket/repair_summaries.sh`（等空闲 → 重启 → 回填；重启会换
  `dsh web` 令牌，SSH 主机要重填一次）。

## 每日简报（`summary.json`）

- `daily_summary.py` 每天 08:15 / 18:15 从最近 24 小时选出 top 8，写 `pocket/<secret>/summary.json`。
- App 消息页默认展示当天消息，最上面是可折叠的这份简报；简报和加载不会自动把其它消息标已读。
- 简报条目除了标题/摘要，还带 `feedAt`、`tags`、`rank`、`aiSummary`、`aiDetail`、`related`，
  这样从简报点进去仍是完整阅读器。改字段或筛选时同步 `tools/pocket/tests/test_daily_summary.py`
  和 App 的 `DigestSummary` 解析。
- 原始批次条目没有 `feedAt`；`daily_summary.py` 合并时从来源批次的 `generatedAt`（或历史文件名）
  补上，和 `/timeline` 的口径一致。
- 生成失败或为空时，App 自动退回原来的时间线（仍可搜索、分页），不会空页。

## 时间线按日期筛选

- `/timeline?date=YYYY-MM-DD` 只返回该日期（Asia/Shanghai 切日）的批次，仍按游标每页 20 条。
- 不带 `date` 时行为不变；游标只对同一筛选条件有效。
- 消息页默认只查当天；切换到某一天或「全部日期」时才带或不带 `date` 参数。每日简报在顶部可折叠，
  切换日期时自动收起。
- 与 `digest.py` 的 `fetch_article`：X/Twitter 链接走 fxtwitter（失败退回 vxtwitter）下钻正文、
  同作者串推、引用帖、媒体说明和互动数据；知乎热榜问题走 `api.zhihu.com/topstory/hot-lists`
  补问题说明、回答数和热度；知乎日报走 `news-at.zhihu.com/api/4/news/<id>` 取正文。解析失败
  静默回退摘要。知乎回答正文匿名接口返回 403（需要登录），当前只带回答数，不伪造登录态。
