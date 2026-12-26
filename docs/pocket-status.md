# fusion 现状（2026-11-20）

> **2026-11-22**：上游那套第三方托管服务（论坛、官方插件市场目录、分享托管、创意工坊后端、
> 更新镜像）已全部关停，代码里的端点已移除或置空。包名、仓库名、内置技能包统一改为 `dsh-pocket`。

## 2026-12-10 现状（这一节最新；下面的历史记录按日期保留，不再逐条更新）

| 项 | 值 |
|---|---|
| 最新发布 | **1.7.54+91**（2026-12-26），36,069,647 B，arm64，`top.frankfurtlin.dshfusion` |
| 开发中 | **1.7.55+92**（2026-12-27）：修复重连换 client 后新鲜快照仍跳过重读、会话列表卡在「更新中」；来源失效后重新读列表；诊断加 `session_list_stale` / `drawer_readonly`；新增回归测试；待 CNB 构建发布。已发布：1.7.54+91（修复抽屉重读被新 build 取代后会话列表卡在「更新中」；被取代的刷新立即收尾，reload 等首读后重取；新增回归测试）；1.7.53+90 已发布（会话抽屉每次划开强制重读会话列表；打开会话自动补历史到上一句用户提问，修复大快照旧半段未补）；1.7.52+89 已发布（进入消息页自动定位到页面顺序里的第一篇未读消息（不在首屏才滚动；每页一次））；1.7.51+88 已发布（消息和设置 tab 去掉顶部预留空行；会话页签实现整理（ConversationTabs）；GitHub Actions 改用 CNB 同款 Gradle 镜像并重试依赖网络失败（修复 1.7.50 tag 的 Maven Central 429））；1.7.50+87 已发布（会话右侧栏精简为默认信息——去掉顶部 信息/插件 切换、工作区/模型/主机、当前对话标题、底部插件/设置按钮，只保留六张当前对话卡片；清理侧栏专用代码与 5 条文案键。消息页每日简报全部已读自动收起；搜索按钮移到日期选择器同一行最右且等高）；1.7.49+86 已发布（手机拉出的会话抽屉隐藏底部四个入口（主机/全部功能/消息/设置），宽屏常驻侧栏保留；清理 3 条旧文案键）；1.7.48+85 已发布（自动化任务与插件入口从全部功能移到设置 › 能力；全部功能移除自动化分组与插件卡片）；1.7.47+84 已发布（对话右侧「信息」在主机行下面新增十张「当前对话」功能卡片（复用全部功能，点开先收侧栏并作用于该对话））；1.7.46+83 已发布（APK 低风险清理，37,401,274 → 36,065,551 B（-1,335,723 B）；R8 仍关闭）；1.7.45+82 已发布（恢复点进去已读；左滑改 QQ 式「已读 / 取消已读」按钮，点按钮才触发，支持取消已读）；1.7.44+81 已发布（兴趣推送备注缩短；消息卡片改为最右侧左滑标已读、轻触只打开阅读器）；1.7.43+80 已发布（消息页默认当天、简报可折叠、点日期即查询；消息/设置页无左滑快捷侧栏；X/知乎链接下钻；知乎回答正文匿名接口 403 未接入）；1.7.42+79 已发布；1.7.41+78 已发布；1.7.40+77 已发布；1.7.39+76 已发布；1.7.38+75 已发布；1.7.37 关闭 Impeller 的残影排查版；1.7.36 待机残影第二次修复未解决；1.7.35 待机残影首次修复未解决；1.7.34 消息页重进不闪旧缓存；1.7.33 新对话进侧边栏；1.7.32 DSH 0.2.2 `officeKit` 预览；1.7.31 消息页按日期+搜索+分页；1.7.30 订阅源管理；1.7.29 推送降噪/知乎；推送降噪（P0+每日摘要）/知乎源；1.7.28 缓存优先/离线队列；消息页缓存优先/离线队列；1.7.27 品牌清理；品牌清理；1.7.26 水豚像素化；水豚按原图像素化；1.7.25 眼睛细节；水豚像素画细节；1.7.24 像素画重绘；水豚像素画重绘；1.7.23 帮助页；帮助页改版（发版同步更新）；1.7.22 隐私页空白；修复隐私页空白；1.7.21 推送文案；推送文案改每小时；1.7.20 进页面自动拉新；进消息页自动拉新；1.7.19 已读持久化；已读持久化加固；1.7.18 阅读回执；阅读回执 → 来源/方向点击率；1.7.17 兴趣推送点按即已读；兴趣推送点按即已读；1.7.16 新对话首条消息一次发出；新对话首条消息一次发出；1.7.15 通知图标 DeepSeek 蓝、输入条跟键盘连续让位；通知图标改 DeepSeek 蓝、输入框跟键盘连续让位；1.7.14 岛通知去掉 ProgressStyle 大卡片；1.7.13 键盘不再让 tab 栏弹出/消失；键盘不再让 tab 栏弹出/消失；1.7.12 收起键盘不再改变输入框布局；1.7.11 岛卡补 Dark 变体颜色；岛卡补 Dark 变体颜色；1.7.10 修复附件选完不进输入框、键盘开着时发送键要按两次；修复附件选完不进输入框、键盘开着时发送键要按两次；1.7.9 岛标题色（HyperOS 卡片不读模板，待定）；1.7.7 material_ui 迁移 + analyze 归零；1.7.6 兴趣推送已读/未读 + 批次日期分界；1.7.5 修复装完桌面无图标；1.7.4 噜噜图标、去掉换图标与网页版按钮；1.7.3 消息页一条流、历史全留 + COS 归档、中文摘要修复 |
| 手机桥 | 26 个 op（含无障碍 8 项），`dsh-pocket-bridge.service` 常开；`/healthz` 的 `phones` 才是真的有手机连着 |
| 排序/评估 | MMR 多样性重排（`diversity.mmr_lambda=0.65`、重复阈值 0.85、最多换 2 条）+ 离线指标：`python3 tools/pocket/digest.py --evaluate`（baseline vs MMR）、`--evaluate-history N`（回放最近 N 批） |
| 推送数据 | `tools/pocket/digest.py` **每小时跑、按内容决定发不发**（高分立即 / 攒够 3 条 / 距上次 ≥4h，其余进 pending）；同一 id 15 天内不重复；源：AI HOT、GitHub Trending、Product Hunt、Hacker News、arXiv（配额 2）、市场报告 + **配置里的 feeds（现在 6 路：TechCrunch AI / MIT Tech Review / Ars Technica / OpenAI News / 量子位 / 少数派）**；加源只改 interests.json 的 feeds；`history/` 不按天删；`archive_history.py` 每 6 小时归档 COS `pocket/digest/<secret>/` |
| 摘要 / 全文提炼 | 主机插件 `tools/pocket/llm-bridge/`（`pocketLlm`，gw / deepseek-v4.1-flash）；reasoning 块忽略，prompt ≤ 18000 字；**AI 摘要与 AI 全文提炼都必须简体中文**（英文原文也不例外，缓存/重试同样校验）；桥 token 取不到/401 时回退本机 gw 网关 |
| 阅读器翻译 | **没有**（1.4.0 起，2026-12-10 再次确认）：摘要与提炼已是中文，要看原文点「阅读原文」 |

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

把 dsh-Go（Flutter 原生客户端）与 dsh-mobile（作者自己的 Capacitor 套壳）合成的工作仓库。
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

## 与原版 dsh-Go 的差异（身份与联网）

- **改名**：显示名 `DSH Fusion`（`AppInfo.name` + `android:label`），version `1.0.0`，包名 `top.frankfurtlin.dshfusion`。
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
- **论坛 / 社区已移除**：功能目录里的论坛卡片、社区页的论坛入口、`dshgo://` 论坛链接处理都删了
  （社区页本身取的是上游仓库的 community.json，也一并去掉入口）。
- **保留的功能**：分享卡与对话回放、酒馆、远程主机与中继、手机桥、无障碍、文件与相册能力。
  这些不会被砍，但其中「插件市场 / 托管分享链接 / 论坛」仍指向作者的 `<market origin>`，
  属于用到才联网的功能（不是后台上报）。

## 和原版 dsh-Go 的代码差异

1. `applicationId` 改为 `top.frankfurtlin.dshfusion` —— 与原版共存，互不覆盖。
2. 多一个前台服务 `.bridge.BridgeService` + `FOREGROUND_SERVICE_CONNECTED_DEVICE` 权限 + OkHttp 依赖。
3. 设置里多一页「手机桥」（origin / 设备名 / 令牌 / 连接开关 / 无障碍入口）。
4. 手机能力宣告 22 个 op（`ping info shares clipboard.get clipboard.set notify open files.save files.open fs.roots fs.list fs.read fs.write fs.mkdir apps.list apps.launch a11y.status a11y.tree a11y.screenshot a11y.tap a11y.swipe a11y.global`）。
   bridge-server 按 `hello.caps` 决定暴露哪些 `phone_*` 工具，所以服务端零改动。
5. 许可证整体 **AGPL-3.0**（dsh-Go 的许可），移植自 dsh-mobile 的部分原为 MIT。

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
| 签名 | `CN=DSH Fusion`（与历史版本同密钥，可覆盖升级） |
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
| 安装与升级 | 通过 | 覆盖安装后 SharedPreferences 保留；无障碍需重开（namespace 由 `io.github.ccch1mneyyy.dsh_app` 改为 `top.frankfurtlin.dshfusion`，组件完整名变了） |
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
- `dshgo` 这个 URL scheme 与 `.dshgo` 分享文件扩展名仍是旧名（改会破坏已有分享链接与文件，需要单独决策）。

## 默认订阅源（2026-12-15 扩充）

从 GitHub [fuxiaoai/tidings-rss](https://github.com/fuxiaoai/tidings-rss) 的 Top 200
（2026-12-02 校验）和中文 RSS 目录里挑选、并在本机实测可抓取后加入默认 feeds：
Anthropic News（RSSHub bestblogs）、Simon Willison、GitHub Blog、Cloudflare Blog、
Stripe Blog、36氪、IT之家、InfoQ 中文、爱范儿、张鑫旭、阮一峰、Krebs on Security、
腾讯玄武实验室。都在 App「设置 → 订阅源」里，可单独关闭。
`from_config_feeds` 改为并发抓取（每轮 20 路约 6 秒），单源失败只 warn。
