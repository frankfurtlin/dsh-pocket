#!/usr/bin/env bash
# 在 android-emulator-runner 起的模拟器上跑「消息」页 UI 冒烟，并留下录屏与 logcat。
#
# 为什么是一个脚本文件：android-emulator-runner 的 `script` 是**逐行**用 `sh -c`
# 执行的，换行、反斜杠续行、`cd` 都不跨行生效（2026-12-10 第一次跑就是因为
# `screenrecord` 的续行被拆开，报 "Must specify output file"）。这里所有逻辑写
# 在一个进程里，workflow 只需要一行 `bash .github/scripts/emulator-digest.sh`。
set -uo pipefail

cd "${GITHUB_WORKSPACE}/app" || exit 1

# 录屏当证据：即使测试挂了也留下来，能看出卡在哪一屏。
# /sdcard 在 API 34 上对 shell 不可写（Operation not permitted），录到 /data/local/tmp。
adb shell screenrecord --size 720x1280 --bit-rate 2000000 --time-limit 300 /data/local/tmp/digest.mp4 &
recorder=$!

run_test() {
  flutter test integration_test/digest_flow_test.dart -d emulator-5554 --reporter expanded \
    --no-uninstall 2>&1 | tee /tmp/digest-test.log
  return "${PIPESTATUS[0]}"
}

run_test
status=$?

# Flutter 3.50.0 的已知回归：Gradle 明明产出了 per-ABI 的 APK（app-x86_64-debug.apk），
# 工具却只认 app-debug.apk。workflow 已经用 3.50.2，这里再兜一层：把这轮产出的
# APK 复制成工具要找的名字再跑一次。只在真的是这个原因时才重试。
if [ "$status" -ne 0 ] && grep -q "failed to produce an .apk file" /tmp/digest-test.log; then
  produced=$(ls -t build/app/outputs/flutter-apk/app-*-debug.apk 2>/dev/null | head -1)
  if [ -n "$produced" ]; then
    echo "retry: copy ${produced} -> app-debug.apk（Flutter 3.50.0 的 APK 定位回归）"
    cp "$produced" build/app/outputs/flutter-apk/app-debug.apk
    run_test
    status=$?
  fi
fi

adb shell pkill -INT screenrecord 2>/dev/null || true
wait "$recorder" 2>/dev/null || true
sleep 2
adb pull /data/local/tmp/digest.mp4 digest.mp4 2>/dev/null || true
adb logcat -d -v time > logcat.txt 2>/dev/null || true

# 测试里系统通知权限弹窗会浮在页面上（Flutter 事件照样能进，但截图不好看）。
# 测试后补几张干净截图：先授权、重启 App，再拍列表 / 下滑后 / 阅读器。
if [ "$status" -eq 0 ]; then
  adb shell pm grant top.frankfurtlin.dshfusion android.permission.POST_NOTIFICATIONS 2>/dev/null || true
  adb shell am force-stop top.frankfurtlin.dshfusion 2>/dev/null || true
  adb shell am start -n top.frankfurtlin.dshfusion/.LauncherMist >/dev/null 2>&1 || true
  sleep 8
  adb exec-out screencap -p > shot-feed.png 2>/dev/null || true
  adb shell input swipe 540 1900 540 500 150 || true
  sleep 1
  adb shell input swipe 540 1900 540 500 150 || true
  sleep 2
  adb exec-out screencap -p > shot-scrolled.png 2>/dev/null || true
  adb shell input tap 540 700 || true
  sleep 3
  adb exec-out screencap -p > shot-reader.png 2>/dev/null || true
fi

exit "$status"
