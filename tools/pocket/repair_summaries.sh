#!/usr/bin/env bash
# 主机模型桥改过代码之后：等 DSH 空闲 → 重启 → 回填线上推送的摘要与全文提炼。
#
#   systemd-run --unit=pocket-summary-repair --collect \
#     bash /root/workspace/dsh-pocket/tools/pocket/repair_summaries.sh
#
# 为什么必须重启：`tools/pocket/llm-bridge/` 是宿主插件，改 lib/*.js 只有重启
# deepseek-harness 才生效。为什么必须等空闲：回合内重启会杀掉正在跑的回合。
# 重启会换掉 `dsh web` 的登录令牌（用账号密码登录的「网页登录」主机自动重连，
# SSH 主机要重新填一次 token），所以这一步只在真的改了桥的时候用。
#
# 日志：/root/logs/pocket/summary-repair.log
set -uo pipefail

REPO="${POCKET_REPO:-/root/workspace/dsh-pocket}"
LOG="${POCKET_REPAIR_LOG:-/root/logs/pocket/summary-repair.log}"
SERVICE="${DSH_SERVICE:-deepseek-harness}"
RELOAD_HELPER="${DSH_RELOAD_HELPER:-/root/workspace/tools/dsh-reload-when-idle.mjs}"
IDLE_SEC="${IDLE_SEC:-240}"

mkdir -p "$(dirname "$LOG")"
exec >>"$LOG" 2>&1
echo "=== $(date -Is) repair start (service=$SERVICE, idle=${IDLE_SEC}s)"

before="$(systemctl show -p MainPID --value "$SERVICE" 2>/dev/null || true)"
echo "main pid before: ${before:-unknown}"

if [[ ! -f "$RELOAD_HELPER" ]]; then
  echo "缺少 $RELOAD_HELPER，中止"
  exit 1
fi
node "$RELOAD_HELPER" --idle-sec="$IDLE_SEC"

# 等新进程起来：PID 变了才算真的重启过。
restarted=0
for _ in $(seq 1 120); do
  sleep 5
  now="$(systemctl show -p MainPID --value "$SERVICE" 2>/dev/null || true)"
  if [[ -n "$now" && "$now" != "0" && "$now" != "$before" ]]; then
    echo "restarted: pid $before → $now"
    restarted=1
    break
  fi
done
if [[ "$restarted" -ne 1 ]]; then
  echo "没等到重启（可能被取消），跳过回填"
  exit 1
fi

# 端口能应答（任何状态码都算起来了；401 也说明服务在）。
for _ in $(seq 1 60); do
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://127.0.0.1:3080/ || true)"
  if [[ -n "$code" && "$code" != "000" ]]; then
    echo "web answered: HTTP $code"
    break
  fi
  sleep 5
done

cd "$REPO/tools/pocket" || exit 1
python3 backfill_summary.py
status=$?
echo "=== $(date -Is) repair done (exit=$status)"
exit "$status"
