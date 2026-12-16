# AGENTS.md

给在本仓库里工作的 agent 的项目约定。只写会真实影响改动对错的规则，细节指到权威文档。

## 这是什么

DSH Pocket：Android 端 Flutter 应用 + 服务器端 Node 手机桥。App 用 SSH 连自己的
DSH 主机，并常驻一条 WSS 让 Agent 能操作这台手机。

## 布局

```
app/lib/             Flutter 界面、Riverpod 状态、l10n
app/android/         Android 宿主：BridgeService（WSS）、A11yService（无障碍）
app/assets/pets/     内置宠物包（pack.json + 平铺 PNG）
packages/bridge-server/  服务器端手机桥（MCP + 手机 WebSocket）
packages/dsh_client/     纯 Dart 客户端：HTTP/SSE、mux、会话与工作区 API
packages/dsh_remote/     远程传输
tooling/                 构建脚本
tools/                   build-apk.sh / verify-bridge.sh
```

## 命令

```bash
(cd app && flutter pub get && flutter analyze)          # 改 Dart 必跑
(cd app && flutter test integration_test -d <device>)    # 真机/模拟器 UI 冒烟（见 docs/testing.md）
(cd packages/bridge-server && node --check src/*.js)     # 改桥服务必跑
node packages/bridge-server/tools/smoke.mjs              # 桥服务冒烟（91 项）
source /root/toolchain/env.sh && tools/build-apk.sh --debug
```

## 硬规则

- **不手改生成物**：`app/build/`、`.dart_tool/`、`app/lib/l10n/gen/*`。界面文案改
  `app/lib/l10n/parts/*.arb`（中英同步）后重新生成，不要直接编辑 gen 结果。
- **只暂存明确路径**，不要 `git add .`。
- **手机桥的 caps 与实现必须一致**：`BridgeService.CAPS` 里每一条都要有一个
  `case`，服务端 `packages/bridge-server/src/tools.js` 与 `tools/fake-phone.mjs`
  同步加对应工具，否则会出现"宣告了但调用失败"。
- **宠物包**按 `docs/pets/README.md` 的硬限制来，`app/lib/pets/pet_pack_validator.dart`
  是唯一裁判；新增内置包要同时进 `app/lib/pets/pet_prefs.dart` 的 `builtInPets`
  和 `app/pubspec.yaml` 的 assets。
- **凭据与隐私**：不记录、不回显、不持久化完整的 API key / token / cookie。
- **消息里的 AI 摘要与 AI 全文提炼必须是简体中文**（用户 2026-12-15 再次强调，两个都重要）：
  无论原文是英文、日文还是中文，`aiSummary` 的 `tldr/points/why` 和 `aiDetail.sections[].h/p`
  都必须是简体中文；模型第一次返回、retry（含 `strict=false`）、缓存命中三条路径都要校验，
  英文结果不落库，不能用英文原文摘要冒充 AI 摘要。改 `tools/pocket/digest.py` 的提示词、
  校验或缓存时必须保留，并跑 `tools/pocket/tests/test_digest_summary.py`。缺 `aiSummary`
  时 App 只能回退到原文摘要——那不是 AI 摘要。`digest.py` 只能有一份顶层定义和末尾一个
  `if __name__ == '__main__'`（2026-12-16 重复定义让 cron 跑的旧副本绕过了全部修复）。
- **常驻在后台**，任何新增的定时器、心跳、轮询都要说清频率和退出条件——这是这个
  App 的耗电大头。

## 构建（2026-11-24 更新，硬规则）

- **日常构建交给 CNB（cnb.cool），不占本机**。本机 2 核 / 8 GB 且常驻
  DSH+Hermes，release 构建峰值 3.5 GB 会把整机压进 swap（40 分钟）；CNB
  Runner 是 8 核 / 16 GB，实测 30 分钟（未加缓存），加缓存后更快。
- **分工是「CNB 只编译，本机签名发布」**：签名密钥与 COS 凭据不进 CI。
  ```
  git push origin main          # 双推：GitHub + CNB，CNB 自动触发构建
  # 等 CNB 构建完（未签名 APK 作为提交附件回传）
  python3 tools/pocket/cnb_fetch_sign.py   # 下载 + 用 release 密钥签名 + 校验
  python3 tools/pocket/release.py          # 传 COS + GitHub Release + 清单
  ```
- 推送到两个远端：`git push origin main` 已经配了双 URL（GitHub SSH + CNB HTTPS，
  令牌在 `~/.git-credentials`，600）。
- **不要用 GitHub Actions 做日常构建**：GitHub runner → COS 传 66MB 卡死；
  本机 → GitHub 下载 0 B/s。
- 本地构建仍然保留（`tools/build-apk.sh --release`），用于没有网络或要调试时，
  但它不再是日常通道。
- **给用户装机的一律用 release**（2026-11-23 用户明确要求）：`tools/build-apk.sh --release ...`。debug 包只用于我自己排查，不发给用户——debug 是 JIT，UI 慢 2–5 倍，用户会当成卡顿。
- 内部调试可在本地用 debug 构建，但**不发布**。
- 发到手机一条命令：`tools/pocket/publish_local.sh [debug|release]`（传 COS 并打印
  直链 + 字节数 + sha256）。
- debug 与 release **同密钥签名**，可互相覆盖安装且保留数据；换包不用卸载。
- R8 **默认关闭**（1.0.1 开过一次，真机一启动就退）；要开必须真机验证主要路径。
- **发布只跑一条命令**：`python3 tools/pocket/release.py`（先改版本两处 + 写 CHANGELOG，再 `--release` 构建）。它校验版本一致、CHANGELOG 有段、APK 签名与版本号，然后同步 COS 包 / GitHub Release / `update.json` 三处并回验。
- CI（GitHub Actions / `.github/workflows`）仅保留作「干净机器复现构建」，不是日常通道；日常通道是 CNB。

细节、环境坑、版本号约定见 [`docs/build.md`](docs/build.md)。
真机行为（手机桥、无障碍、通知、后台保活）只有装机才能证明，桌面测试不算。

## 改代码的收尾（硬规则，2026-12-10 用户要求）

每次改完代码都不算完，必须同时做到三件事，缺一件就算没做完：

1. **跑单测**：`tools/check.sh <块>`（`app` / `pocket` / `llm` / `bridge`，或不带参数跑全部）。
   改一行也算：App 跑 `flutter analyze` + `flutter test`；`tools/pocket` 跑 pytest；
   主机插件跑 `node --test`；手机桥跑 `node --check` + 冒烟。测试挂了先修，不许跳过、
   不许把断言改松或静音来换绿。
2. **更新文档**：用户能感知的变化写进 `CHANGELOG.md` 的当前版本段；行为 / 流程变了同步
   `README*`、`docs/pocket-status.md`、`tools/pocket/README.md`。只改代码不改文档 = 没做完。
3. **对得上版本**：App 改动同时改 `app/pubspec.yaml` 与 `app/lib/state/app_info.dart` 的默认
   版本，两处必须一致（`tooling/test_build_number.py` 会检查）。

新加的能力要能说清「用户从哪里能看到」，服务端脚本要能说清「失败时退化成什么」。

## 构建只在云端（硬规则，2026-12-10 用户要求）

**禁止在本机跑 `flutter build` / `tools/build-apk.sh` / Gradle 构建。** 这台服务器只有
2 核 / 7 GB，还要常驻 DSH + Hermes；本机编译会把内存打爆（用户收到过 DSH 内存告警，
2026-12-10 排查时我在本机跑过几次 `flutter build apk` 与 Gradle，正是告警来源）。

- 编译一律走 CNB（`git push origin main` 触发 `.cnb.yml`，8 核 / 16 GB，未签名 APK
  作为提交附件回传）；
- 本机只做**签名与发布**：`python3 tools/pocket/cnb_fetch_sign.py`（下载附件 +
  apksigner）→ `python3 tools/pocket/release.py`（COS / GitHub Release / 清单）；
- 需要验证代码时用 `flutter analyze` + `flutter test`（Dart 单测，内存友好），
  真机验证走 GitHub Actions 的模拟器 workflow，都不在本机编译；
- 如果确实要在本机临时构建（断网等），必须先征得用户同意，并显式说明会占多少内存。

## 重活不许留在 DSH 的 cgroup 里（2026-12-11）

`deepseek-harness.service` 的 `memory.max` 是 **3 GB**，而 `flutter analyze` / `flutter test`
的编译峰值约 2 GB。在 DSH 会话里直接跑，顶到 2.7 GB 时 `dsh-chrome-guard` 会「自救」
杀掉最大的子进程（就是编译器），同时给用户发 QQ 内存告警 —— 2026-12-10/11 连续几次
告警都是这么来的，**不是本机 Android 构建**。

- 本机跑 `flutter analyze` / `flutter test` / 任何大编译，一律加 scope：
  `systemd-run --scope --quiet --unit=dsh-xxx-$(date +%s) -p MemoryMax=5G --collect bash -lc '…'`
- `tools/check.sh` 已经会自己重进 scope（检测 `/proc/self/cgroup`），直接用即可；
- Android 包一律 CNB 云端编（见上一节），本机只签名发布。
