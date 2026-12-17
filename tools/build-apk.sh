#!/usr/bin/env bash
# 本地 Android 构建已彻底禁用（2026-12-17 用户要求）。
#
# 这个脚本不再构建任何东西：无论传什么参数（debug/release/dry-run/pub-get-only…）都
# 直接以非零码退出，防止误调用把 8 GB 服务器拖进 swap/OOM。
#
# 出 APK：git push origin main（CNB 云端编译）→ python3 tools/pocket/cnb_release.py
# 本地验证：tools/check.sh app / (cd app && flutter analyze && flutter test)
# 规则见 AGENTS.md「构建与发布」与 docs/build.md。
set -u
cat >&2 <<'EOF'
build-apk.sh: 本地 Android 构建已禁用（禁止在本机运行 flutter build / Gradle）。
  编译只在 CNB：git push origin main → python3 tools/pocket/cnb_release.py
  本地只做验证与签名：tools/check.sh app；签名/发布见 tools/pocket/README.md
  需要检查 APK：dist/app-arm64-release.apk（CNB 构建 + 本机签名）
EOF
exit 2
