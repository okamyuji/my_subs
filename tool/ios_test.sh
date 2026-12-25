#!/bin/sh
# Runs the Swift unit tests and the E2E test on a simulator made for this run:
# the E2E test clears the app's data, so an existing simulator is never used.
set -e
type=$(xcrun simctl list devicetypes | sed -nE 's/^(iPhone [0-9]+) \(.*/\1/p' | sort -V | tail -1)
sim=$(xcrun simctl create my_subs-test "$type")
trap 'xcrun simctl shutdown "$sim" 2>/dev/null || true; xcrun simctl delete "$sim"' EXIT
trap 'exit 1' HUP INT TERM
xcrun simctl bootstatus "$sim" -b
flutter build ios --simulator --debug
xcodebuild test -quiet -workspace ios/Runner.xcworkspace -scheme Runner \
  -destination "platform=iOS Simulator,id=$sim" -only-testing:RunnerTests -parallel-testing-enabled NO
flutter test integration_test/app_test.dart -d "$sim"
