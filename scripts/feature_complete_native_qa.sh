#!/usr/bin/env bash
# Owner-approved Ready for Review / manual mode only. No live preview or signing.
set -euo pipefail
: "$RUNNER_TEMP" "$SIMULATOR_UDID" "$XCODE_PROJECT" "$XCODE_SCHEME"
mkdir -p validation
derived="$RUNNER_TEMP/PipoFeatureDerivedData"
xcodebuild -project "$XCODE_PROJECT" -scheme "$XCODE_SCHEME" \
  -configuration Debug -destination "id=$SIMULATOR_UDID" \
  -derivedDataPath "$derived" -parallel-testing-enabled NO \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  build-for-testing 2>&1 | tee validation/feature-build.log
bash scripts/check-privacy-manifest.sh "$derived"
runfile="$(find "$derived/Build/Products" -maxdepth 1 -name '*.xctestrun' -print -quit)"
test -n "$runfile" && test -f "$runfile"
xcrun simctl boot "$SIMULATOR_UDID" 2>/dev/null || true
xcrun simctl bootstatus "$SIMULATOR_UDID" -b
set +e
xcodebuild -xctestrun "$runfile" -destination "id=$SIMULATOR_UDID" \
  -parallel-testing-enabled NO -only-testing:PipoTests \
  -resultBundlePath "$RUNNER_TEMP/PipoFeatureUnit.xcresult" \
  test-without-building 2>&1 | tee validation/feature-unit.log
unit_status=${PIPESTATUS[0]}
set -e
xcrun simctl io "$SIMULATOR_UDID" recordVideo --codec=h264 --force \
  validation/feature-ui.mp4 > validation/feature-video.log 2>&1 &
video_pid=$!
cleanup() {
  kill -INT "$video_pid" 2>/dev/null || true
  wait "$video_pid" 2>/dev/null || true
}
trap cleanup EXIT
set +e
xcodebuild -xctestrun "$runfile" -destination "id=$SIMULATOR_UDID" \
  -parallel-testing-enabled NO -only-testing:PipoUITests \
  -resultBundlePath "$RUNNER_TEMP/PipoFeatureUI.xcresult" \
  test-without-building 2>&1 | tee validation/feature-ui.log
ui_status=${PIPESTATUS[0]}
set -e
cleanup
trap - EXIT
printf 'unit_exit=%s\nui_exit=%s\n' "$unit_status" "$ui_status" > validation/feature-status.txt
test -s validation/feature-ui.mp4
test "$unit_status" -eq 0 && test "$ui_status" -eq 0
