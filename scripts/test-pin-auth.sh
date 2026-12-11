#!/usr/bin/env bash
# Host-side tests for scripts/pin-auth (lock screen PIN, ADR 0007). Runs the
# helper as the current user with a throwaway --store directory, the way
# pam_exec would (PAM_USER set, token on stdin). No image build or root needed.
set -uo pipefail

if [ "$(id -u)" = 0 ]; then
  echo "Run as a normal user: pin-auth set refuses to run as root." >&2
  exit 2
fi

SCRIPT="$(cd "$(dirname "$0")" && pwd)/pin-auth"
failures=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
STORE="$tmp/store"
ME="$(id -un)"

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }

# expect <description> <expected rc> <command...>
expect() {
  local description="$1" want="$2"
  shift 2
  "$@" > "$tmp/out" 2>&1
  local rc=$?
  if [ "$rc" = "$want" ]; then pass "$description"; else fail "$description (rc $rc, want $want)"; sed 's/^/  /' "$tmp/out"; fi
}

# verify <token>: run like pam_exec expose_authtok (no newline, trailing NUL)
verify() { printf '%s\0' "$1" | PAM_USER="${VERIFY_USER-$ME}" PAM_TYPE=auth python3 -I "$SCRIPT" --store "$STORE" verify; }
reset() { PAM_USER="$ME" PAM_TYPE=account python3 -I "$SCRIPT" --store "$STORE" reset; }
# set_pin <pin> <repeat>: getpass reads from the terminal, so stub it out
set_pin() {
  python3 -I - "$SCRIPT" "$STORE" "$1" "$2" <<'EOF'
import getpass, runpy, sys
script, store, first, second = sys.argv[1:]
answers = iter([first, second])
getpass.getpass = lambda prompt="": next(answers)
sys.argv = [script, "--store", store, "set"]
try:
    runpy.run_path(script, run_name="__main__")
except SystemExit as e:
    sys.exit(e.code)
EOF
}
failures_file() { cat "$STORE/pin-failures" 2>/dev/null; }

expect "verify fails when no PIN is set" 1 verify 482913
expect "set rejects a short PIN" 1 set_pin 12345 12345
expect "set rejects letters" 1 set_pin abc123 abc123
expect "set rejects an all-same PIN" 1 set_pin 111111 111111
expect "set rejects a sequential PIN" 1 set_pin 234567 234567
expect "set rejects a mismatched repeat" 1 set_pin 482913 482914
[ ! -e "$STORE/pin" ] && pass "rejected PINs leave nothing on disk" || fail "rejected PINs leave nothing on disk"
expect "set accepts a good PIN" 0 set_pin 482913 482913

mode="$(stat -c %a "$STORE/pin")"
[ "$mode" = 600 ] && pass "PIN hash file is 0600" || fail "PIN hash file is 0600 (got $mode)"
mode="$(stat -c %a "$STORE")"
[ "$mode" = 700 ] && pass "PIN store directory is 0700" || fail "PIN store directory is 0700 (got $mode)"
if grep -q 482913 "$STORE/pin"; then fail "PIN is not stored in plain text"; else pass "PIN is not stored in plain text"; fi

expect "verify accepts the right PIN" 0 verify 482913
expect "verify rejects a wrong PIN" 1 verify 482914
[ "$(failures_file)" = 1 ] && pass "a wrong PIN is counted" || fail "a wrong PIN is counted (got $(failures_file))"
expect "verify rejects a password-looking token" 1 verify 'hunter2-not-a-pin'
[ "$(failures_file)" = 1 ] && pass "a password-looking token is not counted as a wrong PIN" || fail "a password-looking token is not counted (got $(failures_file))"
expect "verify accepts the right PIN after one wrong try" 0 verify 482913
[ "$(failures_file)" = 0 ] && pass "the right PIN clears the counter" || fail "the right PIN clears the counter (got $(failures_file))"

for _ in 1 2 3 4 5; do verify 000001 > /dev/null 2>&1; done
expect "the right PIN is refused after 5 wrong PINs (lockout)" 1 verify 482913
[ "$(failures_file)" = 5 ] && pass "tries during lockout are not counted further" || fail "tries during lockout are not counted further (got $(failures_file))"
expect "reset (password unlock) succeeds" 0 reset
expect "the right PIN works again after a password unlock" 0 verify 482913

echo garbage > "$STORE/pin-failures"
expect "a damaged counter keeps the PIN locked" 1 verify 482913
reset > /dev/null 2>&1

VERIFY_USER=root expect "verify refuses another user's PIN" 1 verify 482913
VERIFY_USER=no-such-user-xyz expect "verify refuses an unknown user" 1 verify 482913
VERIFY_USER="" expect "verify refuses an empty PAM_USER" 1 verify 482913

expect "status works" 0 python3 -I "$SCRIPT" --store "$STORE" status
expect "remove works" 0 python3 -I "$SCRIPT" --store "$STORE" remove
expect "verify fails after remove" 1 verify 482913
expect "unknown command is a usage error" 2 python3 -I "$SCRIPT" --store "$STORE" bogus

echo
if [ "$failures" -gt 0 ]; then
  echo "$failures test(s) failed"
  exit 1
fi
echo "All pin-auth tests passed"
