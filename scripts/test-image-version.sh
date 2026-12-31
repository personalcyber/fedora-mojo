#!/usr/bin/env bash
# Host-side tests for scripts/release-version (the version a published build
# gets) and scripts/set-image-version (writing it to os-release). gh is a fake
# on PATH that serves canned GitHub API answers; no network or image build.
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
failures=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

expect() { # expect <description> <condition-command...>
  local d="$1"; shift
  if "$@"; then echo "PASS: $d"; else echo "FAIL: $d"; echo "  rc=$RC out=$OUT"; failures=$((failures+1)); fi
}
out_has() { grep -qF -- "$1" <<< "$OUT"; }

# --- release-version ---
mkdir "$tmp/bin"
cat > "$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
# gh api <path>: one run, or the list of master's runs on a day.
echo "$2" >> "$FAKE/calls"
case "$2" in
  repos/o/r/actions/runs/*) cat "$FAKE/run.json" ;;
  repos/o/r/actions/workflows/build.yml/runs\?*)
    n="$(grep -c 'workflows/build.yml' "$FAKE/calls")"
    if [ -f "$FAKE/list$n.json" ]; then cat "$FAKE/list$n.json"; else cat "$FAKE/list.json"; fi ;;
  *) echo "unexpected gh api $2" >&2; exit 1 ;;
esac
GH
chmod +x "$tmp/bin/gh"
printf 'FROM python:3.12 AS b\nFROM quay.io/fedora-ostree-desktops/cosmic-atomic:45\n' > "$tmp/Containerfile"

new_run() { # new_run <name> <run_number> <created_at> <listed run numbers...>
  FAKE="$tmp/$1"; mkdir "$FAKE"
  echo "{\"run_number\": $2, \"created_at\": \"$3\"}" > "$FAKE/run.json"
  shift 3
  runs "$@" > "$FAKE/list.json"
}
runs() { # runs <run_number>[:<event>]...   (event: push unless given)
  printf '%s\n' "$@" | jq -R 'split(":") | {run_number: (.[0] | tonumber), event: (.[1] // "push")}' |
    jq -s '{workflow_runs: .}'
}
release() {
  OUT="$(PATH="$tmp/bin:$PATH" FAKE="$FAKE" GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=99 \
    RELEASE_VERSION_RETRY_DELAY=0 bash "$DIR/release-version" "${1:-$tmp/Containerfile}" 2>&1)"
  RC=$?
}

new_run first 132 2026-12-22T15:37:13Z 132
release
expect "first build of the day is .0" [ "$RC $OUT" = "0 45.20261222.0" ]
expect "only that day's runs of master are asked for" \
  grep -qxF 'repos/o/r/actions/workflows/build.yml/runs?branch=master&created=2026-12-22&per_page=100' "$FAKE/calls"

new_run third 140 2026-12-22T23:59:59Z 140 132 129
release
expect "third build of the day is .2" [ "$RC $OUT" = "0 45.20261222.2" ]

new_run weekly 141 2026-12-27T11:00:05Z 141:schedule 139
release
expect "the weekly rebuild gets the next number after a push" [ "$RC $OUT" = "0 45.20261227.1" ]

new_run after-weekly 142 2026-12-27T18:00:00Z 142 141:schedule
release
expect "a push after the weekly rebuild doesn't reuse its number" [ "$RC $OUT" = "0 45.20261227.1" ]

new_run manual 143 2026-12-28T12:00:00Z 143 142:workflow_dispatch 141:pull_request
release
expect "runs that don't publish aren't counted" [ "$RC $OUT" = "0 45.20261228.0" ]

new_run rerun 129 2026-12-22T14:52:35Z 140 132 129
release
expect "later builds don't change an earlier build's number (re-run)" [ "$RC $OUT" = "0 45.20261222.0" ]

new_run lagging 133 2026-12-22T16:00:00Z 133 132
runs 132 > "$FAKE/list1.json"
release
expect "waits until GitHub lists this run" [ "$RC $OUT" = "0 45.20261222.1" ]

new_run unlisted 133 2026-12-22T16:00:00Z 132
release
expect "fails when this run is never listed, rather than guess" [ "$RC" = 1 ]

new_run nobase 132 2026-12-22T15:37:13Z 132
echo 'FROM scratch' > "$tmp/no-base"
release "$tmp/no-base"
expect "fails when the Fedora release can't be read" [ "$RC" = 1 ]

release "$DIR/../Containerfile"
expect "reads the Fedora release from the real Containerfile" eval '[ "$RC" = 0 ] && [[ $OUT =~ ^[0-9]+\.20261222\.0$ ]]'

# --- set-image-version ---
new_os_release() {
  F="$tmp/os-release"
  cat > "$F" <<'OS'
NAME="Fedora Linux"
VERSION="45.20261221.0 (COSMIC Atomic)"
ID=fedora
VERSION_ID=45
PRETTY_NAME="Fedora Linux 45.20261221.0 (COSMIC Atomic)"
VARIANT_ID=cosmic-atomic
OSTREE_VERSION='45.20261221.0'
OS
}
set_version() { OUT="$(bash "$DIR/set-image-version" "$1" "$F" 2>&1)"; RC=$?; }
field() { (. "$F"; [ "${!1:-}" = "$2" ]); }

new_os_release
set_version 45.20261222.1
expect "set: exits 0" [ "$RC" = 0 ]
expect "set: IMAGE_ID" field IMAGE_ID fedora-mojo
expect "set: IMAGE_VERSION" field IMAGE_VERSION 45.20261222.1
expect "set: VERSION" field VERSION "45.20261222.1 (COSMIC Atomic)"
expect "set: PRETTY_NAME (boot menu)" field PRETTY_NAME "Fedora Linux 45.20261222.1 (COSMIC Atomic)"
expect "set: OSTREE_VERSION" field OSTREE_VERSION 45.20261222.1
expect "set: VERSION_ID and ID untouched (dnf needs them)" eval 'field VERSION_ID 45 && field ID fedora'

set_version 45.20261222.2
expect "set again: replaced, not duplicated" \
  eval 'field IMAGE_VERSION 45.20261222.2 && [ "$(grep -c ^IMAGE_ "$F")" = 2 ]'

new_os_release
set_version 45.0.dev
expect "set: development version accepted" eval '[ "$RC" = 0 ] && field IMAGE_VERSION 45.0.dev'

new_os_release; sed -i 's/45\.20261221\.0/45.20261221.n.3/' "$F"
set_version 45.20261222.0
expect "set: nightly base version replaced whole" field VERSION "45.20261222.0 (COSMIC Atomic)"

new_os_release
set_version 46.20261222.0
expect "set: refuses a version for another Fedora release" eval '[ "$RC" = 1 ] && out_has "Fedora 45"'

set_version "45 oops"
expect "set: refuses a malformed version" [ "$RC" = 1 ]

new_os_release; sed -i 's/^PRETTY_NAME=.*/PRETTY_NAME="Fedora Linux"/' "$F"
set_version 45.20261222.0
expect "set: fails if the base no longer has a version to replace" eval '[ "$RC" = 1 ] && out_has PRETTY_NAME'

if [ "$failures" -gt 0 ]; then echo "$failures test(s) failed"; exit 1; fi
echo "All image-version tests passed."
