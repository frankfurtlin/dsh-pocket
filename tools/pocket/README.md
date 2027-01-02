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
| 推送摘要 / 全文提炼 | `tools/pocket/digest.py`（直连 `llm-gateway`） | 本机 cron + `llm-gateway.service` | App 不直连；由 `digest.py` 在生成时调用 `127.0.0.1:4010/v1` |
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
- `quotas.always_include` 目前是 `["GitHub Trending", "中国高层会议"]`：state 15 天去重后的每个新项目
  都进本批，不占 `max_items` 名额；同事件合并、跨批 simhash、相关性清零、pending 截断
  和多样性换条都不丢它，GitHub 条目之间也不互相合并。所有 GitHub 条目固定 `tier=P1`
  （App 的「重要」），优先进入每日简报，而且不占其它源每天两条普通 P1 名额。
- 同一个 `always_include` 判定集中在 `always_include_sources()`；改配置即可换源，别在
  调用方再写一份 GitHub Trending 源名（App 热榜标签例外，仍按 GitHub 源/id 固定显示）。
- 15 天规则不变：同一个 GitHub 项目 id 在 `state.json` 里就跳过，不因每天热榜再次出现
  而重复推送。Product Hunt 只提权重，仍走普通配额/去重。
- 改这些配置或去重逻辑后跑 `python3 -m pytest tools/pocket/tests -q`，其中
  `test_digest_trending.py` 覆盖权重、全收、跨批去重、P1 和关闭 GitHub 时移除
  `always_include`；`--dry-run` 可看当轮实际入选表（不写 state/digest）。
- 混合语言的小 simhash 修复：像 `（今日 +N stars）` 这类少量中文后缀不再盖掉英文正文的
  token（只有中文 2-gram 很少时才改用英文词；真实中文正文仍只按中文 2-gram）。

## 中国高层会议来源（2026-12-30）

- 内置源「中国高层会议」抓取 `https://johnjohnjohnjohn.com/tools/china-gov-meetings/raw`
  的内联数据（`const MEETINGS = [...]`，标准 JSON 数组）；这是该页外部唯一可用的
  数据形态，不重算、不改写原文，只做字段映射。
- 只取最近 `interests.json` 的 `gov_meetings_window_days`（默认 14）天的会议：页面是
  2012–2026 的全量台账（当前 149 场），不截窗口的话首次运行会把一百多场旧会一次推出来。
  窗口按 `endDate`（没有则 `date`）判断；页面若在 14 天后才补录一场旧会议，该场不会补推。
  **窗口上限被代码卡在 `STATE_KEEP_DAYS - 1`（当前 14 天）**：`state.json` 只记 15 天，
  窗口再长就会在状态过期后把同一场会议重推一次；配置写大也只按 14 天算并 warn 一行。
- 一场会议一条消息：`title` 是会议名，`summary` 在合计不超过 `SUMMARY_LIMIT`（280 字）
  时以该场的「变化/首提」（`shift`，前缀“变化：”）开头，再接官方通稿口径的「说了什么」
  （`said`）；合计超了就直接用 `said`——不为了塞进变化把长句截掉大半；`url` 带
  `#m=<会议 id>`，打开页面直接弹到该场会议的档案（页面 `readHash` 认这个片段），App
  「在浏览器打开」也走这个链接。
- 权重：`source_kinds["中国高层会议"] = "policy"`，`source_weights.policy = 1.8`
  （全站最高，GitHub Trending 1.6 次之）；同时在 `quotas.always_include` 里，窗口内
  每个候选都进本批并固定 `tier=P1`，不占 `max_items` 名额。不能把它从
  `always_include` 拿掉：同一页面的 URL 只差 `#` 片段，`canonical_url()` 会去掉片段，
  普通 URL/同事件去重会把多场会议并成一条。
- 不重复推送：每场会议的候选 `id` 用页面自带的会议 id（`m20261224_mof` 这类，也就是
  页面深链的键；已核对过的两次快照 142→149 场只新增、没有改名），发布后写进
  `state.json`，15 天内 `pick_fresh` 直接跳过；窗口 ≤ 14 天保证它在窗口里时一定还没过
  状态期。同一页面里重复的记录（同 id，或同日 + 同机制 + 去括号后的同名）只留第一条。
  `always_include` 只豁免 URL/同事件合并这些跨源去重，**不豁免** state 的 id 去重
  （`pick_fresh` 对所有源生效）。
- 失败退化：页面抓取失败或页面里没有可解析的 `MEETINGS` 只 warn 并返回 0 条，不影响
  其他源；在 App「设置 → 订阅源」关闭它时，`apply_source_overrides` 会同时把它从
  `always_include` 里移除。日更由现有 cron 每小时 17 分触发，没有新增定时器。
- 测试：`python3 tools/pocket/tests/test_digest_china_gov_meetings.py`（解析/窗口与
  上限/深链/权重/全收/关闭源/页内重复/发布后不再入选/状态过期不复活）；
  `test_digest_trending.py` 的 always_include 断言同步。

## 默认订阅源新增（2027-01-02）

- `interests.json` 的 `feeds` 从 20 路扩到 32 路，全部自动出现在 App「设置 → 订阅源」的内置
  来源列表里，可单独开关（保存在该密钥的 `sources.json`，下一轮生效）：
  - 柳叶刀（The Lancet，RSS 1.0/RDF）：`thelancet.com/rssfeed/lancet_current.xml`，`journal` 档 1.3。
  - 机器人 / 具身智能：IEEE Spectrum Robotics、量子位机器人/具身智能标签（量子位多路按前缀合并计数）。
  - 雪球：今日话题、热帖（`social` 档 0.8，两路按前缀合并计数；这两路把整段正文塞进
    title，配置 `title_summary: true` + `title_max: 30`：抓取时先用 `shorten_title`
    压出一个不超过 30 字的兜底标题（优先句末，其次逗号/空格，截断补「…」）用于打分和
    候选日志；最终入选后在摘要同一次模型调用里额外生成 2-24 字的概括式 `title`（建议 12-20 字，简体中文，
    自己总结、不照抄或截取原文开头、不用省略号）替换推送标题，摘要与正文仍用完整
    `description`）。
  - 东方财富：策略研报、券商晨报（`research` 档 1.1）与黄金白银/工业金属搜索（RSSHub）；
    这几路不按东方财富前缀合并计数，避免研报挤掉黄金/工业金属。
  - 同花顺 7×24 快讯、财联社电报：走现有方向词过滤，不把整屏地缘快讯全收进来。
- 新方向：机器人与具身智能、医学与健康、黄金白银、工业金属；原「A 股与资源品」保留 A 股/宏观
  关键词，资源品关键词拆到两个新方向，并新增开户/荐股/加群/扫码负向词。
- `_parse_feed` 支持 Atom、RSS 2.0 与 RSS 1.0/RDF（按本地名找 item，日期认 `pubDate`/`dc:date`），
  RSS 标题去 HTML 标签但不插空格（避免 `<b>黄金</b>、白银` 变成「黄金 、白银」）；
  `log_server._test_feed` 同步接受 RSS 1.0。
- 除柳叶刀直连外，雪球/东方财富/同花顺/财联社走 RSSHub 公共实例 `rsshub.bestblogs.dev`；
  抓取失败只 warn 并返回 0 条，不影响其他源。2027-01-02 已在本机实测 12 路均可抓取/解析，
  `digest.py --dry-run` 新源均能进入候选与入选。
- 测试：`tools/pocket/tests/test_digest_new_sources.py`（RSS 1.0 解析、标题清洗、配置/方向/
  分档、关闭源）与 `test_sources_api.py`（RSS 1.0 自检接受）。

## 去重：同 URL 与同一新闻话题（2026-12-28）

- URL 层：`canonical_url()` 去掉跟踪参数、片段、`www.`、默认端口和尾斜杠；每轮先把候选
  与最近 15 天 `history/` 的 URL 比对（不管 id / 来源前缀），同 URL 的只留先推的那条。
  `always_include` 的源（当前是 GitHub Trending）不参与跨源 URL 归并。选中条目里再按
  规范化 URL 做一次同批去重，保留 rank 最高的一条。
- 话题层：`semantic_dedup` 块控制。只拿**最终选中**的条目，用标题 + 摘要的词集与最近
  `window_hours`（默认 72h）的已推送条目做预筛，每条候选最多附 2 条旧闻 + 2 条同批候选给
  模型；模型复用 `summary.model`，只接受 `confidence=high` 且 `same_as` 确实在 compare 里的
  结果。同一事件的跨媒体改写、跨语言转述、讨论/删帖等后续反应算同一话题；独立新事实
  不算。模型调用、解析或校验失败时**保留全部条目**，不影响发布。
- 同时命中旧闻和同批候选时，图连通分量里有旧闻就整组丢掉；否则同批只留最靠前的一条。
  被丢掉的 id 以当前时间写进 `state.json`，下一轮不再重复判定；每轮最多补位 3 次，避免
  丢一条后批量变小或为同一条反复调模型。
- 失败时的退化：URL 去重、词集去重和跨批 simhash 仍在；语义层 `enabled=false` 或模型不可用
  只回到旧的去重能力，不阻止发布。`--dry-run` 跳过语义模型调用。
- 回归测试：`python3 tools/pocket/tests/test_digest_semantic_dedup.py`；完整服务端闸门是
  `python3 -m pytest tools/pocket/tests -q`。配置改 `interests.json` 的 `semantic_dedup`。

## 摘要语言硬要求（2026-12-15 用户口径，两个都重要）

- 消息里的 **AI 摘要**（`aiSummary` 的 `tldr/points/why`）和 **AI 全文提炼**
  （`aiDetail.sections[].h/p`）都必须是**简体中文**，不管原文是英语、日语还是中文；
  只有模型名、产品名、数据集名、版本号等专有名词可以保留原文。
- `title_summary: true` 的来源（当前是两路雪球）由同一份摘要回答带一个 `title`，也必须是
  简体中文且 2-24 字（建议 12-20 字）；第一次校验不合格会带修复指令重试，重试仍不合格则保留抓取时的截断
  标题兜底，不丢摘要。普通来源的提示词不要求 `title`，缓存键也保持不变。
- 提示词要求中文不够，`digest.py` 必须在第一次返回、重试（`strict=false` 也不放松）、
  缓存命中三条路径都校验语言（标题同样校验中文）；英文结果不落库。App 没有 `aiSummary`
  时退回的是原文摘要，不能拿它当 AI 摘要。
- 改 `summary-v3` 提示词 / 校验 / 缓存时同步跑 `tools/pocket/tests/test_digest_summary.py`；
  该测试会检查顶层定义不重复、只有一个 `__main__`（cron 跑脚本，测试 import，必须是同一份）。
- 模型通道：`digest.py` 直连本机 `llm-gateway`（OpenAI 兼容 `/v1`，默认
  `http://127.0.0.1:4010/v1`）；key 从 `DSH_GATEWAY_KEY` 环境变量或
  `~/.dsh/.credentials.yaml` 的 refs 读取，不经过 DSH 会话。模型 id 与
  `interests.json` 的 `summary.model` 一致（当前 `deepseek-v4.1-flash`）。

## 模型通道（直连 llm-gateway）

摘要与全文提炼由 `digest.py` 直接调用本机 `llm-gateway`（OpenAI 兼容 `/v1`）。
网关只负责账号选择与一次模型调用，提示词、JSON 解析、字数预算与缓存都在
`digest.py`；2026-12-25 起不再经过 DSH 主机插件 `dsh-pocket-llm`。

- 入口：`POST http://127.0.0.1:4010/v1/chat/completions`（可用 `POCKET_DSH_GATEWAY_URL` 覆盖）。
- 鉴权：`DSH_GATEWAY_KEY`，先看环境变量，再看 `~/.dsh/.credentials.yaml` 的 refs。
- 模型：`interests.json` 的 `summary.model`（当前 `deepseek-v4.1-flash`）；换型号只改这一处，
  并确认 llm-gateway 的账号支持该模型。
- 单条 prompt 在发送前会被压到 `SUMMARY_INPUT_MAX`（18000 字）；输出上限
  `SUMMARY_MAX_OUTPUT_TOKENS`（12000）必须把思考型模型的 reasoning 算进去。
- 失败退化：缺 `DSH_GATEWAY_KEY` / 网关不可达时，本轮只 warn 跳过摘要与全文提炼，
  条目继续缺 `aiSummary` / `aiDetail`，App 回退到 `title` / 原文摘要；不影响整批推送。
  单条模型调用失败也只影响该条。

## 注意

- 摘要（`aiSummary`）与全文提炼（`aiDetail`）**一律输出简体中文**（提示词写死
  `SUMMARY_LANGUAGE = '简体中文'`；解析层还有一道 `is_chinese` 硬校验，整句英文会
  判不合格并重试一次；英文原文也一样）。App 端因此不提供翻译，要看原文点「阅读原文」。

## 推送历史与归档（2026-12-10）

- `history/<id>.json` **不再按 30 天删**：App 的消息页往下滑就是全部历史。
  `HISTORY_MAX_BATCHES` 只是防呆（20000 批 ≈ 13 年）。
- `archive_history.py` 每 6 小时把 `digest.json` 与 `history/*.json` 传到 COS
  `pocket/digest/<secret>/`，按本地记录的字节数跳过没变的文件；本地一份都不删，
  App 始终读本地。
- 已经发出去的批次缺 `aiSummary` / `aiDetail` 时，用 `python3 backfill_summary.py`
  回填（`--dry-run` 先看，`--limit N` 试水）：它只补模型字段，回填缺摘要的
  `title_summary` 来源时也会把截断标题换成概括式标题，不动条目与排序。
- 链接下钻规则升级后（例如新增 X / 知乎解析），用 `python3 backfill_summary.py --refresh-links`
  重写当前批次的 X/知乎条目；加 `--history N` 连同最近 N 批历史。抓不到正文时不清空旧摘要。

## 每日简报（`summary.json`）

- `daily_summary.py` 每天 08:15 / 18:15 从最近 24 小时选出 top 8，写 `pocket/<secret>/summary.json`。
- App 消息页默认展示当天消息，最上面是可折叠的这份简报；简报和加载不会自动把其它消息标已读。
- App 只在 `summary.json` 的生成日期（`at`，设备本地日期）是今天时展示每日简报；每天首场
  08:15 前最新一版还是昨天时，消息页显示「今日简报还没生成」，不把昨天的条目放在顶部。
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
