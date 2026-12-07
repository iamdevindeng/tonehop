#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: script/test.sh [--fast | --full] [--suite <TestClass>]... [extra xcodebuild args]

Modes:
  --fast            Fast dev gate (<15s incremental): skips slow animation/stress suites
                    (AudioNotificationStressTests, StatusBarPopoverTests, GlassPanelHostTests).
  --full (default)  Full hosted unit test suite.
  --suite <Class>   Run only the specified test class (repeatable; shorthand for
                    -only-testing:ToneHopTests/<Class>).

Any unrecognized flags are forwarded directly to xcodebuild test (e.g. -testLanguage zh-Hans).
Results are saved under build/TestResults and build/logs.
EOF
}

MODE="full"
SUITES=()
EXTRA_ARGS=()

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --help|-h)
      usage
      exit 0
      ;;
    --fast)
      MODE="fast"
      shift
      ;;
    --full)
      MODE="full"
      shift
      ;;
    --suite)
      if [[ "$#" -lt 2 ]]; then
        printf 'Missing test class after --suite\n' >&2
        exit 2
      fi
      SUITES+=("$2")
      shift 2
      ;;
    *)
      EXTRA_ARGS+=("$1")
      shift
      ;;
  esac
done

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
BUILD_ROOT="$PROJECT_ROOT/build"
DERIVED_DATA_PATH="$BUILD_ROOT/DerivedData.noindex"
RESULT_STAMP="$(date '+%Y%m%d-%H%M%S')-$$"
RESULT_BUNDLE="$BUILD_ROOT/TestResults/ToneHop-$RESULT_STAMP.xcresult"
TEST_LOG="$BUILD_ROOT/logs/test-$RESULT_STAMP.log"
mkdir -p "$BUILD_ROOT/TestResults" "$BUILD_ROOT/logs"

FILTER_ARGS=()
if [[ "${#SUITES[@]}" -gt 0 ]]; then
  for suite in "${SUITES[@]}"; do
    if [[ "$suite" == ToneHopTests/* ]]; then
      FILTER_ARGS+=("-only-testing:$suite")
    else
      FILTER_ARGS+=("-only-testing:ToneHopTests/$suite")
    fi
  done
else
  case "$MODE" in
    fast)
      FILTER_ARGS+=(
        "-skip-testing:ToneHopTests/AudioNotificationStressTests"
        "-skip-testing:ToneHopTests/StatusBarPopoverTests"
        "-skip-testing:ToneHopTests/GlassPanelHostTests"
      )
      ;;
    full)
      ;;
  esac
fi

printf 'Running ToneHopTests (mode=%s); results: %s\n' "$MODE" "$RESULT_BUNDLE"
START_EPOCH="$(date '+%s')"

# The scheme also sets this flag for tests started inside Xcode. The host app
# must honor it by skipping real device service startup; test cases inject fakes.
export TONEHOP_TESTING=1
XCODE_STATUS=0
/usr/bin/xcodebuild \
  -project "$PROJECT_ROOT/ToneHop/ToneHop.xcodeproj" \
  -scheme ToneHop \
  -configuration Debug \
  -sdk macosx \
  -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  -resultBundlePath "$RESULT_BUNDLE" \
  -parallel-testing-enabled NO \
  test "${FILTER_ARGS[@]}" "${EXTRA_ARGS[@]}" 2>&1 | /usr/bin/tee "$TEST_LOG" || XCODE_STATUS=$?

END_EPOCH="$(date '+%s')"
WALL_SECONDS=$((END_EPOCH - START_EPOCH))

/usr/bin/python3 - "$TEST_LOG" "$WALL_SECONDS" "$MODE" "$XCODE_STATUS" <<'PY'
import re, sys

log_path, wall_s, mode, status = sys.argv[1], int(sys.argv[2]), sys.argv[3], int(sys.argv[4])
cases = []
passed = failed = 0
with open(log_path, errors="replace") as f:
    for line in f:
        m = re.search(r"Test Case '-\[(?:ToneHopTests\.)?(\S+) (\S+)\]' (passed|failed) \(([\d.]+) seconds\)", line)
        if m:
            cls, meth, outcome, dur = m.group(1), m.group(2), m.group(3), float(m.group(4))
            cases.append((dur, cls, meth, outcome))
            if outcome == "passed":
                passed += 1
            else:
                failed += 1

total_case_time = sum(c[0] for c in cases)
print("\n=== ToneHop Test Summary ===")
print(f"Mode: {mode} | Exit: {status} | Wall: {wall_s}s | Test execution: {total_case_time:.2f}s")
print(f"Cases: {len(cases)} total ({passed} passed, {failed} failed)")
if failed:
    print("Failed cases:")
    for dur, cls, meth, outcome in cases:
        if outcome == "failed":
            print(f"  FAIL  {cls}.{meth} ({dur:.3f}s)")
if cases:
    cases.sort(reverse=True)
    print("Top 5 slowest cases:")
    for dur, cls, meth, outcome in cases[:5]:
        print(f"  {dur:6.3f}s  [{outcome}] {cls}.{meth}")
PY

exit "$XCODE_STATUS"
