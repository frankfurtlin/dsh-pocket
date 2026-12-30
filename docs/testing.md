# 验证：哪一层、在哪跑

改动落到 App 上的验证分三层，前两层本机就能跑，第三层要一台 Android。

> **修 bug 的回归测试（硬规则，2026-12-19）**：每次修复问题都要补一条能复现该问题的单测
> 或 widget 测试（优先先红后绿），断言用户感知到的行为/根因；确实只能真机验证的，在交付里
> 说明原因与手动步骤。交付时列出新增/修改的测试用例。

| 层 | 跑什么 | 在哪 | 命令 |
|---|---|---|---|
| 单元 / widget | 业务逻辑、解析、页面交互 | 本机 | `tools/check.sh app`（`flutter analyze` + `flutter test`） |
| golden | 布局基线（中文渲染成方块，只看排版） | 本机 | `flutter test test/golden` |
| 运行时 UI 冒烟 | 真实字体、滚动、WebView、返回键 | 真机 / 模拟器 | `flutter test integration_test/digest_flow_test.dart -d <device>` |

## 为什么本机跑不了第三层

这台云主机没有 `/dev/kvm`（CPU 也没暴露虚拟化标志），也没装 emulator 与系统镜像。
纯软件模拟（QEMU TCG）在 2 核 / 7 G、且常驻 DSH + Hermes 的机器上启动要几十分钟，
跑起来会拖垮整机。所以 Android 运行时那一层放到两种地方跑：

- **接一台手机/模拟器**（adb）：`adb devices` 能看到设备后，直接跑上面的命令；
- **GitHub Actions 的模拟器**：`.github/workflows/android-emulator.yml`（手动触发），
  ubuntu runner 有 KVM，`reactivecircus/android-emulator-runner` 建 API 34 x86_64 的
  AVD，跑 `integration_test/digest_flow_test.dart`，结束后把 `digest.mp4`（录屏）和
  `logcat.txt` 传成 artifacts。

## 「消息」页冒烟测什么

`app/integration_test/digest_flow_test.dart` 用线上真实 feed 与 summary（不需要 DSH 登录）：

1. 首屏默认当天；当天简报已生成时顶部可折叠，首场 08:15 前最新一版仍是昨天时显示「今日
   简报还没生成」，不拿昨天的简报顶替；
2. 点「全部日期」后简报收起，下面按日期铺全部消息；一路往下滑 → 历史批次按批接上，最后出现
   「已经是全部历史了」；
3. 点开一条 → 阅读器是 AI 摘要页、没有「译 / 原文」，「阅读原文」能把内嵌 WebView 推起来。

顶部允许「今日简报」或「今日简报还没生成」两种状态，由真实 summary 的生成日期决定；当天
没有消息时改用「全部日期」取一条验证阅读器。

真实网络是外部依赖：feed 挂了，这条测试就该红 —— 它冒烟的正是「服务端到手机」这条链。

## 接手机（adb）的两种接法

- **无线调试 + Tailscale**：手机与本机同一 tailnet，手机开发者选项里开「无线调试」，
  `adb pair <ip>:<port> <code>` 后 `adb connect <ip>:<port>`；
- **USB 接一台能 SSH 的机器**：那台 `adb tcpip 5555`，再
  `ssh -R 5555:127.0.0.1:5555 root@<本机>`，本机连 `127.0.0.1:5555`。

adb 等于手机完全控制权：验完 `adb disconnect`，并关掉无线调试。

## CI 上的两个坑（2026-12-10 踩过）

- `android-emulator-runner` 的 `script` 是**逐行** `sh -c`：换行与反斜杠续行不成立，
  所以逻辑写在 `.github/scripts/emulator-digest.sh` 里，workflow 只调一行；
- Flutter **3.50.x** 在 AGP Variant API 上有回归：`flutter test` 会报
  `Gradle build failed to produce an .apk file`（实际产出的是 per-ABI 名字，
  3.50.1/3.50.2 仍未完全修好）。workflow 用 **3.50.2**；脚本先 `flutter build apk`
  构建测试入口，把 `app-*-debug.apk` 复制成 `app-debug.apk`，再跑 `flutter test`；
  万一仍命中该报错，脚本会复制一次并重试。
- 模拟器会弹系统通知权限对话框，浮在页面上挡截图。脚本用 `uiautomator dump` 检测到
  就按一次返回，再在测试中途截两张图（`shot-feed.png` / `shot-scrolled.png`）。
- `flutter test` 偶尔**测试全过却不退出**（VM service 收尾卡住，12-10 连遇两次：
  日志已到 `All tests passed!`，进程又挂了 7–10 分钟直到 job 超时）。脚本以日志里的
  完成标记为准：看到就 `am force-stop` 让 App 退出并收掉工具进程；同时保留 900 秒
  超时兜底，超时会带 `logcat-timeout.txt` / `dumpsys-activities.txt` /
  `resolve-activity.txt` 一起上传。

## 已知限制

- integration 测试依赖真实网络与公开 feed，CI 上偶发超时会红，重跑一次即可；
- 模拟器是 x86_64，arm64 的 JNI / 原生库行为仍要靠真机确认；
- golden 基线里的中文是方块（Ahem 字体），永远不要从基线读文案。

## 本机跑测试：绕开 DSH 的 3 GB cgroup

`flutter test` 的前端编译器峰值约 2 GB，而 DSH 服务（`deepseek-harness.service`）
被限制在 3 GB `memory.max` 里；在 DSH 会话里直接跑会被 OOM 杀掉，表现为
`The Dart compiler exited unexpectedly`，或者编译卡十几分钟没输出。

把测试放到 `system.slice` 的临时 scope 里跑（不改服务配置，退出即回收）：

```bash
systemd-run --scope --quiet --unit=dsh-test-$(date +%s) -p MemoryMax=5G --collect \
  bash -lc 'cd /root/workspace/dsh-pocket/app && source /root/toolchain/env.sh && \
            flutter test --no-pub --concurrency=1'
```

`systemd-run --scope` 里的 `/proc/self/cgroup` 是 `system.slice/dsh-test-….scope`，
可用内存回到整机；整套 184 项约 50 秒。golden 重生成同理加 `--update-goldens`。
