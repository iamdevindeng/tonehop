#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: script/verify_live.sh [--discovery-lifecycle | --round-trip | --all] [--receiver <name>] [--no-build]

Tier-2 real-machine behavioral acceptance against live audiomxd, AirPlayXPCHelper, and CoreAudio.
Builds and runs ONLY this checkout's Debug ToneHop.app (never touches /Applications/ToneHop.app).

Modes:
  --discovery-lifecycle (default)  Zero audio writes (~25s):
                                   cold-launch paused (0 audiomxd Detailed requests) ->
                                   panel open discovery -> panel close pause (audiomxd drops
                                   out of Detailed) -> same-PID reopen re-discovery -> clean quit.
  --round-trip                     Real audio switching (~60s, zero playback):
                                   AirPlay -> pause 8s -> Speaker (shortcut) -> pause 8s
                                   (APEndpoint dissociation window) -> AirPlay again (shortcut wake)
                                   -> Speaker -> pause 8s -> AirPlay again (panel click) ->
                                   clean leave to Speaker -> clean quit.
  --all                            Run --discovery-lifecycle followed by --round-trip.

Options:
  --receiver <name>                Optional receiver name/ID substring filter (e.g. Bedroom).
  --no-build                       Skip xcodebuild if Debug ToneHop.app is already up to date.
EOF
}

RUN_DISCOVERY=0
RUN_ROUND_TRIP=0
NO_BUILD=0
RECEIVER_FILTER=""

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --help|-h)
      usage
      exit 0
      ;;
    --discovery-lifecycle)
      RUN_DISCOVERY=1
      shift
      ;;
    --round-trip)
      RUN_ROUND_TRIP=1
      shift
      ;;
    --all)
      RUN_DISCOVERY=1
      RUN_ROUND_TRIP=1
      shift
      ;;
    --receiver)
      if [[ "$#" -lt 2 ]]; then
        printf 'Missing receiver filter after --receiver\n' >&2
        exit 2
      fi
      RECEIVER_FILTER="$2"
      shift 2
      ;;
    --no-build)
      NO_BUILD=1
      shift
      ;;
    *)
      printf 'Unknown option: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$RUN_DISCOVERY" -eq 0 && "$RUN_ROUND_TRIP" -eq 0 ]]; then
  RUN_DISCOVERY=1
fi

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
BUILD_ROOT="$PROJECT_ROOT/build"
DERIVED_DATA_PATH="$BUILD_ROOT/DerivedData.noindex"
APP_BUNDLE="$DERIVED_DATA_PATH/Build/Products/Debug/ToneHop.app"
APP_BINARY="$APP_BUNDLE/Contents/MacOS/ToneHop"
STAMP="$(date '+%Y%m%d-%H%M%S')-$$"
ARTIFACT_DIR="$BUILD_ROOT/live-verify/$STAMP"
mkdir -p "$ARTIFACT_DIR"

is_project_process() {
  /usr/sbin/lsof -a -p "$1" -d txt -Fn 2>/dev/null \
    | /usr/bin/grep -Fx -- "n$2" >/dev/null
}

project_pids() {
  local pid
  while IFS= read -r pid; do
    [[ -n "$pid" ]] || continue
    if is_project_process "$pid" "$APP_BINARY"; then
      printf '%s\n' "$pid"
    fi
  done < <(/usr/bin/pgrep -x ToneHop || true)
}

stop_project_instances() {
  local pid attempt
  while IFS= read -r pid; do
    [[ -n "$pid" ]] || continue
    printf 'Stopping checkout Debug ToneHop (PID %s)...\n' "$pid"
    kill -TERM "$pid" || true
    for ((attempt = 0; attempt < 100; attempt++)); do
      if ! is_project_process "$pid" "$APP_BINARY"; then
        break
      fi
      sleep 0.1
    done
    if is_project_process "$pid" "$APP_BINARY"; then
      printf 'Checkout Debug ToneHop (PID %s) did not exit cleanly.\n' "$pid" >&2
      return 1
    fi
  done < <(project_pids)
}

wait_for_launch_pid() {
  local pid attempt
  for ((attempt = 0; attempt < 80; attempt++)); do
    pid="$(project_pids | /usr/bin/sed -n '1p')"
    if [[ -n "$pid" ]]; then
      printf '%s\n' "$pid"
      return 0
    fi
    sleep 0.1
  done
  return 1
}

wait_for_exit() {
  local pid="$1" max_seconds="$2" waited=0
  while (( waited < max_seconds * 10 )); do
    if ! kill -0 "$pid" 2>/dev/null; then
      return 0
    fi
    sleep 0.1
    waited=$((waited + 1))
  done
  return 1
}

if [[ "$NO_BUILD" -eq 0 ]]; then
  stop_project_instances
  "$PROJECT_ROOT/script/build_and_run.sh" --build-only
fi

[[ -x "$APP_BINARY" ]] || {
  printf 'Missing Debug executable: %s\n' "$APP_BINARY" >&2
  exit 1
}

run_scenario() {
  local name="$1" flag="$2" timeout_s="$3"
  local jsonl="$ARTIFACT_DIR/$name.jsonl"
  local ulog="$ARTIFACT_DIR/$name-unified.log"
  local start_ts pid

  stop_project_instances
  start_ts="$(date '+%Y-%m-%d %H:%M:%S')"
  printf '\n=== Running live acceptance: %s ===\n' "$name"

  local args=("$flag" "$jsonl")
  if [[ -n "$RECEIVER_FILTER" ]]; then
    args+=(--receiver-filter "$RECEIVER_FILTER")
  fi
  /usr/bin/open -n "$APP_BUNDLE" --args "${args[@]}"

  if ! pid="$(wait_for_launch_pid)"; then
    printf 'FAIL [%s]: Debug ToneHop failed to launch.\n' "$name" >&2
    return 1
  fi
  printf 'Launched PID %s; waiting up to %ss...\n' "$pid" "$timeout_s"

  if ! wait_for_exit "$pid" "$timeout_s"; then
    printf 'TIMEOUT [%s]: PID %s did not finish within %ss; sending SIGTERM.\n' "$name" "$pid" "$timeout_s" >&2
    kill -TERM "$pid" || true
    wait_for_exit "$pid" 10 || true
  fi

  /usr/bin/log show --start "$start_ts" --info --debug --style compact \
    --predicate "process == \"ToneHop\" OR process == \"audiomxd\" OR process == \"AirPlayXPCHelper\"" \
    >"$ulog" 2>&1 || true

  /usr/bin/python3 - "$name" "$pid" "$jsonl" "$ulog" <<'PY'
import json, re, sys

name, pid, jsonl_path, ulog_path = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
rows = []
try:
    with open(jsonl_path) as f:
        for line in f:
            line = line.strip()
            if line:
                rows.append(json.loads(line))
except FileNotFoundError:
    print(f"FAIL [{name}]: no JSONL output at {jsonl_path}")
    sys.exit(1)

print(f"Recorded {len(rows)} JSONL phase(s):")
for r in rows:
    print(f"  {r.get('at')}  {r.get('phase')}: {r.get('result')}  (discovery={r.get('wantsDiscoveryActive')}, current={r.get('currentDeviceID')})")

finish = [r for r in rows if r.get("phase") == "finish"]
if not finish or finish[-1].get("result") != "passed":
    reason = finish[-1].get("result") if finish else "missing-finish-row"
    print(f"FAIL [{name}]: verifier result = {reason}")
    sys.exit(1)

log_text = ""
try:
    with open(ulog_path, errors="replace") as f:
        log_text = f.read()
except FileNotFoundError:
    pass

errors = []
if name == "discovery-lifecycle":
    from datetime import datetime
    cold_end_iso = next((r["at"] for r in rows if r.get("phase") == "cold-launch-paused"), None)
    # 1. Verify cold launch with panel closed triggered 0 Detailed requests for this PID.
    if cold_end_iso:
        cold_end_local = datetime.fromisoformat(cold_end_iso.replace("Z", "+00:00")).astimezone().replace(tzinfo=None)
        cold_detailed_hits = []
        for line in log_text.splitlines():
            m = re.match(r"^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3})\s+", line)
            if not m:
                continue
            line_dt = datetime.strptime(m.group(1), "%Y-%m-%d %H:%M:%S.%f")
            if line_dt < cold_end_local and ("Detailed" in line or "DetailedDiscovery" in line):
                if str(pid) in line or "ToneHop" in line:
                    cold_detailed_hits.append(line)
        if cold_detailed_hits:
            errors.append(f"Cold launch issued Detailed discovery before panel opened ({len(cold_detailed_hits)} log line(s)): {cold_detailed_hits[0]}")
    # 2. Verify audiomxd / AirPlayXPCHelper dropped out of Detailed after panel closed.
    downgraded = bool(re.search(r"DiscoveryMode_None|Setting Presence browse mode|PresenceScan", log_text))
    if not downgraded:
        errors.append("Unified log did not show audiomxd/AirPlayXPCHelper dropping out of Detailed after pause")
elif name == "round-trip":
    if "-16723" in log_text or "kFigEndpointError_Dissociated" in log_text:
        errors.append("Unified log recorded -16723 / kFigEndpointError_Dissociated during round-trip")

if errors:
    for err in errors:
        print(f"FAIL [{name}]: {err}")
    sys.exit(1)

print(f"PASS [{name}]")
PY
}

OVERALL=0
if [[ "$RUN_DISCOVERY" -eq 1 ]]; then
  run_scenario "discovery-lifecycle" "--verify-discovery-lifecycle" 45 || OVERALL=1
fi
if [[ "$RUN_ROUND_TRIP" -eq 1 ]]; then
  run_scenario "round-trip" "--verify-live-round-trip" 120 || OVERALL=1
fi

printf '\nArtifacts saved in: %s\n' "$ARTIFACT_DIR"
exit "$OVERALL"
