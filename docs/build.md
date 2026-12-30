# 怎么构建（含踩过的坑）

> 2026-12-30 更新。**这是构建的唯一权威文档**；与其它文档冲突时以本文为准。
> **本地 Android 构建已彻底禁用**：编译只在 CNB 云端，本机只做签名、校验与发布。

## 0. 硬规则

1. **禁止本机构建**：不要在本机跑 `flutter build`、`tools/build-apk.sh`、`tooling/build-apk.sh` 或
   Gradle 构建。两个 `build-apk.sh` 现在只打印拒绝信息并以非零码退出（无论传什么参数）；
   `tools/pocket/publish_local.sh` 已删除；**没有“离线/调试时临时构建”的例外**。
   这台服务器只有 2 核 / 7–8 GB 且常驻 DSH + Hermes，release 构建峰值 3.5 GB，会把整机压进
   swap、拖垮宿主。
2. **编译只走 CNB**（cnb.cool，`.cnb.yml`）：`git push origin main` 同时推 GitHub + CNB，CNB 在
   8 核 / 16 GB Runner 上构建 release，**未签名 APK 作为提交附件回传**。签名密钥与 COS 凭据不进 CI。
3. **本机只做签名与发布**：`tools/pocket/cnb_fetch_sign.py` 下载附件并用 release 密钥签名（产物
   `dist/app-arm64-release.apk`），`tools/pocket/release.py` 发布到 COS / GitHub Release / `update.json`；
   一条命令版是 `tools/pocket/cnb_release.py`。
4. **给用户装机一律 release**（2026-11-23 用户要求）；debug 只用于排查、不发布。
   **R8 默认关闭**，要开必须先在真机跑通四条主路径（见 §5）。

## 1. 本机保留什么

本机工具链不参与 Android 编译，只保留 `flutter analyze` / `flutter test`、`apksigner` / `aapt2`
和发布脚本需要的 JDK：

| 组件 | 路径 |
|---|---|
| Flutter | `/root/toolchain/flutter`（3.50.0 / Dart 3.14.0）——只跑 analyze/test |
| JDK | `/root/toolchain/jdk` |
| Android SDK | `/root/toolchain/android`（build-tools 用于签名与验包，不用来编译） |
| 发布密钥 | `app/android/key.properties` → `/root/.secrets/dshpocket-release.jks`（2026-12-27 轮换的新证书 `CN=DSH Pocket`，PKCS12，RSA 4096；私钥与口令只在 `/root/.secrets`，本轮新密钥已归档到 `/root/backups/dsh-pocket-key-rotation-20261227/new/`） |

允许的本地命令：`flutter analyze`、`flutter test`、`tools/check.sh`、签名/验包、发布。
禁止的命令：任何 `flutter build`、`gradle` / `gradlew` 编译、两个 `build-apk.sh`。

本机验证也会生成缓存：`app/build/`（`flutter test` 的 `test_cache` 可达数 GB）和 `app/.dart_tool/`。
它们随时可删，不是构建产物；要清就删 `app/build` 与 `app/.dart_tool/flutter_build`、`hooks_runner`。
大分析/测试不要直接留在 DSH 的 3 GB cgroup 里，`tools/check.sh` 会自动进 5 GB 的 systemd scope。

## 2. 命令速查

```bash
cd /root/workspace/dsh-pocket

# 本地验证（允许，且不是构建）
tools/check.sh app            # flutter analyze + flutter test
tools/check.sh pocket         # tools/pocket pytest
(cd app && flutter analyze --no-pub)

# 完整发布：云端编译 → 本机签名 → 发布（推荐一条命令）
git push origin main          # 双推 GitHub + CNB；CNB 自动构建未签名 APK
python3 tools/pocket/cnb_release.py

# 分步：
python3 tools/pocket/cnb_fetch_sign.py   # 等取附件 → 签名 → dist/app-arm64-release.apk
python3 tools/pocket/release.py --dry-run
python3 tools/pocket/release.py
```

- 先 push 再取附件：`cnb_fetch_sign.py` 默认取当前 HEAD 提交的 CNB 附件，没推送的提交没有附件。
- CNB 只在 `app/**`、`packages/**`、`docker/**`、`.cnb.yml`、`.cnb/**` 有变动时触发（`ifModify`）；
  只改文档 / `tools/` 不会触发构建。
- 公开仓库下载附件不需要令牌；`cnb_fetch_sign.py` 不会带 Authorization 头（带了对 CNB 会 400）。

## 3. 版本号与 CHANGELOG

两处必须一致，否则「关于」页和 APK 会打架：

- `app/pubspec.yaml` → `version: 1.0.3+4`
- `app/lib/state/app_info.dart` → `defaultValue: '1.0.3+4'`

CNB 直接取 `pubspec` 的 `+N` 写进 `local.properties` 作为 versionCode，所以改版本时两处一起改。
CHANGELOG 里必须有对应 `## <版本名> · <日期>` 段落且非空，`release.py` 会用它作 Release 说明，
也会读版本号做一致性校验。

## 4. 提交前必须跑

```bash
tools/check.sh pocket                                    # 改 tools/pocket / 发布脚本必跑
(cd app && flutter analyze lib)                          # 改 Dart 必跑
(cd packages/bridge-server && node --check src/*.js)     # 改桥服务必跑
node packages/bridge-server/tools/smoke.mjs              # 桥服务冒烟（91 项）
```

完整收尾规则见 [`AGENTS.md`](../AGENTS.md)「改代码的收尾」。

## 5. R8 事故复盘（2026-11-23）

**现象**：1.0.1 装上后“一开就自动关闭”。

**原因**：那是第一版开启 R8 的构建。R8 会删除/改名只在运行时按类名引用的类：

- `androidx.startup` 的 `Initializer`（WorkManager 靠 manifest meta-data 里的类名实例化）
- 继承 `ListenableWorker` 的 `DigestWorker`

任何一类被砍，进程启动就 `ClassNotFoundException`。

**处置**（已落地，别回退）：

- release 默认**不压缩**，要开得显式 `-Pminify`；
- `app/android/app/proguard-rules.pro` 补齐 `androidx.work` / `androidx.startup` /
  `ListenableWorker` / `digest` 包的 keep；
- `MainActivity` 里排期调用包 `runCatching`——WorkManager 出任何问题都不该拖死 App。

**重开 R8 的门槛**：真机跑过「启动 / 连主机 / 预览文件 / 手机桥」四条主路径，否则不许发。

## 6. 发布流程

发布只认 CNB 编译 + 本机签名的产物。`tools/pocket/cnb_release.py` 是推荐的一条命令：等当前
HEAD 的 CNB 附件就绪 → 调 `cnb_fetch_sign.py` 下载、签名、校验 → 调 `release.py` 发布；如果线上
清单已经是这个版本，会直接跳过（幂等）。建议用后台作业跑，不要用 `nohup` 起进程。

**提交推送代码后自动发版（2026-12-30 用户要求）**：agent 在代码提交并推送到 `main` 后，只要
这次 push 触发了 CNB 构建，就要直接等该提交的构建完成并运行 `cnb_release.py` 完成签名发布，
不要停在推送或再向用户确认。构建失败或超时再停下报告。纯文档 / `tools/` 提交不触发构建，
也不需要尝试发版。

`tools/pocket/release.py` 依次做这些事，**任何一步失败就整体中止**，不会留下半发布状态：

| 步骤 | 校验/动作 |
|---|---|
| 读版本 | `pubspec.yaml` 与 `app_info.dart` 必须一致，否则中止 |
| 读说明 | `CHANGELOG.md` 必须有对应版本段且非空，否则中止 |
| 选 APK | 默认 `dist/app-arm64-release.apk`（CNB 产物经 `cnb_fetch_sign.py` 签名）；允许 `--apk <已签名路径>`，但拒绝 `app/build/` 里的本地包 |
| 验 APK | `aapt` 查包名/versionName/versionCode/ABI；`apksigner` 查签名必须是 `CN=DSH Pocket`，且包名为 `top.frankfurtlin.dshpocket` |
| 上传 COS | `apps/pocket/apk/dsh-pocket-<ver>-<build>-arm64.apk`，`immutable` 长缓存（路径带版本号，内容永不变）；同时维护兼容入口 `pocket/update.json` |
| 建 Release | 标签 `v<ver>`，说明取 CHANGELOG，资产名与 COS 一致 |
| 写清单 | `apps/pocket/update.json`（新规范）+ `pocket/update.json`（兼容入口）→ 指向 **COS 地址**，带 size 与 sha256，`max-age=60` |
| 回验 | 拉一次 APK 与清单，确认可访问、字节数一致、版本号正确 |

App 的自动更新读 `https://static.frankfurtlin.top/apps/pocket/update.json`；清单里的 `url` 指向
COS 直链（手机走腾讯 CDN），GitHub Release 保留作归档与来源记录。

只做部分发布 / 自检：

```bash
python3 tools/pocket/release.py --dry-run       # 只检查并打印，不写任何远程
python3 tools/pocket/release.py --skip-github   # 只发 COS + 清单
python3 tools/pocket/release.py --skip-cos      # 只发 GitHub Release
```

发布后 App 侧在 设置 → 关于 → 检查更新 验证。

## 7. CNB 流水线踩过的坑

| 现象 | 原因 | 修法 |
|---|---|---|
| `Cannot mkdir: Function not implemented` | 基础镜像 `eclipse-temurin:17-jdk` | 换 `ubuntu:24.04`，JDK 用 apt |
| `Cannot change ownership ... Invalid argument` | 容器 userns 未映射 tar 里的 uid/gid | `TAR_OPTIONS=--no-same-owner` |
| `429 Too Many Requests` | Maven Central 对 CNB 出口限流 | `.cnb/gradle-mirrors.gradle` 走阿里云 |
| `./gradlew: not found` | `gradlew` 被 `android/.gitignore` 忽略 | 先 `flutter build apk --config-only` |
| AGP 9.1.0 < 9.1.1 校验失败 | 直接调 gradlew 少了 flutter 的旁路参数 | `-PskipDependencyChecks=true` |
| 附件页“暂无附件” | 产物在 `apk/<abi>/release/`，路径写少一层 | 复制到工作区根目录再附 |

`.cnb.yml` 使用 `ubuntu:24.04` 镜像，并挂 `/root/.gradle`、`/root/.pub-cache` 做构建缓存。

## 8. CI 的定位

日常构建是 **CNB**：`git push origin main` 触发，配置在 `.cnb.yml`（仅 `ifModify` 命中才跑）。
`.github/workflows/android-apk.yml`、`android-emulator.yml` 是 GitHub 云端 runner 的复现/冒烟
workflow，不是日常通道，也不是本机构建；不要再给它们加本机产物依赖。APK workflow 支持
`workflow_dispatch`（`mode=debug` 不发布；`mode=release` 才会跑 `publish_ci.py`），`v*` tag 仍会
自动跑一次 release 构建（tag push 没有 `inputs.mode`，所以不会更新 COS 清单）。

### GitHub Actions 的依赖解析

2026-12-26 的 v1.7.50 tag 构建因 Maven Central `429 Too Many Requests` 失败：Flutter 自带的
included Gradle build 不经过 `app/android/*.gradle` 的仓库列表，而 tag 触发的构建又没有可复用
的 Gradle 缓存。现在 workflow 在构建前把 `.cnb/gradle-mirrors.gradle` 拷到
`$HOME/.gradle/init.d/mirrors.gradle`，和 CNB 用同一份全局镜像；`Build APK` 改用
`.github/scripts/build-apk.sh`，只在依赖下载/解析遇到网络错误时最多重试 3 次（30s / 60s 退避），
编译、签名、配置错误直接失败。验证构建可用
`gh workflow run android-apk.yml --ref main -f mode=debug -f abi=android-arm64`（不发布）；
新 tag 会自动验证同一套逻辑。

GitHub Actions 的签名来自仓库 secrets 里的 CI keystore（2026-12-27 轮换为 `CN=DSH Pocket CI`）；它只用于
验证 CI 产物，和 CNB 编译后本机用发布密钥 `CN=DSH Pocket` 签名的发布包不是同一把证书。发布签名
始终以本机 `cnb_release.py` 生成的 APK 为准。更新清单的内置 Ed25519 公钥与私钥也已在同日轮换。

## 9. 历史与本机缓存

- 旧的本机构建手册、提速技巧、`publish_local.sh` 与本机 APK 发布流程已随本地构建一起移除；
  需要查阅请用 `git log -- docs/build.md tools/pocket/publish_local.sh`。
- `tools/build-apk.sh` 与 `tooling/build-apk.sh` 保留为拒绝入口：被误调用时立刻报错，
  不会开始编译。若看到文档/脚本里还有旧的本机构建命令，按本文改成 CNB 流程。

## 7. APK 体积与低风险清理（2026-12-24）

线上 1.7.45+82：37,401,274 B（arm64 单 ABI，R8 关闭）。解包后的大头：

| 部分 | 压缩后 | 说明 |
|---|---:|---|
| `libapp.so` + `libflutter.so` | 18.85 MB | Dart AOT + Flutter 引擎，固定成本约一半 |
| `classes*.dex`（3 个） | 9.35 MB | R8 关闭的 Java/Kotlin 代码 |
| 其他 `.so`（Conscrypt 等） | 约 2.1 MB | 手机操控/ADB TLS 需要 |
| 字体 / 资源 / 宠物 / 技能 / 着色器 | 约 5 MB | `app/assets` 原文件仅 4.1 MB |

**已做的第 1 档清理（1.7.46+83）**：

- `cupertino_icons`：全仓无 `CupertinoIcons` 引用；唯一 Cupertino 用法是 `CupertinoDatePicker`
  时间/日期滚轮，不用图标字体。移出 `pubspec.yaml`，字体资产不再打包。
- `org/bouncycastle/pqc/crypto/picnic/lowmcL{1,3,5}.bin.properties`：`AdbKeyStore` 只用 bcpkix
  的 X.509/JCA 路径（RSA/ECDSA）；App 源码与 libadb jar 里没有 Picnic/LowMC 引用。用
  `packaging.resources.excludes` 排除，免得把 PQC 参数表打进 APK。
- 核实后保留：JetBrainsMono 四个字重分别用于正文/Medium/粗体/斜体；`gpt_markdown` 自带的
  Regular 与 App 的重复（压缩后约 0.12 MB），要消除需改上游包，收益太小，不动。
- R8 仍默认关闭；重开门槛见 §5，本次不碰。

**1.7.46+83 实测**：37,401,274 B → **36,065,551 B**（-1,335,723 B，约 -3.6%）；APK 里已无
`CupertinoIcons.ttf` 与 `org/bouncycastle/pqc/crypto/picnic/lowmc*.bin.properties`。

**不要为减体积动的东西**：宠物、鲸尾、技能包、着色器、LaTeX 字体都是用户可见能力，合计只有
几 MB；Flutter 引擎也不能裁。下一步若还要压到 ~32 MB，只能走 `-Pminify` + 真机四条主路径回归。
