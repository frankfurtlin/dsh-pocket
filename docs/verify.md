# Verify

改完代码按改动面选择检查；“通过”必须有实际输出和证据，不是看起来应该能过。完整收尾规则见 [AGENTS.md](../AGENTS.md)，分层说明见 [docs/testing.md](testing.md)。

## 一键命令 / 脚本

```bash
# 全仓：tools/pocket + bridge + app（遇失败即停）
tools/check.sh

# 只跑受影响块
tools/check.sh app     # flutter analyze --no-pub + flutter test --no-pub
tools/check.sh pocket  # tools/pocket: python3 -m pytest tests -q
tools/check.sh bridge  # bridge-server: node --check src/*.js + node tools/smoke.mjs + node --test tools/hardening.test.mjs
```

- `tools/check.sh` 在 DSH 服务的 cgroup 内会自动用 `systemd-run` 进 5 GB scope；不要绕过它，也不要把分析/测试直接留在 3 GB cgroup 里。
- 桥服务也可直接跑 `node packages/bridge-server/tools/smoke.mjs`；真实桥与手机的连通性用 `tools/verify-bridge.sh`（可加 `--watch`）。
- **不要运行本地构建**：`flutter build`、Gradle、`tools/build-apk.sh`、`tooling/build-apk.sh` 都被禁用。APK 只由 CNB 云端构建、本机签名发布。

## 前置环境

- Flutter 3.50（Dart 3.14+）、JDK 17、Android SDK（用于签名与 JVM 测试）；Node ≥ 22；Python 3。
- 新检出先装依赖，已有依赖可跳过：`(cd app && flutter pub get)`、`(cd packages/bridge-server && npm install)`、`(cd packages/dsh_client && dart pub get)` 等。
- 本机工具链可用 `source /root/toolchain/env.sh` 启用（如文件存在）；`tools/check.sh` 会自动加载。
- 真机/模拟器 UI：需要连接 adb 的设备，或使用 GitHub Actions 的 `Android emulator UI` 手动工作流（`android-emulator.yml`）。
- 主机侧桥验证：本机或目标主机已运行 `dsh-pocket-bridge.service`（或 `node packages/bridge-server/src/index.js`），并在 DSH profile 里接好 MCP。`tools/verify-bridge.sh` 默认检查 `127.0.0.1:3082` 和 `/root/.dsh/profiles/web/cordis.patch.yml`。
- 部分测试依赖真实网络/DSH 主机（live 测试或消息页 feed）；外部依赖失败时要说明并重跑，不是静默跳过。

## 自动化检查

- App：`tools/check.sh app`。只改单个模块时可加跑对应测试，例如 `(cd app && flutter test --no-pub test/digest/digest_page_test.dart)`；在 DSH 会话里跑 flutter test 时按 [docs/testing.md](testing.md) 加 5 GB scope。
- Dart 包：`(cd packages/dsh_client && dart analyze && dart test -x live)`；`(cd packages/dsh_remote && dart analyze && dart test)`；改 `packages/dartssh2` 时加跑该包的 `dart analyze && dart test`。live 测试需要 `DSH_LIVE_URL` 或真实主机，默认排除。
- 手机桥：`tools/check.sh bridge`（语法检查 + `packages/bridge-server/tools/smoke.mjs` + `node --test packages/bridge-server/tools/hardening.test.mjs`）；需要 SDK 侧连通性时跑 `node packages/bridge-server/tools/sdk-check.mjs`。
- 服务端脚本/发布工具：`tools/check.sh pocket`。
- 宿主侧桥/运行时补丁：`node --test runtime/tests/*.test.mjs`，补丁相关再按 `docs/architecture.md` §9 跑对应 Python/guard 测试（需要相应 DSH 前缀或环境；没有就注明未跑）。
- 版本与生成物：改版本时跑 `python3 -m unittest discover -s tooling -p 'test_build_number.py'`；改文案时跑 `python3 app/tool/l10n_merge.py --check`。
- 基线：工作区可能已有未提交改动或既有失败。先记录改动前基线，只把新增失败算本次回归。不能为了让检查变绿而改松断言、跳过检查或静音。
- Android 原生 JVM 单测（`app/android/app/src/test`）不在 `tools/check.sh` 里，且本机 Gradle 被禁用；需要允许构建的环境/CI。当前没有本地一键入口，执行路径待确认。

## 浏览器 / 真机步骤（UI 改动）

- 先跑 `tools/check.sh app` 和与页面相关的 widget 测试/golden；`flutter test --no-pub` 通过不等于真机可用。
- 模拟器：手动触发 GitHub 的 `Android emulator UI` 工作流；它运行 `app/integration_test/digest_flow_test.dart`，上传 `digest.mp4`、`logcat.txt` 与 `shot-feed.png`/`shot-scrolled.png` 等证据。
- 真机（adb）：`adb devices` 能看到设备后，在 `app/` 下跑 `flutter test integration_test/digest_flow_test.dart -d <device>`。它只覆盖消息页且依赖真实 feed；网络失败要重新运行并说明。
- 其他 UI 改动：在真机/模拟器上打开受影响的页面，实际走通主路径，并覆盖相关的空态、加载态、错误态；文案改动检查中英文，布局改动检查窄屏与宽屏（约 ≥840dp）。把截图放到与现有惯例一致的 `docs/regression-<日期>/` 或交付证据中。
- 手机桥/无障碍改动：先在 App 里连接手机桥，再跑 `tools/verify-bridge.sh`；在宿主上调用 `phone_list`、`phone_ping`、`phone_info` 和受影响工具。无障碍/权限类改动必须在真机开关实际切换后验证；`phone_ui_tree` 可抽查关键控件的可读标签。参考 [docs/regression-checklist.md](regression-checklist.md)。
- 发布前真机回归：按 [docs/regression-checklist.md](regression-checklist.md) 走主链路，结果写到新的 `docs/regression-<日期>.md`。安装包必须是 CNB 构建 + 本机签名的 release。

## 需要保存的证据

- 实际执行的命令、退出码与输出摘要；跑了哪些测试文件，是否包含新增回归测试。
- 真机/模拟器型号、Android 版本、App 版本与构建号、git 状态/提交；截图或录屏路径；相关 logcat。
- 手机桥：`/healthz` 输出、`tools/verify-bridge.sh` 输出、相关连接的 `caps` 与工具调用结果。
- 失败要有原始错误与最小复现；外部依赖失败单独标记。
- 任何证据都不得包含 token、cookie、私钥、密码或用户敏感信息；截图用测试内容并脱敏。

## 无法自动验证时的替代检查

- 没有设备/模拟器：可以跑 widget 测试、golden 和静态评审，但必须写明“未做真机验证”；要给出具体手动步骤和待验证项，不能把单测/评审说成 UI 验证通过。
- 没有宿主或手机可连：可跑 `packages/bridge-server/tools/smoke.mjs`（进程内假手机）和桥单测；不能据此声称真实 WSS/Agent/无障碍链路通过。请写清未验证的范围。
- 资源不足或 cgroup 限制：优先用 `tools/check.sh` 的自动 scope；仍无法运行时说明阻塞点，不要降低内存限制或强杀其他服务。
- 消息页 integration 测试依赖外部 feed：失败先判断网络/上游，重跑仍失败按环境问题记录；不要改成假数据或删断言来变绿。
- 无法自动化的权限/系统行为（无障碍、Shizuku/Sui/root/ADB、后台保活、通知、自更新安装、耗电）：必须在真机按检查单验证；没有设备就在交付里写清未验证项与残余风险。iOS/鸿蒙当前不在本 verify 覆盖范围（待确认）。
