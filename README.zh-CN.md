<div align="center">

<img src="app/android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png" width="120" alt="DSH Pocket" />

# DSH Pocket

**把 DeepSeek Harness 装进口袋的 Android 客户端：SSH 连上你自己的主机，在手机原生界面里聊，顺便把手机变成 Agent 的一双手。**

An Android client for DeepSeek Harness. Connect to your own host over SSH, chat in a native app, and let the agent drive the phone itself.

[![License](https://img.shields.io/badge/license-AGPL--3.0-blue)](LICENSE)
[![Version](https://img.shields.io/badge/version-2.0.8-orange)](app/pubspec.yaml)
[![Platform](https://img.shields.io/badge/platform-Android-3ddc84)](https://developer.android.com)
[![Flutter](https://img.shields.io/badge/Flutter-3.50-02569b)](https://flutter.dev)
[![Status](https://img.shields.io/badge/status-in%20development-yellow)](#状态)

[English](README.md) · **简体中文** · [构建说明](docs/build.md) · [实现状态](docs/pocket-status.md)

</div>

![架构](docs/architecture.svg)

## 这是什么

DeepSeek Harness（下称 DSH）跑在你自己的服务器上，平时通过浏览器访问。DSH Pocket 把
「在手机浏览器里凑合」换成原生 App：对话、会话、工作区文件都在原生界面里操作；同时多出
一条反向通道——DSH 里的 Agent 能操作这台手机。

它不做模型推理，也不托管任何数据：所有请求都发往**你自己的**主机。

## 功能

- **网页登录**：填网址 + dsh-passwords 网关的账号密码就能连，和浏览器同一个入口（最省事）。
- **远程主机**：填 SSH 地址即可连上服务器上的 `dsh web`（只连接模式，不在服务器上另起实例）。
  密码或私钥登录，主机密钥指纹校验（TOFU）。
- **原生对话**：Flutter 原生界面、流式输出、Markdown 与代码块渲染、会话列表与切换。新对话页的四张建议卡会结合最近会话、置顶会话和当前工作区在本地生成（「复盘最近」「给点新点子」只看最近 2 天更新过的会话）；点一下把对应历史会话的引用和问题填进输入框，不自动发送。对话页从右边缘左滑打开这个会话的简版信息栏：标题与用量后直接列出六张「当前对话」卡片（对话详情、产出的文件、文件、终端、后台任务、技能），点一张就打开这个对话对应的功能并先收起侧栏；没有顶部「信息 / 插件」切换、工作区/模型/主机行、分组标题和底部快捷按钮。
- **主导航**：手机底部三个 tab（对话 / 消息 / 设置）；消息和设置两个 tab 的内容从状态栏下直接开始，不预留顶部空行。左侧对话抽屉不再重复显示底部的主机、全部功能、消息、设置四个入口；宽屏（≥840dp）的常驻侧边栏保留这排入口作为没有底部 tab 时的一级导航。
- **会话与历史**：列表平时靠主机事件增量更新；拉出手机左侧的会话抽屉会触发一次节流刷新（20 秒内不重复全量读取），刚新增的对话无须等待下一次全量刷新。打开会话时，如果 50 条首屏窗口还没有到上一次我发的问题，会自动向前补历史（最多 10 页）；列表仍从最新消息处开始，补回的历史在上方可滚动查看。
- **自动化与插件**：自动化任务和插件管理都在「设置 → 能力」：前者管理定时 / 周期任务及运行记录，后者管理主机已安装插件和插件市场；「全部功能」不再重复这两张卡片。
- **工作区文件**：浏览、搜索、预览文本 / 图片 / PDF / 表格 / Excel；Word / PPT 由主机转成 PDF 后预览（DSH ≥ 0.2.2 的 officeKit），产物可直接保存或分享。
- **手机桥**：App 常驻一条已认证 WSS 到 `bridge-server`，Agent 由此获得 `phone_*` 工具——
  读写手机文件、剪贴板、通知、启动应用，以及无障碍自动化（读屏、控件树、点击、滑动、截屏）。
- **兴趣推送**：服务端每小时按兴趣方向生成一批（AI 中文摘要 + 全文提炼 + 延伸阅读），
  App 后台拉取。X/Twitter 链接会下钻正文、同作者串推和引用帖；知乎热榜补问题说明、回答数
  和热度；知乎日报取正文，不再只拿一个 URL 或壳页。每天 08:15 / 18:15 再各生成一份每日简报
  （最近 24 小时里选 8 条）；只有 P0 突发会弹通知。App 大约每 30 分钟在后台检查一次，通知
  可能晚于生成时间。中国高层会议权重最高（1.8）：最近两周的每场高层会议都进消息并标为
  「重要」，点开后直达该场会议的档案，同一场会议只推一次；GitHub Trending 次之：每天 15 天去重后的新热榜项目
  全部进消息，并标为「重要」；最近推送过的同一项目不重复推。同一篇文章或同一事件被多家媒体
  改写、翻译后也只推一次。Product Hunt 的权重也调高。订阅源覆盖柳叶刀、机器人/具身智能、
  雪球、东方财富、同花顺、黄金白银与工业金属等方向；雪球这类把整段正文当标题的长帖，推送标题
  由摘要模型概括成简体中文短标题，不再截断原文当标题。开关和订阅源都在
  「设置 → 兴趣推送」。
- **消息流**：「消息」页默认展示当天消息。最上面是可折叠的每日简报（点标题或箭头展开/收起；
  简报条目全部已读时自动收起，手动展开后同一版不会被立刻收回）。简报只把生成日期是今天的
  版本当作今日简报；每天首场 08:15 之前，最新一版还是昨天时显示「今日简报还没生成」，
  不会拿昨天的简报顶替。进入页面会自动定位到页面顺序里的第一篇未读消息（展开的简报优先，
  其次是时间线），首屏外的会滚到屏幕上部；如果已加载的第一页都读过，会继续向后补页（最多
  10 页）直到找到未读；下面按日期分组显示当天全部消息。
- **消息操作与搜索**：搜索按钮在日期选择器同一行的最右边且等高；点日期立即查询并收起日期
  面板，不用再点确认；切换日期时简报自动收起；点「全部日期」可看全部历史。点进卡片会打开
  阅读器并标为已读；在卡片上向左滑会像 QQ 一样从右侧露出操作按钮，未读时点「已读」、已读时
  点「取消已读」，不点按钮不会改状态；按「今天看完了」会把当前简报和它之后的新 P0 标已读，
  几秒内可撤销，不动其它历史。阅读器顶栏最左侧有分享按钮：点击后复制 AI 摘要第一段，换行
  接原文链接，再唤起系统分享面板（QQ、微信等已安装的应用会出现在选择器里）；消息列表卡片
  上不再单独放分享按钮。点开卡片看完整摘要和全文提炼，卡片带未读小圆点。服务端保留
  全部批次（归档到 COS），不再有单独的「推送历史」页。点每日简报通知也先到这份简报，而不是
  完整时间流。
- **阅读器不给翻译**：AI 摘要与全文提炼都由主机直接用中文写（英文原文也一样），
  要读原文就点「阅读原文」，不再有「译 / 原文」那套入口。
- **带摘要开新对话**：阅读器顶栏从左到右是分享、「用摘要开新对话」和「在浏览器打开」；点
  「用摘要开新对话」会回到对话页的新对话，把这条的标题、AI 摘要（没有时用原文摘要）和
  原文链接放进输入框，不会发送，也不会先建一个空会话。
- **诊断与一键诊断**：设置 → 诊断可查看连接、性能与资源账本（含采样间隔、帧数与图片缓存）并导出脱敏诊断包；「一键诊断」会把脱敏诊断快照连同本次启动的性能、资源账本填入新对话输入框，不自动发送，网页模式下不显示。
- **宠物**：内置宠物包（水豚噜噜等），随会话状态联动，可导入自己的宠物包。
- **主题与图标**：「雾蓝玻璃」视觉体系、明暗双主题；图标固定为宠物噜噜（不提供换图标）。
- **双语界面**：中文 / English，跟随系统或手动切换。

## 安装

直接装 APK（自建分发，腾讯云 COS + EdgeOne）：

```
https://static.frankfurtlin.top/apps/pocket/apk/dsh-pocket-2.0.8-102-arm64.apk
```

链接里的版本号随发版变化：最新以 [Releases](https://github.com/frankfurtlin/dsh-pocket/releases/latest)
为准，App 内「检查更新」读的也是同一份清单（`https://static.frankfurtlin.top/apps/pocket/update.json`）。

- 平台：Android 8.0+（`minSdk 26`），arm64
- 包名：`top.frankfurtlin.dshpocket`
- **2.0.x 是全新包**：与 1.x 并存安装；配好新包后再卸载旧版。不导入旧版应用数据，主机、登录态和权限需要重新配置
- 最省事：装完后到「设置 → 远程主机 → 网页登录 → 添加」，填网址、账号、密码；
- 或者「设置 → 远程主机 → 添加 SSH 主机」填地址、端口、用户名与凭据；
  **DSH 登录令牌**填 `dsh web` 启动链接里的 `?token=` 值

从源码构建见 [`docs/build.md`](docs/build.md)：APK 只在 CNB 云端编译；本机只做签名与发布（本地构建已禁用）。

## 服务器侧

手机桥要跑 `packages/bridge-server`：

```bash
cd packages/bridge-server
npm install
DSH_BRIDGE_PUBLIC_ORIGIN=https://dsh.example.com node src/index.js
# MCP 端点   http://127.0.0.1:3082/mcp
# 手机 WSS    http://127.0.0.1:3082/bridge/ws  ← 经反向代理对外
curl -s 127.0.0.1:3082/healthz   # {"ok":true,"service":"dsh-pocket-bridge",...}
```

它只监听回环，公网只暴露 `/bridge/ws`，`/mcp` 有回环断言。手机 WebSocket 升级校验 `Origin`：
设置 `DSH_BRIDGE_PUBLIC_ORIGIN` 时精确匹配，未设置时仍拒绝与请求 `Host` 不同源的浏览器请求。细节见
[`packages/bridge-server/README.md`](packages/bridge-server/README.md)。

## 项目结构

```
app/                     Flutter 客户端（lib/ 界面与状态，android/ 宿主：桥服务与无障碍）
app/assets/skills/       随包分发的技能包，安装到用户主机的 DSH
packages/bridge-server/  服务器端手机桥（MCP + 手机 WebSocket）
packages/dsh_client/     纯 Dart 客户端：HTTP/SSE、mux、会话与工作区 API
packages/dsh_remote/     远程传输
runtime/                 跑在宿主 DSH 里的插件（原生插件协议）
tools/                   check.sh / verify-bridge.sh / pocket（验证、摘要与发布）
docs/                    构建、架构、设计与运维文档
```

## 文档

| 文档 | 内容 |
|---|---|
| [`docs/build.md`](docs/build.md) | **怎么构建**：CNB 云端编译（本地构建已禁用）、本机签名与发布、版本号、R8 复盘、坑清单 |
| [`docs/testing.md`](docs/testing.md) | **怎么验证**：本机单测 / golden、真机与 CI 模拟器的 integration 冒烟 |
| [`docs/pocket-status.md`](docs/pocket-status.md) | 当前实现状态与真机验证记录 |
| [`docs/architecture.md`](docs/architecture.md) | 架构与数据流 |
| [`docs/pets/README.md`](docs/pets/README.md) | 宠物包格式与硬限制 |
| [`AGENTS.md`](AGENTS.md) | 在本仓库里工作的约定 |

## 状态

开发中，自用为主。

- **已真机验证（1.x 版本）**：安装与覆盖升级、SSH 远程主机、登录令牌、11 种文件预览、宠物包、
  兴趣推送、自动更新；2.0.x 已通过自动测试与 CNB 构建，2.0.8 尚无真机验证记录
- **尚未验证**：手机桥长连的功耗、无障碍自动化的长期稳定性

## 许可

[AGPL-3.0](LICENSE)。依法必须保留的版权、上游与第三方许可声明见
[NOTICE.md](NOTICE.md) 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

派生作品必须延续 AGPL-3.0。随包分发的第三方素材（宠物、字体、图标）各有其授权，
不在本项目授权范围内。
