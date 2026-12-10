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
adb shell screenrecord --size 720x1280 --bit-rate 2000000 --time-limit 300 /sdcard/digest.mp4 &
recorder=$!

flutter test integration_test/digest_flow_test.dart -d emulator-5554 --reporter expanded
status=$?

adb shell pkill -INT screenrecord 2>/dev/null || true
wait "$recorder" 2>/dev/null || true
sleep 2
adb pull /sdcard/digest.mp4 digest.mp4 2>/dev/null || true
adb logcat -d -v time > logcat.txt 2>/dev/null || true

exit "$status"
