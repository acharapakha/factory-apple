#!/usr/bin/env bash
# Creates a unique disposable iOS simulator, runs DemoPhoneUITests with a deadline,
# verifies tests actually executed with zero skips, and deletes that simulator on exit.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT="${FACTORY_CHECK_PROJECT:-$SCRIPT_DIR/DemoPhone/DemoPhone.xcodeproj}"
SCHEME="${FACTORY_CHECK_SCHEME:-DemoPhone}"
TEST_TARGET="${FACTORY_CHECK_TEST_TARGET:-DemoPhoneUITests}"
DERIVED_DATA="${FACTORY_CHECK_DERIVED_DATA:-$SCRIPT_DIR/DemoPhone/DerivedData}"
TIMEOUT_SECONDS="${FACTORY_CHECK_TIMEOUT:-300}"
ACTION="test"; [[ "${FACTORY_CHECK_NO_BUILD:-0}" == "1" ]] && ACTION="test-without-building"

SIM_NAME="factory-check-iphone-$$-$(date +%s)-$RANDOM"
SIM_UDID=""
LOG_FILE="$(mktemp -t factory-check-iphone.XXXXXX.log)"
CHILD_PID=""; WATCHDOG_PID=""

cleanup() {
  [[ -n "$WATCHDOG_PID" ]] && kill "$WATCHDOG_PID" >/dev/null 2>&1 || true
  [[ -n "$CHILD_PID" ]] && kill "$CHILD_PID" >/dev/null 2>&1 || true
  if [[ -n "$SIM_UDID" ]]; then
    xcrun simctl shutdown "$SIM_UDID" >/dev/null 2>&1 || true
    xcrun simctl delete "$SIM_UDID" >/dev/null 2>&1 || true
  fi
  rm -f "$LOG_FILE"
}
trap cleanup EXIT INT TERM

SIM_TYPE="${FACTORY_CHECK_SIM_TYPE:-$(xcrun simctl list devicetypes -j | python3 -c '
import json, sys
ts = [d for d in json.load(sys.stdin).get("devicetypes", []) if d.get("productFamily") == "iPhone"]
pro = [d for d in ts if "Pro" in d.get("name", "") and "Max" not in d.get("name", "")]
print((pro[-1] if pro else ts[-1])["identifier"] if ts else "")
')}"
[[ -n "$SIM_TYPE" ]] || { echo "No available iPhone simulator device type" >&2; exit 1; }

SIM_UDID="$(xcrun simctl create "$SIM_NAME" "$SIM_TYPE")"
echo "Created disposable simulator: $SIM_NAME ($SIM_UDID)"

(sleep "$TIMEOUT_SECONDS"; echo "Timed out after ${TIMEOUT_SECONDS}s" >&2; kill -TERM "$$" >/dev/null 2>&1 || true) &
WATCHDOG_PID=$!

xcrun simctl boot "$SIM_UDID"
xcrun simctl bootstatus "$SIM_UDID" -b >/dev/null

STATUS=0
xcodebuild "$ACTION" -project "$PROJECT" -scheme "$SCHEME" \
  -destination "platform=iOS Simulator,id=$SIM_UDID" -derivedDataPath "$DERIVED_DATA" \
  -parallel-testing-enabled NO -only-testing:"$TEST_TARGET" CODE_SIGNING_ALLOWED=NO >"$LOG_FILE" 2>&1 &
CHILD_PID=$!; wait "$CHILD_PID" || STATUS=$?; CHILD_PID=""

grep -E "Test Case|Test Suite|TEST (SUCCEEDED|FAILED)|error:|failed \(" "$LOG_FILE" || true
[[ "$STATUS" -eq 0 ]] || exit 1
grep -qE "Test Case .* skipped" "$LOG_FILE" && { echo "Failing: test skipped" >&2; exit 1; }
grep -qE "Executed [1-9][0-9]* tests?, with 0 failures" "$LOG_FILE" || { echo "Failing: no tests executed" >&2; exit 1; }
