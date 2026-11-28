#!/usr/bin/env bash
# Host-side tests for scripts/update-all, using PATH stubs for bootc,
# flatpak and nmcli. No image build or root needed.
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/update-all"
failures=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# new_env <name> [no-nmcli]: fresh stub dir + log; sets STUBS, LOG, LOCK.
new_env() {
  STUBS="$tmp/$1/bin"; LOG="$tmp/$1/log"; LOCK="$tmp/$1/lock"
  mkdir -p "$STUBS"; : > "$LOG"
  printf '#!/bin/sh\necho "bootc $*" >> "$LOG"\nexit "${STUB_BOOTC_RC:-0}"\n' > "$STUBS/bootc"
  printf '#!/bin/sh\necho "flatpak $*" >> "$LOG"\nexit "${STUB_FLATPAK_RC:-0}"\n' > "$STUBS/flatpak"
  if [ "${2:-}" != no-nmcli ]; then
    printf '#!/bin/sh\n[ -n "${STUB_NMCLI_OUT:-}" ] && echo "$STUB_NMCLI_OUT"\nexit "${STUB_NMCLI_RC:-0}"\n' > "$STUBS/nmcli"
  fi
  chmod +x "$STUBS"/*
}

# run_script [args...]: sets RC and OUT. Real PATH is kept after the
# stubs unless NO_NMCLI_PATH is set (then only bash/flock/grep are linked).
run_script() {
  local path="$STUBS:$PATH"
  if [ -n "${NO_NMCLI_PATH:-}" ]; then
    for t in bash flock grep; do ln -sf "$(command -v $t)" "$STUBS/$t"; done
    path="$STUBS"
  fi
  OUT="$(LOG="$LOG" FEDORA_MOJO_UPDATE_LOCK="$LOCK" PATH="$path" bash "$SCRIPT" "$@" 2>&1)"
  RC=$?
}

expect() { # expect <description> <condition-command...>
  local d="$1"; shift
  if "$@"; then echo "PASS: $d"; else echo "FAIL: $d"; echo "  rc=$RC out=$OUT"; echo "  log: $(tr '\n' '|' < "$LOG")"; failures=$((failures+1)); fi
}
log_has()  { grep -qxF "$1" "$LOG"; }
log_empty() { [ ! -s "$LOG" ]; }
rc_is()    { [ "$RC" -eq "$1" ]; }
out_has()  { grep -qF "$1" <<< "$OUT"; }

FP_UPD='flatpak update --system -y --noninteractive'
FP_UNI='flatpak uninstall --system --unused -y --noninteractive'

# happy_path
new_env happy; run_script
expect "happy_path: exit 0" rc_is 0
expect "happy_path: steps in order, no --apply" \
  test "$(cat "$LOG")" = "$(printf 'bootc upgrade\n%s\n%s' "$FP_UPD" "$FP_UNI")"

# bootc_failure_continues
new_env bootcfail; STUB_BOOTC_RC=1 run_script
expect "bootc_failure_continues: exit 1" rc_is 1
expect "bootc_failure_continues: flatpak update still ran" log_has "$FP_UPD"
expect "bootc_failure_continues: flatpak uninstall still ran" log_has "$FP_UNI"
expect "bootc_failure_continues: reports FAILED: bootc upgrade" out_has "FAILED: bootc upgrade"

# flatpak_failure_exits_nonzero
new_env fpfail; STUB_FLATPAK_RC=1 run_script
expect "flatpak_failure_exits_nonzero: exit 1" rc_is 1

# metered_unattended_skips
new_env meteredskip; STUB_NMCLI_OUT='GENERAL.METERED:yes' run_script --unattended
expect "metered_unattended_skips: exit 0" rc_is 0
expect "metered_unattended_skips: nothing ran" log_empty

# metered_manual_proceeds
new_env meteredmanual; STUB_NMCLI_OUT='GENERAL.METERED:yes' run_script
expect "metered_manual_proceeds: exit 0" rc_is 0
expect "metered_manual_proceeds: bootc ran" log_has "bootc upgrade"
expect "metered_manual_proceeds: flatpak ran" log_has "$FP_UPD"

# nmcli_missing_not_metered
new_env nonmcli no-nmcli; NO_NMCLI_PATH=1 run_script --unattended
expect "nmcli_missing_not_metered: exit 0" rc_is 0
expect "nmcli_missing_not_metered: bootc ran" log_has "bootc upgrade"

# nmcli_error_not_metered
new_env nmclierr; STUB_NMCLI_RC=1 STUB_NMCLI_OUT='GENERAL.METERED:yes' run_script --unattended
expect "nmcli_error_not_metered: exit 0" rc_is 0
expect "nmcli_error_not_metered: bootc ran" log_has "bootc upgrade"

# lock_held_exits
new_env locked
( exec 9>"$LOCK"; flock 9; sleep 5 ) & holder=$!
sleep 0.5
run_script
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
expect "lock_held_exits: exit 1" rc_is 1
expect "lock_held_exits: says already running" out_has "already running"
expect "lock_held_exits: nothing ran" log_empty

# unmetered_only_* : brew unit's ExecCondition (0 = go ahead, 1 = skip silently)
new_env unmeteredok; run_script --unmetered-only
expect "unmetered_only_ok: exit 0" rc_is 0
expect "unmetered_only_ok: updates not run" log_empty

new_env unmeteredmetered; STUB_NMCLI_OUT='GENERAL.METERED:yes' run_script --unmetered-only
expect "unmetered_only_metered: exit 1" rc_is 1
expect "unmetered_only_metered: updates not run" log_empty

if [ "$failures" -gt 0 ]; then echo "$failures test(s) failed."; exit 1; fi
echo "All tests passed."
