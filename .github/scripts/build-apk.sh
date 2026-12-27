#!/usr/bin/env bash
# Build the APK, retrying only transient dependency-network failures.
#
# The first attempt on a fresh GitHub runner can hit Maven Central 429s while
# resolving Flutter's own included Gradle build. The workflow installs the CNB
# Gradle mirror first; this loop is the second safety net. A real compile,
# signing or configuration failure exits immediately.
set -uo pipefail

cd "${GITHUB_WORKSPACE:-$(cd "$(dirname "$0")/../.." && pwd)}/app" || exit 1

attempt=0
while :; do
  attempt=$((attempt + 1))
  rm -f build/app/outputs/flutter-apk/*.apk

  set +e
  flutter build apk "$@" 2>&1 | tee build-ci.log
  rc=${PIPESTATUS[0]}
  set -e

  # `find` (not `ls`) and `|| true`: with `set -e` + `pipefail`, a missing
  # outputs directory would otherwise exit 2 here, before the retry check.
  apks=$(find build/app/outputs/flutter-apk -maxdepth 1 -name '*.apk' 2>/dev/null | wc -l || true)

  # Flutter 3.5x writes per-ABI APKs and can return non-zero after producing
  # them. Treat a produced APK as success, as before.
  if [ "$rc" -ne 0 ] && [ "$apks" -gt 0 ]; then
    echo "::warning::flutter returned $rc (per-ABI output path quirk), but produced $apks APK(s); treating as success"
    exit 0
  fi
  if [ "$rc" -eq 0 ]; then
    if [ "$apks" -gt 0 ]; then
      exit 0
    fi
    echo "::error::flutter build succeeded but produced no APK"
    exit 1
  fi

  if [ "$attempt" -ge 3 ] || ! grep -qE \
    'Could not (resolve|GET|get resource)|429 Too Many Requests|Gradle threw an error while downloading|Read timed out|Connection timed out' \
    build-ci.log; then
    echo "build_rc=$rc apks=$apks"
    exit "$rc"
  fi

  wait=$((attempt * 30))
  echo "::warning::dependency network failure (attempt $attempt/3); retrying in ${wait}s"
  sleep "$wait"
done
