# DSH Pocket 现状（2026-11-20）

> **2026-11-22**：上游那套第三方托管服务（论坛、官方插件市场目录、分享托管、创意工坊后端、
> 更新镜像）已全部关停，代码里的端点已移除或置空。包名、仓库名、内置技能包统一改为 `dsh-pocket`。

## 现状（这一节最新；下面的历史记录按日期保留，不再逐条更新）

| 项 | 值 |
|---|---|
| 最新发布 | **2.0.7+101**（2027-01-02），36,106,511 B，arm64，`top.frankfurtlin.dshpocket`，sha256 `20fe475b41c34219552f2ba4ea931805752073e718f2c981eab913d81315f5fa`；逐版变更见 [CHANGELOG.md](../CHANGELOG.md) |
| 开发中 | **2.0.8+102**（2027-01-02，新对话「复盘最近」「给点新点子」只看最近 2 天更新的会话，最多引用 3 条；服务端雪球长帖标题改由摘要模型概括；未发版） |
| 手机桥 | 26 个 op（含无障碍 8 项），`dsh-pocket-bridge.service` 常开；`/healthz` 的 `phones` 才是真的有手机连着 |
| 排序/评估 | MMR 多样性重排（`diversity.mmr_lambda=0.65`、重复阈值 0.85、最多换 2 条）+ 离线指标：`python3 tools/pocket/digest.py --evaluate`（baseline vs MMR）、`--evaluate-history N`（回放最近 N 批） |
| 推送数据 | `tools/pocket/digest.py` **每小时跑、按内容决定发不发**（高分立即 / 攒够 3 条 / 距上次 ≥4h，其余进 pending）；同一 id / 规范化 URL 15 天内不重复；同一新闻话题（跨媒体、跨语言改写与后续讨论）再由本机模型判定，只有 high 置信度才丢、模型失败保留全部；源：AI HOT、GitHub Trending、Product Hunt、Hacker News、arXiv（配额 2）、市场报告、中国高层会议 + **配置里的 feeds（现在 32 路，2027-01-02 新增柳叶刀 / 机器人具身智能 / 雪球 / 东方财富 / 同花顺 / 黄金白银 / 工业金属 / 财联社）**；加源只改 interests.json 的 feeds；**雪球长帖标题由摘要模型概括成简体中文短标题（2-24 字，不截断照抄），失败退回 30 字短标题**；`history/` 不按天删；`archive_history.py` 每 6 小时归档 COS `pocket/digest/<secret>/`；**中国高层会议最近 14 天每场会议全收并标「重要」，权重 1.8（2026-12-30）；GitHub Trending 每日新项目（15 天状态去重后）全收并标「重要」，权重 1.6；Product Hunt 权重 1.4（2026-12-27）** |
| 摘要 / 全文提炼 | `tools/pocket/digest.py` 直连本机 `llm-gateway`（OpenAI `/v1`，模型 `deepseek-v4.1-flash`）；prompt ≤ 18000 字；**AI 摘要、摘要生成的概括式标题与 AI 全文提炼都必须简体中文**（英文原文也不例外，缓存/重试同样校验）；雪球长帖标题由摘要模型概括（2-24 字），失败退回 30 字短标题 |
| 阅读器翻译 | **没有**（1.4.0 起，2026-12-10 再次确认）：摘要与提炼已是中文，要看原文点「阅读原文」 |
| 消息页 / 阅读器 | 进入消息页自动定位第一篇未读；首屏已读时最多自动补 10 页再定位。每日简报只显示生成日期是今天的版本；首场 08:15 前最新一版仍是昨天时显示「今日简报还没生成」，不展示昨天的条目。阅读器顶栏从左到右是分享、「用摘要开新对话」、「在浏览器打开」：分享复制 AI 摘要第一段+原文链接并唤起系统分享（QQ/微信）；新对话带标题、AI 摘要（缺失用原文摘要）和原文链接进新对话输入框，不发送、不先建空会话。消息列表卡片上不再单独放分享按钮 |
| 新对话建议 | 四张建议卡按最近会话、置顶会话和当前工作区生成（不调模型、不访问外网，只向当前主机探测一次引用能力）：接着上次/盯下进度、复盘最近、回到当前工作区/回看置顶、给点新点子；复盘最近/给点新点子只看最近 48 小时更新过的会话（最多引用 3 条，无则省略），其余用看看这里/找点活干/检查 Git/写个小脚本兜底。点一下把问题填进输入框、不自动发送；历史会话写成规范 `@[标题](dsh-session:…)` 引用并解析成 chip，不支持引用的旧主机退回「标题」纯文本。可在 设置 › 界面 › 聊天建议 关闭；详见 [docs/design/new-chat-suggestions.md](design/new-chat-suggestions.md) |

> **命名约定（2026-12-27，2.0.0）**：所有产品标识、包名、签名证书、分享格式、主机桥路由与配置路径统一为 DSH Pocket；新包为 `top.frankfurtlin.dshpocket`，全新安装，不保留旧包/旧协议兼容。

> **2026-12-25**：摘要通道不再经过 DSH 主机插件 `dsh-pocket-llm`；已从 profile 卸载并删除
> `tools/pocket/llm-bridge/`，`digest.py` 直连本机 `llm-gateway`（`DSH_GATEWAY_KEY`）。
> 下面两条里的 token/cookie 与回退路径均为历史记录。

> **2026-12-15 修复**：`[summary]` 全批缺 `aiSummary`/`aiDetail`，原因是 DSH launch token 被
> `Connection` 热重载后 journal 里的旧行失效，且 `journalctl -n 2000` 被 wallstreet 日志挤掉
> token 行。现在用 `--grep 'dsh web: '` 取最近匹配，并把本机 `gw` 网关作为桥认证失败时的
> 回退；英文第二次 retry 不再放行，缓存命中也会校验中文。AI 摘要、AI 全文提炼都必须是中文。

> **2026-12-16 追查**：昨天的修复在测试/回填里有效，但 cron 仍缺摘要。原因是
> `tools/pocket/digest.py` 拼进了两份顶层定义，第一份末尾还有一个提前的
> `if __name__ == '__main__'`：直接运行脚本时用第一份（没有网关回退），import 才用
> 最后一份（有回退）。已去掉重复定义和提前入口，并加测试强制“顶层定义不重复、
> 只有一个 `__main__`”。改完必须同时验证 **脚本入口**（cron）和 **import 入口**。

排障入口：`/root/logs/pocket/digest.log` 的 `[summary]` / `[detail]` 行；线上数据在
`/srv/hermes/pocket/<secret>/`，App 走的只读入口是 `hermes.frankfurtlin.top/pocket/*`。

DSH Pocket 是独立维护的 Android 客户端与手机桥项目。
架构决策见 [merge-architecture.md](merge-architecture.md)，逐文件移植方案见 [port-map.md](port-map.md)，
源码核实记录见 [verify-notes.md](verify-notes.md)，工具链见 [toolchain.md](toolchain.md)。

## 已经做进去的东西

| 块 | 状态 | 位置 |
|---|---|---|
| 桥服务（WSS 守护、前台服务、退避重连） | 已编译进包 | `app/android/app/src/main/java/.../bridge/BridgeService.java` |
| 桥的 Flutter 通道 | 已编译进包 | `.../bridge/BridgePlugin.kt` ↔ `app/lib/bridge/bridge_channel.dart` |
| 设置页「手机桥」 | 已编译进包 | `app/lib/bridge/bridge_settings_page.dart`、`ui/settings/index/{spots,settings_pages}.dart` |
| 端点/凭据/文件/文件浏览/收件箱 | 已编译进包 | `.../bridge/{Endpoint,Settings,CredentialStore,Files,FileBrowser,Inbox}.java` |
| 网关登录换令牌 | 已编译进 debug3 包 | `BridgePlugin.gatewayLogin`（GET 登录页取 CSRF → POST 账号密码 → 存 `dsh_gateway_token`）+ 设置页「网关登录」 |
| 从网页登录态读网关令牌 | 已编译进 debug3 包 | `BridgePlugin.gatewayCookie` + 设置页「从网页登录态读取」 |
| 无障碍自动化（A11yService） | **已搬**（第二个无障碍服务 `bridge.A11yService`），22 个 op 全宣告 | `.../bridge/A11yService.java` + `res/xml/bridge_a11y_service.xml` + `values/bridge_a11y_strings.xml` |
| 无障碍双开关 | 已做 | 系统服务开关 + 设置页「允许手机桥使用无障碍」（`Settings.a11yEnabled`） |

## 早期设计取舍（历史）

- **品牌**：对外显示名统一为 **DSH Pocket**（`AppInfo.name` + `android:label`）；2.0.0 起包名独立为 `top.frankfurtlin.dshpocket`（全新安装）。
- **去掉 GitHub star 引导**：`ui/shell/home_shell.dart` 不再挂 `StarPromptHost`，「关于」页的 star 行与 `Spots.star` 索引项一并删除。
- **去掉更新检查**：不再挂 `UpdateLaunchCheck`（原来每次启动 6 秒后打 GitHub API 查上游 release），
  「关于」页的更新项与 `Spots.updateCheck/updateAuto` 索引项删除。理由：它查的是上游仓库，会引导安装原版 App。
- **去掉上游作者信息**：「关于」页的 Bilibili / X / GitHub 作者条目与该页对应 helper 删除。
- **匿名使用统计已关闭**：原来 `app.dart` 在启动时就会起 `usageStatsProvider`，release 包里
  `UsageBuild.active` 恒为 true，每天 `POST <market origin>/api/usage/v1` 上报
  「发了几条消息 / 用了几次语音 / 几次手机操作 / 几次分享 / 几次生成」。现在 `UsageBuild.active = false`、
  启动不再起控制器、设置里的开关置灰显示「关闭」。
- **插件市场**：内置市场（<market origin> 的 index.json + dshfind 目录）不再随 App 提供；
  插件页的「浏览」改为打开**你自己 DSH 上的 dsh-market**（`https://dsh.frankfurtlin.top/dsh-market`，
  可在 `lib/links/dsh_market.dart` 或 `--dart-define=DSH_MARKET_ORIGIN=…` 改）。
- **托管分享链接已移除**：`conversationLinkMakerProvider` 恒为 null，「分享」面板不再出现「链接」；
  「我的分享链接」设置页从索引中移除。
- **论坛 / 社区已移除**：功能目录里的论坛卡片、社区页的论坛入口、`dshpocket://` 论坛链接处理都删了
  （社区页本身取的是上游仓库的 community.json，也一并去掉入口）。
- **保留的功能**：分享卡与对话回放、酒馆、远程主机与中继、手机桥、无障碍、文件与相册能力。
  这些不会被砍，但其中「插件市场 / 托管分享链接 / 论坛」仍指向作者的 `<market origin>`，
  属于用到才联网的功能（不是后台上报）。

## 与早期版本的代码差异（历史）

1. `applicationId` 为 `top.frankfurtlin.dshpocket`（2.0.0 起独立包名，全新安装）。
2. 多一个前台服务 `.bridge.BridgeService` + `FOREGROUND_SERVICE_CONNECTED_DEVICE` 权限 + OkHttp 依赖。
3. 设置里多一页「手机桥」（origin / 设备名 / 令牌 / 连接开关 / 无障碍入口）。
4. 手机能力宣告 22 个 op（`ping info shares clipboard.get clipboard.set notify open files.save files.open fs.roots fs.list fs.read fs.write fs.mkdir apps.list apps.launch a11y.status a11y.tree a11y.screenshot a11y.tap a11y.swipe a11y.global`）。
   bridge-server 按 `hello.caps` 决定暴露哪些 `phone_*` 工具，所以服务端零改动。
5. 许可证整体 **AGPL-3.0**；第三方与移植部分的许可声明见通知文件。

## 构建

本地构建已彻底禁用（`tools/build-apk.sh` / `tooling/build-apk.sh` 会直接报错退出）。APK 只在 CNB
云端编译（`git push origin main` 触发 `.cnb.yml`），本机只做签名与发布：

```bash
git push origin main
python3 tools/pocket/cnb_release.py     # 等 CNB 附件 → 签名 → 发布
```

本机只需要 `/root/toolchain` 里的 Flutter / JDK / Android build-tools 来跑 `flutter analyze` /
`flutter test`、签名和校验 APK；完整流程与坑见 [`docs/build.md`](build.md)。

## 验证

```bash
tools/verify-bridge.sh          # 一次性：桥在不在、有没有手机连上、caps、MCP 接线
tools/verify-bridge.sh --watch  # 等手机连上再报
```

判定「手机上这套真能用」的链路：
1. App 里「手机桥」填 origin + 网关令牌 → 连接；
2. 服务器 `curl 127.0.0.1:3082/healthz` 的 `phones` 变成 1；
3. `journalctl -u dsh-pocket-bridge` 里 `phone connected` 的 `caps=` 有 **26** 项（含 `a11y.find`、`a11y.text`、`device.status`、`media.latest`）。旧包是 22 项 —— **caps 数是判断装没装上新包的硬指标**；
4. 任一 dsh 会话里调用 `phone_ping` / `phone_info` 拿到响应。

## 当前可安装包

公网地址（COS + EdgeOne，免登录）：

```
https://static.frankfurtlin.top/apps/pocket/apk/dsh-pocket-1.7.2-39-arm64.apk
```

| 项 | 值 |
|---|---|
| 版本 | **1.7.2（versionCode 39）** |
| 字节 | 39,235,999 |
| sha256 | `e1a8042b0afaee6463bc133085992c5f465428276f86eca8eabcc7b6335ef9d9` |
| 签名 | `CN=DSH Pocket`（2026-12-27 新轮换的发布密钥；与旧版本不同，不能覆盖安装） |
| 来源 | CNB 构建（未签名）→ 本机 `tools/pocket/cnb_fetch_sign.py` 签名 → `release.py` 发布 |

自动更新清单：`https://static.frankfurtlin.top/apps/pocket/update.json`。
构建链路见 [`docs/build.md`](build.md)。

## 连接方式只剩一种

首启与主机管理都只留「远程主机 · SSH（只连接）」这一条路：

| 位置 | 处理 |
|---|---|
| 首启「DSH 在哪里运行」 | 删掉「本机（装 Linux 运行时）」与「和角色聊天（酒馆）」两个选项，只剩远程主机 |
| 远程主机页 | 删掉 DSH Remote 账号（中继）区块、Web 控制台、RemoteWebEntry |
| 主机切换抽屉 | 删掉「这台手机」与所有中继主机，只列 SSH 主机 |
| 新建 SSH 主机 | 默认模式从「托管启动」改为「只连接」，端口 3080 —— 不会在服务器上另起一个 dsh 实例 |

底层的中继/本机代码仍在（未删），只是没有任何入口。

## 真机验证（2026-11-22，小米 24031PN0DC）

| 项 | 结果 | 依据 |
|---|---|---|
| 安装与升级（1.x 历史） | 通过 | 覆盖安装后 SharedPreferences 保留；2.0.0 起改为 `top.frankfurtlin.dshpocket` 全新包，不沿用旧数据 |
| 远程主机（SSH 只连接） | 通过 | 服务端有 publickey 登录记录，3080 上活跃 mux 连接 |
| DSH 登录令牌 | 可用 | 取自 `dsh web: http://127.0.0.1:3080/?token=<token>`；**每次 dsh 重启都会变** |
| 宠物包「水豚噜噜」 | 通过 | 设置 → 宠物里可见 |
| 文件预览 | 通过 | `workspace/test-preview/` 下 11 种文件（txt/md/csv/xlsx/json/png/jpg/pdf/3.4M 大文本/二进制/无扩展名）全部正常；2026-12-18 适配 DSH 0.2.2 `officeKit/render`（Word/PPT），旧 `officeToPdf/render` 保留回退 |

### 预览那个 bug 的结论

旧构建在 `_openFile` 里传的是 `workspaceHostPath(root, rel)`（主机绝对路径），换成本地相对路径后正常。
服务端实测两种写法都接受（连工作区外的绝对路径都放行），所以这不是服务端拒绝，而是客户端把路径拼错了。

## 尚未完成

- **手机桥暂不启用**（用户 2026-11-22 决定）。服务端 `dsh-pocket-bridge` 仍在跑，随时可开。
- 后台耗电未测：桥不用了就没有 WSS 常驻负担；若以后再开，按「客户端不 ping + SSH keepalive 45s + 服务端心跳 60s」观察。
- 2.0.0 已切换全部标识：`dshpocket://`、`.dshpocket`、`application/vnd.dshpocket+json`、`top.frankfurtlin.dshpocket`、`CN=DSH Pocket`、`/dsh-pocket/v1`、`dshPocket` 与 `$DSH_HOME/dsh-pocket/`；旧分享、旧安装与旧主机插件不再兼容。

## 默认订阅源（2026-12-15 扩充）

从 GitHub [fuxiaoai/tidings-rss](https://github.com/fuxiaoai/tidings-rss) 的 Top 200
（2026-12-02 校验）和中文 RSS 目录里挑选、并在本机实测可抓取后加入默认 feeds：
Anthropic News（RSSHub bestblogs）、Simon Willison、GitHub Blog、Cloudflare Blog、
Stripe Blog、36氪、IT之家、InfoQ 中文、爱范儿、张鑫旭、阮一峰、Krebs on Security、
腾讯玄武实验室。都在 App「设置 → 订阅源」里，可单独关闭。
`from_config_feeds` 改为并发抓取（8 线程、单路 20 秒超时），单源失败只 warn。

2026-12-30 新增内置源「中国高层会议」（不是 feeds）：抓
`johnjohnjohnjohn.com/tools/china-gov-meetings/raw`，只取最近 14 天的会议；权重 1.8
（`policy` 档）并在 `always_include`，窗口内每场会议全收并标「重要」。同样在
「设置 → 订阅源」里可单独关闭（关闭后自动移出 `always_include`）。同一场会议发布后
15 天内不重复推送；窗口上限被卡在 `STATE_KEEP_DAYS-1`（14 天），配置写大也不会在
去重状态过期后重推。

2027-01-02 再新增 12 路默认 feeds（共 32 路）：柳叶刀（The Lancet，RSS 1.0，`journal` 档 1.3）、
IEEE Spectrum Robotics、量子位机器人/具身智能标签、雪球今日话题/热帖、东方财富策略研报/券商晨报/
黄金白银/工业金属、同花顺 7×24 快讯、财联社电报；新增「机器人与具身智能」「医学与健康」
「黄金白银」「工业金属」四个方向，资源品关键词从「A 股与资源品」拆出。雪球/东方财富/同花顺/
财联社经 RSSHub `rsshub.bestblogs.dev`；单源抓取失败只 warn 返回 0 条，不影响其他源。
`_parse_feed` 新增 RSS 1.0（RDF）与命名空间解析，RSS 标题去 HTML 标签。全部只在服务端生效，
App「设置 → 订阅源」自动出现，不需要新 APK。

2027-01-02 同日调整雪球标题：两路雪球 feed 配置 `title_summary: true` + `title_max: 30`。
抓取阶段仍先用 30 字截断标题占位（打分、去重、候选日志与失败兜底），最终入选后在摘要同一次
模型调用中额外生成 2-24 字（建议 12-20 字）的简体中文概括式 `title`（自己总结，不照抄或截取
原文开头，不用省略号），校验通过后替换 `item.title` 再写入 digest / history。标题首次不合格
会重试一次，仍不合格、摘要被禁用或超出 `summary.max_items` 时退回截断短标题；普通来源提示词
与缓存键不变，摘要与正文保持不变。
