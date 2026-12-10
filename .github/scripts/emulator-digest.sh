#!/usr/bin/env bash
# 在 android-emulator-runner 起的模拟器上跑「消息」页 UI 冒烟，并留下录屏、截图与 logcat。
#
# 为什么是一个脚本文件：android-emulator-runner 的 `script` 是**逐行**用 `sh -c`
# 执行的，换行、反斜杠续行、`cd` 都不跨行生效（2026-12-10 第一次跑就是因为
# `screenrecord` 的续行被拆开，报 "Must specify output file"）。这里所有逻辑写
# 在一个进程里，workflow 只需要一行 `bash .github/scripts/emulator-digest.sh`。
set -uo pipefail

# Every adb call gets a ceiling: an offline emulator must not hang the job.
adb() { timeout 30 command adb "$@"; }

cd "${GITHUB_WORKSPACE}/app" || exit 1

APP_ID=top.frankfurtlin.dshfusion

# 1. 先把测试 APK 构建出来，并把 per-ABI 产物复制成 flutter test 要找的名字。
#
# Flutter 3.50.x 的 Gradle 插件产出 `app-x64-debug.apk`，而 `flutter test` 只认
# `app-debug.apk`，于是报 "Gradle build failed to produce an .apk file"（3.50.1/2
# 仍未完全修好）。先构建、改名，`flutter test` 再跑时 Gradle 是 UP-TO-DATE，直接
# 用这份 APK —— 这样每次只有一次测试调用，下面的录屏/截图计时才是准的。
flutter build apk --debug --target=integration_test/digest_flow_test.dart \
  --target-platform android-x64 > /tmp/digest-build.log 2>&1 || true
produced=$(ls -t build/app/outputs/flutter-apk/app-*-debug.apk 2>/dev/null | head -1)
if [ -n "$produced" ]; then
  cp "$produced" build/app/outputs/flutter-apk/app-debug.apk
  echo "prebuilt APK: ${produced} -> app-debug.apk"
else
  echo "warning: 没有找到 prebuild 产物，交给 flutter test 自己构建"
fi

# 2. 录屏当证据（/sdcard 在 API 34 上对 shell 不可写，录到 /data/local/tmp）。
adb shell screenrecord --size 720x1280 --bit-rate 2000000 --time-limit 300 /data/local/tmp/digest.mp4 &
recorder=$!

dialog_watcher=''
shot_watcher=''

stop_watchers() {
  [ -n "$dialog_watcher" ] && kill "$dialog_watcher" 2>/dev/null || true
  [ -n "$shot_watcher" ] && kill "$shot_watcher" 2>/dev/null || true
  dialog_watcher=''
  shot_watcher=''
}

# 测试期间系统会弹通知权限对话框，它会浮在页面上。Flutter 事件不受影响，
# 但为了证据干净：检测到就按一次返回（等于拒绝）。
start_watchers() {
  (
    for _ in $(seq 1 90); do
      if adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; then
        if adb shell cat /sdcard/ui.xml 2>/dev/null | grep -q "DSH Pocket to send"; then
          adb shell input keyevent KEYCODE_BACK
          echo "dismissed notification permission dialog"
          break
        fi
      fi
      sleep 1
    done
  ) &
  dialog_watcher=$!

  # 测试中途抽两张：一条流滑到历史里之后的状态。
  (
    sleep 45
    adb exec-out screencap -p > shot-feed.png 2>/dev/null || true
    sleep 45
    adb exec-out screencap -p > shot-scrolled.png 2>/dev/null || true
  ) &
  shot_watcher=$!
}

run_test() {
  # flutter test 在模拟器上偶尔测试全过了却不退出（VM service 收尾卡住）：12-10 两次
  # 跑到 "All tests passed!" 后又挂了 7-10 分钟，直到 job 超时。这里以日志里的
  # 完成标记为准：看到它就让 App 退出、收掉工具进程，避免把成功当超时。
  : > /tmp/digest-test.log
  timeout -k 30 900 flutter test integration_test/digest_flow_test.dart -d emulator-5554 --reporter expanded \
    --no-uninstall > /tmp/digest-test.log 2>&1 &
  local pid=$!
  local passed=0
  while kill -0 "$pid" 2>/dev/null; do
    if grep -q "All tests passed!" /tmp/digest-test.log 2>/dev/null; then
      passed=1
      echo "All tests passed; stopping the app so the tool can finish"
      adb shell am force-stop top.frankfurtlin.dshfusion >/dev/null 2>&1 || true
      for _ in $(seq 1 15); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 1
      done
      pkill -P "$pid" 2>/dev/null || true
      kill "$pid" 2>/dev/null || true
      break
    fi
    sleep 2
  done
  wait "$pid" 2>/dev/null
  local status=$?
  tail -40 /tmp/digest-test.log
  if [ "$passed" -eq 1 ] && ! grep -qE "Some tests failed|\[E\]" /tmp/digest-test.log; then
    status=0
  fi
  return "$status"
}

start_watchers
run_test
status=$?
stop_watchers
if [ "$status" -eq 124 ]; then
  echo "flutter test 超时 900s，收集诊断"
  dump_diagnostics
fi

# 3. 兜底：万一 prebuild 没被认（或这轮又退回旧路径），按同样的办法复制一次再跑。
if [ "$status" -ne 0 ] && grep -q "failed to produce an .apk file" /tmp/digest-test.log; then
  produced=$(ls -t build/app/outputs/flutter-apk/app-*-debug.apk 2>/dev/null | head -1)
  if [ -n "$produced" ]; then
    echo "retry: copy ${produced} -> app-debug.apk"
    cp "$produced" build/app/outputs/flutter-apk/app-debug.apk
    start_watchers
    run_test
    status=$?
    stop_watchers
  fi
fi

adb shell pkill -INT screenrecord 2>/dev/null || true
wait "$recorder" 2>/dev/null || true
sleep 2
adb pull /data/local/tmp/digest.mp4 digest.mp4 2>/dev/null || true
adb logcat -d -v time > logcat.txt 2>/dev/null || true

exit "$status"
