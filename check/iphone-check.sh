#!/usr/bin/env bash
# Runs an iPhone UI check on a dedicated simulator: executes JSON steps (capturing a screenshot
# and accessibility tree per step), runs Apple's accessibility audit in both themes at normal and
# largest text size, writes report.json and report.md into the output folder, shuts the simulator
# down again, and exits with 1 on any finding.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PROJECT="$SCRIPT_DIR/DemoPhone/DemoPhone.xcodeproj"
SCHEME="DemoPhone"
TEST_SPEC="DemoPhoneUITests/DemoPhoneUITests/testCheckRun"
STEPS_FILE=""
RUN_AUDIT="0"
OUT_DIR=""
FAULTS=""
NO_BUILD="${FACTORY_CHECK_NO_BUILD:-0}"
DERIVED_DATA="${FACTORY_CHECK_DERIVED_DATA:-$SCRIPT_DIR/DemoPhone/DerivedData}"
SIM_NAME="${FACTORY_CHECK_SIM_NAME:-factory-check-iphone}"
SIM_TYPE="${FACTORY_CHECK_SIM_TYPE:-}"

usage() {
  cat >&2 <<EOF
Usage: $(basename "$0") --out <folder> [--steps <steps.json>] [--audit] [options]

Options:
  --out <folder>          Output folder for PNGs, .a11y.txt, report.json and report.md (required)
  --steps <steps.json>    JSON steps file to run (same format as Mac checker)
  --audit                 Run Apple's accessibility audit in light/dark at normal/largest text size
  --project <xcodeproj>   Xcode project path (default: DemoPhone/DemoPhone.xcodeproj)
  --scheme <scheme>       Xcode scheme (default: DemoPhone)
  --test <target/cls/fn>  Test identifier for -only-testing (default: DemoPhoneUITests/DemoPhoneUITests/testCheckRun)
  --faults <csv|all>      Optional planted faults for demo verification
  --no-build              Reuse previous build (test-without-building)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out)
      OUT_DIR="$2"
      shift 2
      ;;
    --steps)
      STEPS_FILE="$2"
      shift 2
      ;;
    --audit)
      RUN_AUDIT="1"
      shift
      ;;
    --project)
      PROJECT="$2"
      shift 2
      ;;
    --scheme)
      SCHEME="$2"
      shift 2
      ;;
    --test)
      TEST_SPEC="$2"
      shift 2
      ;;
    --faults)
      FAULTS="$2"
      shift 2
      ;;
    --no-build)
      NO_BUILD="1"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage
      exit 2
      ;;
  esac
done

if [[ -z "$OUT_DIR" ]]; then
  echo "Missing required --out <folder>" >&2
  usage
  exit 2
fi

if [[ -z "$STEPS_FILE" && "$RUN_AUDIT" != "1" ]]; then
  echo "Specify --steps <steps.json> and/or --audit" >&2
  usage
  exit 2
fi

if [[ -n "$STEPS_FILE" ]]; then
  if [[ ! -f "$STEPS_FILE" ]]; then
    echo "Steps file not found: $STEPS_FILE" >&2
    exit 1
  fi
  STEPS_FILE="$(cd "$(dirname "$STEPS_FILE")" && pwd)/$(basename "$STEPS_FILE")"
fi

mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
CONTROL_FILE="$OUT_DIR/.control.json"

SIM_UDID=""
BOOTED_BY_US=""

cleanup() {
  rm -f "$CONTROL_FILE" "$CONTROL_FILE.ack"
  if [[ -n "$BOOTED_BY_US" && -n "$SIM_UDID" ]]; then
    xcrun simctl shutdown "$SIM_UDID" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

ensure_simulator() {
  SIM_UDID="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
name = sys.argv[1]
data = json.load(sys.stdin)
for devices in data.get("devices", {}).values():
    for d in devices:
        if d.get("name") == name and d.get("isAvailable", True):
            print(d["udid"])
            sys.exit(0)
' "$SIM_NAME")"

  if [[ -z "$SIM_UDID" ]]; then
    if [[ -z "$SIM_TYPE" ]]; then
      SIM_TYPE="$(xcrun simctl list devicetypes -j | python3 -c '
import json, sys
types = [d for d in json.load(sys.stdin).get("devicetypes", []) if d.get("productFamily") == "iPhone"]
pro = [d for d in types if "Pro" in d.get("name", "") and "Max" not in d.get("name", "")]
chosen = pro[-1] if pro else (types[-1] if types else None)
print(chosen["identifier"] if chosen else "")
')"
    fi
    if [[ -z "$SIM_TYPE" ]]; then
      echo "No available iPhone simulator device type found" >&2
      exit 1
    fi
    SIM_UDID="$(xcrun simctl create "$SIM_NAME" "$SIM_TYPE")"
  fi

  if ! xcrun simctl list devices | grep "$SIM_UDID" | grep -q Booted; then
    xcrun simctl boot "$SIM_UDID"
    xcrun simctl bootstatus "$SIM_UDID" -b >/dev/null
    BOOTED_BY_US="yes"
  fi
  # Reset the dedicated simulator to standard Dynamic Type and light appearance before each run
  # so a previous audit pass cannot leave the simulator stuck at an accessibility text size.
  xcrun simctl ui "$SIM_UDID" content_size large >/dev/null 2>&1 || true
  xcrun simctl ui "$SIM_UDID" appearance light >/dev/null 2>&1 || true
  echo "Simulator: $SIM_NAME ($SIM_UDID)"
}

ensure_simulator

ACTION="test"
if [[ "$NO_BUILD" == "1" ]]; then
  ACTION="test-without-building"
fi

XCODE_STATUS=0
TEST_RUNNER_FACTORY_CHECK_STEPS_FILE="$STEPS_FILE" \
TEST_RUNNER_FACTORY_CHECK_AUDIT="$RUN_AUDIT" \
TEST_RUNNER_FACTORY_CHECK_OUTPUT_DIR="$OUT_DIR" \
TEST_RUNNER_FACTORY_CHECK_CONTROL_FILE="$CONTROL_FILE" \
TEST_RUNNER_FACTORY_CHECK_FAULTS="$FAULTS" \
xcodebuild "$ACTION" \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -destination "platform=iOS Simulator,id=$SIM_UDID" \
  -derivedDataPath "$DERIVED_DATA" \
  -parallel-testing-enabled NO \
  -only-testing:"$TEST_SPEC" \
  CODE_SIGNING_ALLOWED=NO || XCODE_STATUS=$?

if [[ -f "$OUT_DIR/report.md" ]]; then
  cat "$OUT_DIR/report.md"
fi

if [[ -f "$OUT_DIR/report.json" ]]; then
  REPORT_PASSED="$(python3 -c 'import json, sys; print("1" if json.load(open(sys.argv[1])).get("passed") else "0")' "$OUT_DIR/report.json")"
  if [[ "$REPORT_PASSED" != "1" ]]; then
    exit 1
  fi
fi

if [[ "$XCODE_STATUS" -ne 0 ]]; then
  exit 1
fi

echo "Output written to: $OUT_DIR"
