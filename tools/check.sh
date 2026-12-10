#!/usr/bin/env bash
# 改完代码的统一闸门：一条命令把 App、推送脚本、模型桥、手机桥都过一遍。
#
#   tools/check.sh            # 全部
#   tools/check.sh app        # 只跑 App（flutter analyze + flutter test）
#   tools/check.sh pocket     # 只跑 tools/pocket（pytest）
#   tools/check.sh llm        # 只跑主机模型桥（node --test）
#   tools/check.sh bridge     # 只跑手机桥（node --check + 冒烟）
#
# 约定来自 AGENTS.md「改代码的收尾」：改到哪一块就跑哪一块，提 PR / 收工前跑全部。
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
target="${1:-all}"

# Flutter / Android 工具链（没有这个文件时，假设 flutter 已在 PATH 里）
if [[ -f /root/toolchain/env.sh ]]; then
  # shellcheck disable=SC1091
  source /root/toolchain/env.sh >/dev/null 2>&1 || true
fi

run_app() {
  echo '== app: flutter analyze =='
  (cd "$root/app" && flutter analyze --no-pub)
  echo '== app: flutter test =='
  (cd "$root/app" && flutter test --no-pub)
}

run_pocket() {
  echo '== tools/pocket: pytest =='
  (cd "$root/tools/pocket" && python3 -m pytest tests -q)
}

run_llm() {
  echo '== llm-bridge: node --check + unit tests =='
  (cd "$root/tools/pocket/llm-bridge" && npm run --silent check && npm test --silent)
}

run_bridge() {
  echo '== bridge-server: node --check + smoke =='
  (cd "$root/packages/bridge-server" && node --check src/*.js && node tools/smoke.mjs)
}

case "$target" in
  app) run_app ;;
  pocket) run_pocket ;;
  llm) run_llm ;;
  bridge) run_bridge ;;
  all)
    run_pocket
    run_llm
    run_bridge
    run_app
    ;;
  *)
    echo "用法: $0 [all|app|pocket|llm|bridge]" >&2
    exit 2
    ;;
esac

echo
echo "全部通过（$target）"
