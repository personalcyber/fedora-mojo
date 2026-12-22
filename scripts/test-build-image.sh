#!/usr/bin/env bash
# Host-side tests for scripts/build-image: when compiled programs are reused, and
# which cache entries a build may read and write. podman is a fake on PATH; no
# network or image build.
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
failures=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

expect() { # expect <description> <condition-command...>
  local d="$1"; shift
  if "$@"; then echo "PASS: $d"; else echo "FAIL: $d"; echo "  rc=$RC out=$OUT"; sed 's/^/  call: /' "$tmp/calls"; failures=$((failures+1)); fi
}
called() { grep -qE -- "$1" "$tmp/calls"; }
not_called() { ! called "$1"; }

mkdir "$tmp/bin"
cat > "$tmp/bin/podman" <<'P'
#!/usr/bin/env bash
# Logs each call. `pull` finds what $FAKE/registry lists; `push` adds to it.
echo "$*" >> "$FAKE/calls"
last="${*: -1}"
case "$1" in
  pull) grep -qxF -- "$last" "$FAKE/registry" ;;
  push) [ ! -e "$FAKE/read-only" ] && echo "$last" >> "$FAKE/registry" ;;
  build) [[ ! -e "$FAKE/fail-build" || "$*" != *"--target $(cat "$FAKE/fail-build")"* ]] ;;
esac
P
chmod +x "$tmp/bin/podman"

# A copy of the real Containerfile and what its cached stages copy.
repo="$tmp/repo"
mkdir -p "$repo/scripts"
cp "$DIR/../Containerfile" "$repo/"
cp -r "$DIR/../patches" "$repo/"
cp "$DIR/build-image" "$DIR/test-cosmic-idle.py" "$repo/scripts/"
touch "$tmp/registry"

build() { # build <scope> [args...]; empty scope = no cache
  local scope="$1"; shift
  : > "$tmp/calls"
  OUT="$(PATH="$tmp/bin:$PATH" FAKE="$tmp" BUILD_CACHE="${scope:+reg/cache}" BUILD_CACHE_SCOPE="$scope" \
    "$repo/scripts/build-image" img:ci "$@" 2>&1)"
  RC=$?
}
key() { "$repo/scripts/build-image" --key "$1"; }
g="$(key cosmic-greeter)" i="$(key cosmic-idle)"
RC=0 OUT="$g $i"; : > "$tmp/calls"
expect "both keys are computed from the real Containerfile" eval '[[ "$g $i" =~ ^[0-9a-f]{32}\ [0-9a-f]{32}$ && "$g" != "$i" ]]'

build ""
expect "without a cache it is one plain build" eval '[ "$RC" = 0 ] && [ "$(wc -l < "$tmp/calls")" = 1 ] && called "^build --jobs 4 -t img:ci"'

build pr
expect "a pull request compiles what isn't cached" eval '[ "$RC" = 0 ] && called "--target cosmic-greeter-built" && called "--target cosmic-idle-built"'
expect "a pull request only writes pr- entries" eval 'called "^push .*:pr-cosmic-greeter-$g$" && called "^push .*:pr-cosmic-idle-$i$" && not_called "^push .*cache:cosmic"'
expect "the base image is fetched while compiling" called "^pull --quiet quay.io/fedora-ostree-desktops/cosmic-atomic:[0-9]+$"
expect "the image is built from the compiled programs" \
  called "^build --jobs 4 --build-arg COSMIC_GREETER_BUILT=reg/cache:pr-cosmic-greeter-$g --build-arg COSMIC_IDLE_BUILT=reg/cache:pr-cosmic-idle-$i -t img:ci"

build pr
expect "the next build of the pull request compiles nothing" eval '[ "$RC" = 0 ] && not_called "--target|^push"'

build master --build-arg IMAGE_VERSION=45.1.0
expect "master never reads pull request entries" eval '[ "$RC" = 0 ] && not_called "pr-" && called "--target cosmic-greeter-built"'
expect "master writes the shared entries" called "^push .*cache:cosmic-greeter-$g$"
expect "build options are passed on" called "^build --jobs 4 .*--build-arg IMAGE_VERSION=45.1.0 -t img:ci"

grep -v ':pr-' "$tmp/registry" > "$tmp/registry.new"; mv "$tmp/registry.new" "$tmp/registry"
build pr
expect "a pull request reads master's entries" eval '[ "$RC" = 0 ] && not_called "--target|^push" && called "COSMIC_IDLE_BUILT=reg/cache:cosmic-idle-$i "'

sed -i '1i # another comment' "$repo/Containerfile"
sed -i 's/^RUN systemctl enable tailscaled$/RUN true/' "$repo/Containerfile"
expect "comments and the final stage don't change the keys" [ "$(key cosmic-greeter) $(key cosmic-idle)" = "$g $i" ]

echo >> "$(find "$repo/patches/cosmic-greeter" -name '*.patch' | head -1)"
expect "a changed patch changes only its own key" eval '[ "$(key cosmic-greeter)" != "$g" ] && [ "$(key cosmic-idle)" = "$i" ]'
build pr
expect "only the changed program is compiled" eval '[ "$RC" = 0 ] && called "--target cosmic-greeter-built" && not_called "--target cosmic-idle-built"'
echo >> "$repo/scripts/test-cosmic-idle.py"
expect "a changed test script changes the key" [ "$(key cosmic-idle)" != "$i" ]
sed -i 's/cosmic-idle-1.12.0-2.fc45.src.rpm/cosmic-idle-1.12.0-3.fc45.src.rpm/' "$repo/Containerfile"
i2="$(key cosmic-idle)"
sed -i 's/cosmic-idle-1.12.0-3.fc45.src.rpm/cosmic-idle-1.12.0-4.fc45.src.rpm/' "$repo/Containerfile"
expect "a changed source pin changes the key" [ "$(key cosmic-idle)" != "$i2" ]

: > "$tmp/registry"; touch "$tmp/read-only"
build pr
expect "a build that can't save to the cache still succeeds" eval '[ "$RC" = 0 ] && grep -q "::warning::" <<< "$OUT" && called "^build --jobs 4"'

echo cosmic-idle-built > "$tmp/fail-build"
build pr
expect "a failed compile fails the build" eval '[ "$RC" != 0 ] && not_called "^build --jobs"'

sed -i 's|^COPY patches/cosmic-idle/ /tmp/patches/|ADD patches/cosmic-idle/ /tmp/patches/|' "$repo/Containerfile"
build pr
expect "a stage it can't track is refused" eval '[ "$RC" != 0 ] && [ ! -s "$tmp/calls" ]'

[ "$failures" -eq 0 ] || { echo "$failures test(s) failed."; exit 1; }
echo "All tests passed."
