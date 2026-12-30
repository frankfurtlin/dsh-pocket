# AGENTS.md

给在本仓库里工作的 agent 的项目约定。只写会真实影响改动对错的规则，细节指到权威文档。

## 这是什么

DSH Pocket：Android 端 Flutter 应用 + 服务器端 Node 手机桥。App 用 SSH 连自己的 DSH 主机，并常驻一条 WSS 让 Agent 能操作这台手机。

## 先读

- 术语：[GLOSSARY.md](GLOSSARY.md)
- 产品：[docs/PRODUCT.md](docs/PRODUCT.md)
- 设计：[docs/DESIGN.md](docs/DESIGN.md)
- 安全：[SECURITY.md](SECURITY.md)、[docs/security/threat-model.md](docs/security/threat-model.md)
- 验证：[docs/verify.md](docs/verify.md)
- 代码地图与专题：[docs/architecture.md](docs/architecture.md)、[docs/testing.md](docs/testing.md)、[docs/regression-checklist.md](docs/regression-checklist.md)、[docs/release.md](docs/release.md)

## 布局

```
app/lib/             Flutter 界面、Riverpod 状态、l10n
app/android/         Android 宿主：BridgeService（WSS）、A11yService（无障碍）
app/assets/pets/     内置宠物包（pack.json + 平铺 PNG）
packages/bridge-server/  服务器端手机桥（MCP + 手机 WebSocket）
packages/dsh_client/     纯 Dart 客户端：HTTP/SSE、mux、会话与工作区 API
packages/dsh_remote/     远程传输
tooling/                 构建编号、真机与平台工具（本地 APK 构建脚本已禁用）
tools/                   check.sh / verify-bridge.sh / pocket（本地 build-apk.sh 已禁用）
```

## 命令

```bash
(cd app && flutter pub get && flutter analyze)          # 改 Dart 必跑
(cd app && flutter test integration_test -d <device>)    # 真机/模拟器 UI 冒烟（见 docs/testing.md）
(cd packages/bridge-server && node --check src/*.js)     # 改桥服务必跑
node packages/bridge-server/tools/smoke.mjs              # 桥服务冒烟（91 项）
(cd packages/bridge-server && node --test tools/hardening.test.mjs)  # 桥 Origin/会话缓存回归
(cd tools/pocket && python3 -m pytest tests -q)          # 改服务端脚本/发布工具必跑
# APK 只在 CNB 云端编：代码 push 触发构建后，自动运行 python3 tools/pocket/cnb_release.py 签名并发布
```

## 硬规则

- **不手改生成物**：`app/build/`、`.dart_tool/`、`app/lib/l10n/gen/*`。界面文案改 `app/lib/l10n/parts/*.arb`（中英同步）后重新生成，不要直接编辑 gen 结果。
- **产品标识统一 DSH Pocket**（2.0.0 起独立标识，2026-12-27）：产品名、包名、主机桥和分享格式统一用 DSH Pocket 命名：Android `applicationId`/namespace `top.frankfurtlin.dshpocket`，发布证书 `CN=DSH Pocket`（GitHub CI 为 `CN=DSH Pocket CI`），`dshpocket://` / `.dshpocket` / `application/vnd.dshpocket+json`，主机桥 `/dsh-pocket/v1`、`dsh-pocket.*`、`dshPocket` 清单字段、`dsh-pocket-bridge`、`$DSH_HOME/dsh-pocket/`。2.0.0 是全新安装，不保留旧包/旧协议/旧分享兼容。许可证、NOTICE 与第三方声明里的上游版权/许可正文依法保留，不能删除或改名。详见 `docs/architecture.md`。
- **只暂存明确路径**，不要 `git add .`。
- **改功能必须全仓同步文档、规则和用户文案**（用户 2026-12-18 定的规矩）：每次改完功能，先在仓库里搜相关词，按 `README*.md`、`docs/`、`AGENTS.md`、`CHANGELOG.md`、`tools/pocket/README.md`、`app/lib/l10n/parts/*.arb` 与帮助页的顺序，把行为、入口、按钮、频率、标签规则和限制条件的描述一起改掉。只改代码不改文档不算完成；找不到对应文档就在合适位置补一节。交付时列出同步了哪些文档（以及确认无关的文档）。
- **修 bug 必须补回归单测**（用户 2026-12-19 定的规矩）：每次修复问题都要在测试里留下一条能复现该问题的用例（优先先写失败测试再修），覆盖用户感知到的行为/根因，不许只测内部实现或靠放宽断言变绿。确实无法单测（只能真机/外部环境）的，必须在交付里说明原因和手动验证步骤，不能不写。交付时列出新增或修改的测试文件与用例。
- **手机桥的 caps 与实现必须一致**：`BridgeService.CAPS` 里每一条都要有一个 `case`，服务端 `packages/bridge-server/src/tools.js` 与 `packages/bridge-server/tools/fake-phone.mjs` 同步加对应工具，否则会出现"宣告了但调用失败"。
- **宠物包**按 `docs/pets/README.md` 的硬限制来，`app/lib/pets/pet_pack_validator.dart` 是唯一裁判；新增内置包要同时进 `app/lib/pets/pet_prefs.dart` 的 `builtInPets` 和 `app/pubspec.yaml` 的 assets。
- **凭据与隐私**：不记录、不回显、不持久化完整的 API key / token / cookie。
- **消息里的 AI 摘要与 AI 全文提炼必须是简体中文**（用户 2026-12-15 再次强调，两个都重要）：无论原文是英文、日文还是中文，`aiSummary` 的 `tldr/points/why` 和 `aiDetail.sections[].h/p` 都必须是简体中文；模型第一次返回、retry（含 `strict=false`）、缓存命中三条路径都要校验，英文结果不落库，不能用英文原文摘要冒充 AI 摘要。改 `tools/pocket/digest.py` 的提示词、校验或缓存时必须保留，并跑 `tools/pocket/tests/test_digest_summary.py`。缺 `aiSummary` 时 App 只能回退到原文摘要——那不是 AI 摘要。`digest.py` 只能有一份顶层定义和末尾一个 `if __name__ == '__main__'`（2026-12-16 重复定义让 cron 跑的旧副本绕过了全部修复）。
- **常驻在后台**，任何新增的定时器、心跳、轮询都要说清频率和退出条件——这是这个 App 的耗电大头。

## 构建与发布（2026-12-30 更新，硬规则）

- **本地构建彻底禁用**：禁止在本机跑 `flutter build`、`tools/build-apk.sh`、`tooling/build-apk.sh` 或 Gradle 构建。两个 `build-apk.sh` 现在只打印拒绝信息并以非零码退出；`tools/pocket/publish_local.sh` 已删除；**没有“离线/调试时临时构建”的例外**。
- 这台服务器只有 2 核 / 8 GB 且常驻 DSH+Hermes，本机编译会把内存打爆（2026-12-10 收到过 DSH 内存告警）。**编译只走 CNB（cnb.cool）**：`git push origin main` 双推 GitHub + CNB，CNB 用 8 核 / 16 GB 构建 release，未签名 APK 作为提交附件回传；签名密钥与 COS 凭据不进 CI。
- **本机只做签名与发布**：`python3 tools/pocket/cnb_release.py` 一条命令 = 等 CNB 附件 → 下载 → release 密钥签名（`cnb_fetch_sign.py`）→ 发布（`release.py` 传 COS / GitHub Release / 清单）。也可分步跑 `cnb_fetch_sign.py` → `release.py`；`release.py` 只接受签名后的 `dist/app-arm64-release.apk` 或 `--apk`，拒绝 `app/build/` 里的本地包。
- **提交推送代码后自动发版（2026-12-30 用户要求）**：只要本次 `git push origin main` 触发了 CNB 构建（`app/**`、`packages/**`、`docker/**`、`.cnb.yml`、`.cnb/**` 有变动），推送后要**继续等待该提交的 CNB 构建完成，再自动运行 `python3 tools/pocket/cnb_release.py` 完成签名与发布，不用等用户再次提示**。构建失败或超时（默认最多等 45 分钟）才停下并报告；纯文档 / `tools/` 提交不触发构建，不发版。这条规则只去掉发版前的二次确认，不改变“只在用户要求时才 commit / push”的约定。
- 推送到两个远端：`git push origin main` 已配置双 URL（GitHub SSH + CNB HTTPS，令牌在 `~/.git-credentials`，600）。
- **不要用 GitHub Actions 做日常构建**（GitHub runner → COS 传 66MB 卡死）；它只保留作干净机器复现与模拟器冒烟。
- **给用户装机的一律用 release**（2026-11-23 用户明确要求），包来自 CNB 构建 + 本机签名；debug 包只用于排查、不发给用户——debug 是 JIT，UI 慢 2–5 倍，用户会当成卡顿。
- debug 与 release **同密钥签名**，可互相覆盖安装且保留数据；换包不用卸载。R8 **默认关闭**（1.0.1 开过一次，真机一启动就退）；要开必须真机验证主要路径。
- 需要验证代码时只允许 `flutter analyze` / `flutter test` / `tools/check.sh`（不是构建），真机验证走 GitHub Actions 的模拟器 workflow。验证生成的 `app/build/`、`.dart_tool/` 缓存可以直接删。

细节、环境坑、版本号约定见 [`docs/build.md`](docs/build.md)。
真机行为（手机桥、无障碍、通知、后台保活）只有装机才能证明，桌面测试不算。

## 改代码的收尾（硬规则，2026-12-10 用户要求）

每次改完代码都不算完，必须同时做到三件事，缺一件就算没做完：

1. **跑单测**：`tools/check.sh <块>`（`app` / `pocket` / `bridge`，或不带参数跑全部）。改一行也算：App 跑 `flutter analyze` + `flutter test`；`tools/pocket` 跑 pytest；手机桥跑 `node --check` + 冒烟。测试挂了先修，不许跳过、不许把断言改松或静音来换绿。
2. **更新文档**：用户能感知的变化写进 `CHANGELOG.md` 的当前版本段；行为 / 流程变了同步 `README*`、`docs/pocket-status.md`、`tools/pocket/README.md`。只改代码不改文档 = 没做完。
3. **对得上版本**：App 改动同时改 `app/pubspec.yaml` 与 `app/lib/state/app_info.dart` 的默认版本，两处必须一致（`tooling/test_build_number.py` 会检查）。

新加的能力要能说清「用户从哪里能看到」，服务端脚本要能说清「失败时退化成什么」。

## 重活不许留在 DSH 的 cgroup 里（2026-12-11）

`deepseek-harness.service` 的 `memory.max` 是 **3 GB**，而 `flutter analyze` / `flutter test` 的编译峰值约 2 GB。在 DSH 会话里直接跑，顶到 2.7 GB 时 `dsh-chrome-guard` 会「自救」杀掉最大的子进程（就是编译器），同时给用户发 QQ 内存告警 —— 2026-12-10/11 连续几次告警都是这么来的，**不是本机 Android 构建**。

- 本机跑 `flutter analyze` / `flutter test` / 任何大编译，一律加 scope：`systemd-run --scope --quiet --unit=dsh-xxx-$(date +%s) -p MemoryMax=5G --collect bash -lc '…'`
- `tools/check.sh` 已经会自己重进 scope（检测 `/proc/self/cgroup`），直接用即可；
- Android 包一律 CNB 云端编（见「构建与发布」），本机只签名发布。
