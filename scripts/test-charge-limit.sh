#!/usr/bin/env bash
# Host-side tests for scripts/charge-limit (issue #51), against a fake
# /sys/class/power_supply tree. No image build, battery or root needed.
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/charge-limit"
failures=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# new_env <name> <start> <end> [limit] [state]: fake BAT0 with the given
# thresholds plus an AC adapter; limit is written to the hwdb file unless
# empty, state ("1"/"0") to upower's state file unless empty.
new_env() {
  ROOT="$tmp/$1"; SYSD="$ROOT/sys"; HWDB_F="$ROOT/61-fedora-mojo-charge-limit.hwdb"; STATE_F="$ROOT/charging-threshold-status"
  mkdir -p "$SYSD/BAT0" "$SYSD/AC"
  echo Battery > "$SYSD/BAT0/type"
  echo Mains > "$SYSD/AC/type"
  [ "$2" = - ] || echo "$2" > "$SYSD/BAT0/charge_control_start_threshold"
  [ "$3" = - ] || echo "$3" > "$SYSD/BAT0/charge_control_end_threshold"
  if [ -n "${4:-}" ]; then
    printf '# Written by `ujust battery-limit`\nbattery:*:*:dmi:*\n  CHARGE_LIMIT=%s\n' "$4" > "$HWDB_F"
  fi
  if [ -n "${5:-}" ]; then printf '%s' "$5" > "$STATE_F"; fi
}

run_script() {
  OUT="$(FEDORA_MOJO_CHARGE_HWDB="$HWDB_F" FEDORA_MOJO_UPOWER_STATE="$STATE_F" \
    FEDORA_MOJO_POWER_SUPPLY="$SYSD" bash "$SCRIPT" "$@" 2>&1)"
  RC=$?
}

expect() { # expect <description> <condition-command...>
  local d="$1"; shift
  if "$@"; then echo "PASS: $d"; else echo "FAIL: $d"; echo "  rc=$RC out=$OUT"; failures=$((failures+1)); fi
}
has() { [ "$(tr -d '\n' < "$SYSD/BAT0/charge_control_$1_threshold")" = "$2" ]; }
out_has() { grep -qF -- "$1" <<< "$OUT"; }

new_env no-limit 0 100 "" 1
run_script apply
expect "no ujust limit: apply exits 0" [ "$RC" = 0 ]
expect "no ujust limit: thresholds untouched" eval 'has start 0 && has end 100'

new_env fresh 0 100 75,80 1
run_script apply
expect "limit on: apply exits 0" [ "$RC" = 0 ]
expect "limit on: defaults replaced with 75/80" eval 'has start 75 && has end 80'

# The bug in #51: upower keeps non-default kernel values over CHARGE_LIMIT.
new_env stale 60 70 75,80 1
run_script apply
expect "stale firmware values replaced with the ujust limit" eval 'has start 75 && has end 80'

new_env lower 75 80 40,50 1
run_script apply
expect "lowering the limit" eval 'has start 40 && has end 50'

new_env off 60 70 75,80 0
run_script apply
expect "limit turned off in upower: apply exits 0" [ "$RC" = 0 ]
expect "limit turned off in upower: thresholds untouched" eval 'has start 60 && has end 70'
expect "limit turned off in upower: says so" out_has "turned off"

new_env never-enabled 60 70 75,80 ""
run_script apply
expect "upower state file missing: thresholds untouched" eval 'has start 60 && has end 70'

new_env force 60 70 75,80 0
run_script apply --force
expect "--force writes even before upower is turned on" eval 'has start 75 && has end 80'

new_env end-only 0 100 _,80 1
run_script apply
expect "start '_' is left to the firmware" eval 'has start 0 && has end 80'

new_env no-start - 100 75,80 1
run_script apply
expect "driver with only an end threshold: apply exits 0" [ "$RC" = 0 ]
expect "driver with only an end threshold: end written" has end 80

new_env same 75 80 75,80 1
touch -d '2000-01-01' "$SYSD/BAT0/charge_control_end_threshold"
run_script apply
expect "values already right: file not rewritten" \
  [ "$(stat -c %Y "$SYSD/BAT0/charge_control_end_threshold")" = "$(date -d 2000-01-01 +%s)" ]

new_env bad 0 100 "75;80" 1
run_script apply
expect "unparseable CHARGE_LIMIT: apply fails" [ "$RC" = 1 ]
expect "unparseable CHARGE_LIMIT: thresholds untouched" eval 'has start 0 && has end 100'

new_env refused 0 100 75,80 1
rm "$SYSD/BAT0/charge_control_end_threshold"; mkdir "$SYSD/BAT0/charge_control_end_threshold"
run_script apply
expect "driver refuses a value: apply fails" [ "$RC" = 1 ]
expect "driver refuses a value: warns" out_has "Warning: BAT0 reports end="

new_env status-ok 75 80 75,80 1
run_script status
expect "status shows the kernel values" out_has "BAT0 (kernel): start=75% end=80%"
expect "status: no warning when they match" eval '! out_has Warning'
expect "status ignores the AC adapter" eval '! out_has AC'

new_env status-mismatch 0 100 75,80 1
run_script status
expect "status warns when the firmware reset the limit" out_has "Warning: BAT0 reports end=100%, not the 80%"

new_env status-off 0 100 75,80 0
run_script status
expect "status notes the limit is turned off in upower" out_has "run 'ujust battery-limit 80 75' to turn it back on"

new_env status-none - - 75,80 1
run_script status
expect "status warns when no battery supports a limit" out_has "no battery exposes charge_control"

run_script bogus
expect "unknown command: usage error" [ "$RC" = 64 ]

if [ "$failures" -gt 0 ]; then echo "$failures test(s) failed"; exit 1; fi
echo "All charge-limit tests passed."
