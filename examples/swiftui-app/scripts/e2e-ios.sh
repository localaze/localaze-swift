#!/usr/bin/env bash
# Runs UITests/ on an iOS simulator against the stub server.
#
#   scripts/e2e-ios.sh                    the booted iOS simulator, or an iPhone it boots
#   scripts/e2e-ios.sh -d <simulator id>  a particular one, from `xcrun simctl list devices`
#
# Generates LocalazeDemo.xcodeproj from project.yml (XcodeGen: brew install
# xcodegen), starts ../../contract/stub-server on PORT (8787) unless one
# already answers there, and stops it again afterwards.
set -euo pipefail
cd "$(dirname "$0")/.."
PORT="${PORT:-8787}"
BASE_URL="${BASE_URL:-http://localhost:$PORT}"

command -v xcodegen >/dev/null || { echo "XcodeGen is needed: brew install xcodegen" >&2; exit 64; }

device=""
if [ "${1:-}" = "-d" ]; then device="${2:?-d needs a simulator id}"; fi
if [ -z "$device" ]; then
  device="$(xcrun simctl list devices booted -j | python3 -c '
import json, sys
devices = [d for r, ds in json.load(sys.stdin)["devices"].items() if "iOS" in r for d in ds]
print(devices[0]["udid"] if devices else "")')"
fi
if [ -z "$device" ]; then
  device="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = [d for r, ds in json.load(sys.stdin)["devices"].items() if "iOS" in r for d in ds if d["name"].startswith("iPhone")]
print(devices[-1]["udid"] if devices else "")')"
  [ -n "$device" ] || { echo "No iPhone simulator is installed." >&2; exit 1; }
  echo "Booting simulator $device"
  xcrun simctl boot "$device"
fi

stub=""
if curl -sf "http://localhost:$PORT/control/scenarios" >/dev/null; then
  echo "Using the stub server already on :$PORT"
else
  command -v dart >/dev/null || { echo "The stub server needs Dart: https://dart.dev/get-dart" >&2; exit 64; }
  dart run ../../contract/stub-server/serve.dart --port "$PORT" >/dev/null &
  stub=$!
  trap 'kill "$stub" 2>/dev/null' EXIT
  for _ in $(seq 1 50); do curl -sf "http://localhost:$PORT/control/scenarios" >/dev/null && break; sleep 0.2; done
  curl -sf "http://localhost:$PORT/control/scenarios" >/dev/null || { echo "The stub server did not start on :$PORT" >&2; exit 1; }
fi

xcodegen generate --quiet
# xcodebuild passes TEST_RUNNER_-prefixed variables to the test runner, unprefixed.
TEST_RUNNER_LOCALAZE_BASE_URL="$BASE_URL" xcodebuild test \
  -project LocalazeDemo.xcodeproj -scheme LocalazeDemoApp \
  -destination "id=$device" -derivedDataPath .build/xcode \
  -quiet
