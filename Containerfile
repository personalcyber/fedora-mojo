# Where the final stage takes the two rebuilt COSMIC programs from: by default
# the stages below that compile them. CI (scripts/build-image) points these at an
# image holding the result of an earlier build of exactly the same stage, so that
# the ~12 minutes of Rust compiling only happen when a patch, a pin or the stage
# itself changes (ADR 0013).
ARG COSMIC_GREETER_BUILT=cosmic-greeter-built
ARG COSMIC_IDLE_BUILT=cosmic-idle-built

# For every dnf run: give up on a mirror that stays under 250 kB/s for 20 seconds
# and carry on from another one. dnf's own limit is 1 kB/s, and one slow mirror
# has added 13 minutes to a build. Passed as options, so the image's own dnf
# configuration stays Fedora's.
ARG DNF_OPTS="--setopt=minrate=250k --setopt=timeout=20"

# Build-time-only stage for generating Firefox's policies.json from
# policies.yaml via the Firefox Policy Generator (personalcyber/
# firefox-policy-generator). PySide6 is a hard dependency of the package
# even for CLI-only use, so this needs a real Python environment — a
# plain python:3.12-slim image, not the Fedora bootc base (whose /usr/local
# is a symlink to /var/usrlocal, and /var isn't part of the baked image at
# all, so pip can't install there during a build). None of this — Python,
# pip, PySide6, the generator itself — ends up in the final image; only
# the one generated JSON file crosses the COPY --from= boundary below.
FROM docker.io/library/python:3.12-slim AS ffpolicy-builder
COPY requirements-ffpolicy.txt /tmp/requirements-ffpolicy.txt
RUN set -eu; \
    python3 -c "import urllib.request; urllib.request.urlretrieve('https://github.com/personalcyber/firefox-policy-generator/archive/3e1dc2925b83f7220938fc3589a4c8dfe3667645.tar.gz', '/tmp/ffpolicy.tar.gz')"; \
    echo '91991ba76a63e7c23ac320520d424bc85a96277d94c19de9a8b12b782fae2261  /tmp/ffpolicy.tar.gz' | sha256sum -c -; \
    mkdir /tmp/ffpolicy-src; \
    tar xzf /tmp/ffpolicy.tar.gz -C /tmp/ffpolicy-src --strip-components=1; \
    rm -f /tmp/ffpolicy.tar.gz; \
    pip install --quiet --no-cache-dir --require-hashes -r /tmp/requirements-ffpolicy.txt; \
    pip install --quiet --no-cache-dir --no-deps /tmp/ffpolicy-src
COPY policies.yaml /tmp/policies.yaml
# --offline skips a live HTTPS schema sync this tool does by default on
# every build — matching the pinning discipline of everything else here.
#
# The post-processing step below is a workaround for a real bug in the
# pinned commit: `generate`/`export` write the whole internal
# PolicyDocument (id/name/description/rules/values) under "policies",
# not just the flattened values — contradicting the tool's own documented
# design (docs/IMPLEMENTATION_PLAN.md shows to_policies_json() returning
# just the flattened dict). Verified directly: real Firefox policies.json
# needs policy names as *direct* children of "policies"; shipping the
# generator's raw output as-is would mean Firefox silently applies none
# of these policies at all. Worth reporting upstream.
#
# If a future bump of the pinned commit fixes the bug (flattened output
# directly under "policies"), this `d['policies']['values']` lookup will
# KeyError the build loudly rather than silently mis-shipping policies —
# that's intentional: re-check this workaround is still needed before
# updating the pin.
RUN python3 -m ffpolicy generate --offline /tmp/policies.yaml -o /tmp/raw-policies.json && \
    python3 -c "import json; d = json.load(open('/tmp/raw-policies.json')); json.dump({'policies': d['policies']['values']}, open('/tmp/policies.json', 'w'), indent=2, sort_keys=True)"

# Build-time-only stage that rebuilds cosmic-greeter-daemon from the exact
# source Fedora 45 ships (dnf download --source), so the final image's binary
# is a drop-in replacement carrying our FreeIPA/exclusion patch on top —
# see docs/superpowers/plans/2026-11-30-cosmic-greeter-daemon-findings.md for
# why enumeration lives in GreeterProxy::get_user_data(), not AccountsService
# D-Bus as initially assumed.
#
# The same stage also rebuilds the `cosmic-greeter` frontend binary (login
# screen + lock screen) with patches/cosmic-greeter/ applied on top: the
# stock 1.12.0 lock screen keeps the last password in its prompt after an
# unlock and shows it again (and lets Enter re-submit it) on the next lock,
# e.g. after suspend — see issue #45 and ADR 0005 — and it can't unlock with a
# fingerprint or a PIN, see issue #44 and ADR 0007. Daemon patches are applied
# first, then frontend patches; each set is counted separately so the final
# stage can prove both landed.
#
# The frontend's build.rs asks git for VERGEN_GIT_SHA/VERGEN_GIT_COMMIT_DATE
# (shown by `cosmic-greeter --version`) unless they are set, and the SRPM
# tarball has no .git, so they are pinned below to upstream's epoch-1.12.0
# tag commit. Bump them with the SRPM pin.
#
# The SRPM is checksum-pinned to the exact NEVRA this image's base
# (quay.io/fedora-ostree-desktops/cosmic-atomic:45) ships — verified
# directly, both match cosmic-greeter-1.12.0-1.fc45. If Fedora ships a newer
# build before this pin is bumped, the checksum check below fails the build
# loudly rather than silently rebuilding against a mismatched version.
#
# Built from the workspace root (not `daemon/` alone): the daemon crate's
# Cargo.toml uses `workspace = true` dependencies, so standalone resolution
# would fail; `-p cosmic-greeter-daemon` still compiles only the daemon's own
# dependency subgraph, not the GUI frontend's (libcosmic, iced, iCU, etc.).
# `vendor-config-1.12.0.toml` (Fedora's own vendored-deps config, from the
# same SRPM) is installed as `.cargo/config.toml` so cargo resolves from the
# bundled `vendor/` tree instead of the network — this build has no
# guaranteed network access inside the cargo step itself.
FROM registry.fedoraproject.org/fedora:45 AS cosmic-greeter-builder
ARG DNF_OPTS
RUN dnf $DNF_OPTS install -y dnf-plugins-core rpmdevtools cargo rust pkgconf-pkg-config \
      gcc gcc-c++ systemd-devel dbus-devel libinput-devel \
      clang-devel pam-devel libxkbcommon-devel libdav1d-devel wayland-devel && dnf clean all
COPY patches/cosmic-greeter-daemon/ /tmp/patches/
COPY patches/cosmic-greeter/ /tmp/patches-frontend/
RUN set -eu; \
    cd /tmp; \
    dnf $DNF_OPTS download --source cosmic-greeter-1.12.0-1.fc45; \
    echo '24ee4635f1749348128b02d9670ab021e1868a1a00b0fa22ba9c73e45c1c1ba6  cosmic-greeter-1.12.0-1.fc45.src.rpm' | sha256sum -c -; \
    mkdir extracted && cd extracted; \
    rpm2cpio ../cosmic-greeter-1.12.0-1.fc45.src.rpm | cpio -idm; \
    mkdir src; \
    tar xzf cosmic-greeter-1.12.0.tar.gz -C src --strip-components=1; \
    tar xzf vendor-1.12.0.tar.gz -C src; \
    mkdir -p src/.cargo; \
    cp vendor-config-1.12.0.toml src/.cargo/config.toml; \
    cd src; \
    patch_count=0; \
    for p in /tmp/patches/*.patch; do [ -e "$p" ] || continue; patch -p1 --no-backup-if-mismatch --fuzz=0 < "$p"; patch_count=$((patch_count + 1)); done; \
    mkdir -p /out; \
    echo "$patch_count" > /out/cosmic-greeter-daemon-patch-count.txt; \
    frontend_patch_count=0; \
    for p in /tmp/patches-frontend/*.patch; do [ -e "$p" ] || continue; patch -p1 --no-backup-if-mismatch --fuzz=0 < "$p"; frontend_patch_count=$((frontend_patch_count + 1)); done; \
    echo "$frontend_patch_count" > /out/cosmic-greeter-patch-count.txt; \
    export VERGEN_GIT_SHA=d01786a53f82e1f1ad1fa9ca1634f0a4906fd84c VERGEN_GIT_COMMIT_DATE=2026-11-24; \
    cargo test --release --offline -p cosmic-greeter-daemon -p cosmic-greeter --lib --bin cosmic-greeter-daemon; \
    cargo build --release --offline -p cosmic-greeter-daemon -p cosmic-greeter; \
    cp target/release/cosmic-greeter-daemon target/release/cosmic-greeter /out/; \
    sha256sum /out/cosmic-greeter-daemon | cut -d' ' -f1 > /out/cosmic-greeter-daemon.sha256; \
    sha256sum /out/cosmic-greeter | cut -d' ' -f1 > /out/cosmic-greeter.sha256; \
    rm -rf /tmp/extracted
# Only the results, so there is little to store and fetch. (The build tree is
# deleted above because podman takes a minute to store it as a layer.)
FROM scratch AS cosmic-greeter-built
COPY --from=cosmic-greeter-builder /out/ /

# Build-time-only stage that rebuilds cosmic-idle (turns the screen off when
# idle, then locks) with patches/cosmic-idle/ applied: the stock 1.12.0 lets an
# app that asked to keep the screen on (a playing video) keep it on, or turn it
# back on, while the session is locked. See ADR 0011. Same approach as the
# cosmic-greeter stage above: Fedora's exact SRPM, checksum-pinned, built
# offline from its vendored crates. The test runs the new binary against a
# mock compositor.
FROM registry.fedoraproject.org/fedora:45 AS cosmic-idle-builder
ARG DNF_OPTS
RUN dnf $DNF_OPTS install -y dnf-plugins-core rpmdevtools cargo rust pkgconf-pkg-config \
      gcc libxkbcommon-devel wayland-devel python3 dbus-daemon glib2 && dnf clean all
COPY patches/cosmic-idle/ /tmp/patches/
COPY scripts/test-cosmic-idle.py /tmp/test-cosmic-idle.py
RUN set -eu; \
    cd /tmp; \
    dnf $DNF_OPTS download --source cosmic-idle-1.12.0-2.fc45; \
    echo '9bcb281471f29bccc775db0afdbded8689e63a16c95e417a042cd7d32e57762f  cosmic-idle-1.12.0-2.fc45.src.rpm' | sha256sum -c -; \
    mkdir extracted && cd extracted; \
    rpm2cpio ../cosmic-idle-1.12.0-2.fc45.src.rpm | cpio -idm; \
    mkdir src; \
    tar xzf cosmic-idle-1.12.0.tar.gz -C src --strip-components=1; \
    tar xzf vendor-1.12.0.tar.gz -C src; \
    mkdir -p src/.cargo; \
    cp vendor-config-1.12.0.toml src/.cargo/config.toml; \
    cd src; \
    patch_count=0; \
    for p in /tmp/patches/*.patch; do [ -e "$p" ] || continue; patch -p1 --no-backup-if-mismatch --fuzz=0 < "$p"; patch_count=$((patch_count + 1)); done; \
    [ "$patch_count" -eq 1 ] || { echo "Expected exactly 1 patch applied to cosmic-idle, got $patch_count — a patch is missing or an extra one was added without updating this check."; exit 1; }; \
    cargo build --release --offline; \
    python3 /tmp/test-cosmic-idle.py target/release/cosmic-idle; \
    mkdir -p /out; \
    cp target/release/cosmic-idle /out/; \
    sha256sum /out/cosmic-idle | cut -d' ' -f1 > /out/cosmic-idle.sha256; \
    rm -rf /tmp/extracted
FROM scratch AS cosmic-idle-built
COPY --from=cosmic-idle-builder /out/ /

FROM ${COSMIC_GREETER_BUILT} AS cosmic-greeter
FROM ${COSMIC_IDLE_BUILT} AS cosmic-idle

FROM quay.io/fedora-ostree-desktops/cosmic-atomic:45

LABEL org.opencontainers.image.title="fedora-mojo" \
      org.opencontainers.image.description="Custom Fedora Atomic build with FreeIPA"

ARG DNF_OPTS
# Everything from Fedora's own repositories, in one transaction: each further
# `dnf install` downloads the 75 MB of repository metadata again. The last two
# lines are for the fingerprint, laptop power and tablet mode sections below.
RUN dnf $DNF_OPTS install -y just dmidecode tpm2-tss cryptsetup freeipa-client git alsa-sof-firmware alsa-ucm tailscale julietaula-montserrat-fonts plymouth-plugin-script libatomic make gcc gcc-c++ \
      fprintd fprintd-pam powertop thermald \
      cosmic-osk cosmic-randr iio-sensor-proxy libinput-utils && dnf clean all

# Replace the stock cosmic-greeter-daemon with our rebuild (FreeIPA listing +
# local-user exclusion patch, see docs/superpowers/plans/2026-11-30-cosmic-greeter-daemon-findings.md,
# and a domain user's own theme and wallpaper on the login screen, see ADR 0008),
# and the stock cosmic-greeter frontend with our rebuild (lock screen clears
# the password field on lock, unlock and sleep, see issue #45 / ADR 0005, and
# unlocks with a fingerprint or PIN, see issue #44 / ADR 0007).
# Both come from the same pinned SRPM, so the version guard below covers both.
#
# Guards against a silent downgrade: the builder stage is pinned to
# cosmic-greeter-1.12.0-1.fc45's SRPM, but this final stage's base image tag
# (quay.io/fedora-ostree-desktops/cosmic-atomic:45) is a moving target — if
# Fedora ships a newer cosmic-greeter build under that same "45" tag before
# the builder pin is bumped, blindly overwriting the stock binary would
# silently *downgrade* the running daemon to the older pinned source. The
# version check below fails the build loudly instead; bump both pins
# together when Fedora updates cosmic-greeter.
#
# The sha256 sidecar (installed next to the binary, not under /usr/bin) lets
# scripts/validate-image.sh prove the binary running on a booted image is
# actually this rebuild — there is no --version flag to check (confirmed: no
# CLI arg parsing at all in daemon/src/main.rs). Captured before the COPY so
# the post-COPY check can also prove an actual replacement happened, not
# just a self-consistent-with-itself hash (comparing against a hash baked in
# the same build step this binary came from would be tautological on its
# own).
RUN set -eu; \
    rpm -q --qf '%{VERSION}-%{RELEASE}' cosmic-greeter > /tmp/cosmic-greeter-stock-version.txt; \
    test -s /tmp/cosmic-greeter-stock-version.txt; \
    sha256sum /usr/bin/cosmic-greeter-daemon | cut -d' ' -f1 > /tmp/cosmic-greeter-daemon-stock.sha256; \
    test -s /tmp/cosmic-greeter-daemon-stock.sha256; \
    sha256sum /usr/bin/cosmic-greeter | cut -d' ' -f1 > /tmp/cosmic-greeter-stock.sha256; \
    test -s /tmp/cosmic-greeter-stock.sha256
COPY --from=cosmic-greeter /cosmic-greeter-daemon /usr/bin/cosmic-greeter-daemon
COPY --from=cosmic-greeter /cosmic-greeter-daemon.sha256 /usr/share/fedora-mojo/cosmic-greeter-daemon.sha256
COPY --from=cosmic-greeter /cosmic-greeter-daemon-patch-count.txt /tmp/cosmic-greeter-daemon-patch-count.txt
COPY --from=cosmic-greeter /cosmic-greeter /usr/bin/cosmic-greeter
COPY --from=cosmic-greeter /cosmic-greeter.sha256 /usr/share/fedora-mojo/cosmic-greeter.sha256
COPY --from=cosmic-greeter /cosmic-greeter-patch-count.txt /tmp/cosmic-greeter-patch-count.txt
RUN set -eu; \
    patch_count="$(cat /tmp/cosmic-greeter-daemon-patch-count.txt)"; \
    [ "$patch_count" -eq 4 ] || { echo "Expected exactly 4 patches applied to cosmic-greeter-daemon, got $patch_count — a patch is missing or an extra one was added without updating this check."; exit 1; }; \
    rm -f /tmp/cosmic-greeter-daemon-patch-count.txt; \
    frontend_patch_count="$(cat /tmp/cosmic-greeter-patch-count.txt)"; \
    [ "$frontend_patch_count" -eq 2 ] || { echo "Expected exactly 2 patches applied to the cosmic-greeter frontend, got $frontend_patch_count — a patch is missing or an extra one was added without updating this check."; exit 1; }; \
    rm -f /tmp/cosmic-greeter-patch-count.txt; \
    stock_version="$(cat /tmp/cosmic-greeter-stock-version.txt)"; \
    [ -n "$stock_version" ] || { echo "stock cosmic-greeter version capture was empty"; exit 1; }; \
    [ "$stock_version" = "1.12.0-1.fc45" ] || { echo "Base image ships cosmic-greeter $stock_version, builder stage is pinned to 1.12.0-1.fc45 — bump both pins together before overwriting, to avoid a silent downgrade."; exit 1; }; \
    test -f /usr/bin/cosmic-greeter-daemon; \
    expected="$(cat /usr/share/fedora-mojo/cosmic-greeter-daemon.sha256)"; \
    [ -n "$expected" ] || { echo "builder-stage checksum sidecar was empty"; exit 1; }; \
    actual="$(sha256sum /usr/bin/cosmic-greeter-daemon | cut -d' ' -f1)"; \
    [ "$expected" = "$actual" ] || { echo "cosmic-greeter-daemon checksum mismatch after COPY"; exit 1; }; \
    stock="$(cat /tmp/cosmic-greeter-daemon-stock.sha256)"; \
    [ -n "$stock" ] || { echo "stock cosmic-greeter-daemon checksum capture was empty"; exit 1; }; \
    [ "$actual" != "$stock" ] || { echo "cosmic-greeter-daemon binary is identical to the stock one — rebuild/COPY did not actually replace it"; exit 1; }; \
    grep -q '/etc/cosmic-greeter-mojo.toml' /usr/bin/cosmic-greeter-daemon || { echo "cosmic-greeter-daemon binary has no mojo-config marker — the fork patch did not actually land in this binary"; exit 1; }; \
    grep -q 'org.freedesktop.sssd.infopipe' /usr/bin/cosmic-greeter-daemon || { echo "cosmic-greeter-daemon binary has no FreeIPA/InfoPipe marker — patch 0003 did not actually land in this binary"; exit 1; }; \
    grep -q 'not loading settings for domain user' /usr/bin/cosmic-greeter-daemon || { echo "cosmic-greeter-daemon binary has no domain-user theme marker — patch 0004 did not actually land in this binary"; exit 1; }; \
    expected_fe="$(cat /usr/share/fedora-mojo/cosmic-greeter.sha256)"; \
    [ -n "$expected_fe" ] || { echo "builder-stage cosmic-greeter checksum sidecar was empty"; exit 1; }; \
    actual_fe="$(sha256sum /usr/bin/cosmic-greeter | cut -d' ' -f1)"; \
    [ "$expected_fe" = "$actual_fe" ] || { echo "cosmic-greeter checksum mismatch after COPY"; exit 1; }; \
    stock_fe="$(cat /tmp/cosmic-greeter-stock.sha256)"; \
    [ -n "$stock_fe" ] || { echo "stock cosmic-greeter checksum capture was empty"; exit 1; }; \
    [ "$actual_fe" != "$stock_fe" ] || { echo "cosmic-greeter binary is identical to the stock one — rebuild/COPY did not actually replace it"; exit 1; }; \
    grep -q 'clearing typed password' /usr/bin/cosmic-greeter || { echo "cosmic-greeter binary has no lock-screen password-clearing marker — patches/cosmic-greeter/0001 did not actually land in this binary"; exit 1; }; \
    grep -q 'cosmic-greeter-fingerprint' /usr/bin/cosmic-greeter || { echo "cosmic-greeter binary has no fingerprint/PIN unlock marker — patches/cosmic-greeter/0002 did not actually land in this binary"; exit 1; }; \
    for b in cosmic-greeter-daemon cosmic-greeter; do \
      libs="$(ldd "/usr/bin/$b")"; \
      ! grep 'not found' <<< "$libs" || { echo "$b needs a library this image doesn't have"; exit 1; }; \
    done; \
    rm -f /tmp/cosmic-greeter-stock-version.txt /tmp/cosmic-greeter-daemon-stock.sha256 /tmp/cosmic-greeter-stock.sha256

# Replace the stock cosmic-idle with our rebuild, so apps can't keep the screen
# on while the session is locked (ADR 0011). The version check guards against a
# silent downgrade, like the cosmic-greeter one above: when Fedora ships a newer
# cosmic-idle, bump the builder pin, or drop the patch if it has the fix.
RUN set -eu; \
    stock_version="$(rpm -q --qf '%{VERSION}-%{RELEASE}' cosmic-idle)"; \
    [ "$stock_version" = "1.12.0-2.fc45" ] || { echo "Base image ships cosmic-idle $stock_version, builder stage is pinned to 1.12.0-2.fc45 — bump both pins together before overwriting, to avoid a silent downgrade."; exit 1; }
COPY --from=cosmic-idle /cosmic-idle /usr/bin/cosmic-idle
COPY --from=cosmic-idle /cosmic-idle.sha256 /usr/share/fedora-mojo/cosmic-idle.sha256
RUN set -eu; \
    [ "$(sha256sum /usr/bin/cosmic-idle | cut -d' ' -f1)" = "$(cat /usr/share/fedora-mojo/cosmic-idle.sha256)" ] || { echo "cosmic-idle checksum mismatch after COPY"; exit 1; }; \
    libs="$(ldd /usr/bin/cosmic-idle)"; \
    ! grep 'not found' <<< "$libs" || { echo "cosmic-idle needs a library this image doesn't have"; exit 1; }; \
    grep -q 'output added while the screen is off' /usr/bin/cosmic-idle || { echo "cosmic-idle binary has no patch marker — patches/cosmic-idle/0001 did not actually land in this binary"; exit 1; }

# Fingerprint and PIN unlock for the lock screen only (issue #44, ADR 0007).
# The patched lock screen (patches/cosmic-greeter/0002) asks PAM through two
# services of its own: cosmic-greeter-unlock (password, or the user's PIN via
# pin-auth) and cosmic-greeter-fingerprint (pam_fprintd), run side by side.
# The login screen keeps the stock "cosmic-greeter" service and the password,
# because only the password unlocks the keyring and gets a Kerberos ticket.
# Nothing here touches system-auth/password-auth or authselect, so sudo, su,
# sshd and polkit are unchanged, and `ipa-client-install` re-selecting the
# authselect profile can't undo it. Enrollment data lives in /var/lib/fprint
# (fprintd) and the user's home (PIN), both kept across bootc upgrades.
COPY conf/pam.d/cosmic-greeter-unlock conf/pam.d/cosmic-greeter-fingerprint /etc/pam.d/
COPY scripts/pin-auth /usr/libexec/fedora-mojo/pin-auth
RUN set -eu; \
    chmod 0644 /etc/pam.d/cosmic-greeter-unlock /etc/pam.d/cosmic-greeter-fingerprint; \
    chmod 0755 /usr/libexec/fedora-mojo/pin-auth; \
    test -f /usr/lib64/security/pam_fprintd.so; \
    test -f /usr/lib64/security/pam_exec.so; \
    test -f /etc/pam.d/password-auth; \
    python3 -I -c 'import hashlib; hashlib.scrypt(b"0", salt=b"0", n=2**14, r=8, p=1, maxmem=64*1024*1024)'; \
    for f in /etc/pam.d/cosmic-greeter /usr/lib/pam.d/cosmic-greeter /etc/greetd/cosmic-greeter.toml /usr/share/greetd/cosmic-greeter.toml; do \
      if [ -f "$f" ]; then echo "== $f (stock, for the build log)"; cat "$f"; fi; \
    done; \
    echo "authselect: $(authselect current 2>&1 | tr '\n' ' ' || true)"

# Shipped default for the fork's own config (see conf/cosmic-greeter-mojo/
# for the keys this is admin-editable TOML, not greetd's own
# /etc/greetd/cosmic-greeter.toml, which is unrelated — see
# docs/superpowers/plans/2026-11-30-cosmic-greeter-daemon-findings.md).
COPY conf/cosmic-greeter-mojo/cosmic-greeter-mojo.toml /etc/cosmic-greeter-mojo.toml

# Brand the boot splash: a script-based Plymouth theme showing the
# Fedora Mojo spark mark (pulsing) and wordmark, set as the default and
# baked into the initramfs via -R so it's visible from early boot, not
# just after the root filesystem is mounted.
COPY conf/plymouth/fedora-mojo/fedora-mojo.plymouth /usr/share/plymouth/themes/fedora-mojo/fedora-mojo.plymouth
COPY conf/plymouth/fedora-mojo/fedora-mojo.script /usr/share/plymouth/themes/fedora-mojo/fedora-mojo.script
COPY assets/logo-mark.png /usr/share/plymouth/themes/fedora-mojo/logo-mark.png
RUN plymouth-set-default-theme -R fedora-mojo

# Enabled, not started: tailscaled must be running to accept `tailscale up`
# on a booted system, but the image build itself has no live network
# namespace to join a tailnet into, and joining is a per-machine decision
# the image shouldn't make for the user.
RUN systemctl enable tailscaled

# Laptop power management, baked into the image (not layered per machine).
# Each setting has exactly one owner, so the tools can't fight (ADR 0006):
# - tuned (via tuned-ppd, from the base image) is the only tuning daemon: CPU
#   governor/EPP/boost, platform profile, SATA ALPM, audio power save. It
#   serves the power-profiles-daemon D-Bus API that COSMIC uses, so
#   power-profiles-daemon, TLP and auto-cpufreq are never installed; the
#   check below fails the build if any of them shows up.
# - thermald owns thermal limits only (Intel). It is enabled, and its
#   drop-in skips it on non-Intel CPUs and in VMs.
# - powertop is a diagnostic tool only. Its packaged --auto-tune service is
#   masked: it would rewrite USB/PCIe/SATA power settings behind tuned's back
#   (and USB autosuspend can break input devices).
# - upower (base image) owns battery charge thresholds, set per machine with
#   `ujust battery-limit`. upower 1.91 prefers whatever the kernel already
#   holds to its hwdb CHARGE_LIMIT and never re-applies after resume, so a
#   helper writes the same ujust values before upower starts and after every
#   resume, only while upower's limit is turned on (issue #51, ADR 0009).
# Bluetooth is installed but off by default; enable on demand with
# `systemctl enable --now bluetooth`. CPU clock caps are NOT set here: see
# the BIOS note in README.md.
COPY conf/systemd/system/thermald.service.d/10-fedora-mojo-intel-only.conf /usr/lib/systemd/system/thermald.service.d/10-fedora-mojo-intel-only.conf
COPY scripts/charge-limit /usr/libexec/fedora-mojo/charge-limit
COPY conf/systemd/system/fedora-mojo-charge-limit.service /usr/lib/systemd/system/fedora-mojo-charge-limit.service
COPY conf/systemd/system-sleep/fedora-mojo-charge-limit /usr/lib/systemd/system-sleep/fedora-mojo-charge-limit
RUN set -eu; \
    rpm -q powertop thermald tuned tuned-ppd upower; \
    for p in power-profiles-daemon tlp auto-cpufreq; do \
      if rpm -q "$p" > /dev/null 2>&1; then echo "$p is installed but conflicts with tuned-ppd"; exit 1; fi; \
    done; \
    systemctl disable bluetooth.service; \
    systemctl enable thermald.service; \
    systemctl mask powertop.service; \
    chmod 0755 /usr/libexec/fedora-mojo/charge-limit /usr/lib/systemd/system-sleep/fedora-mojo-charge-limit; \
    systemctl enable fedora-mojo-charge-limit.service

# Tablet mode on 2-in-1 convertibles (issue #55, ADR 0010). libinput, inside
# cosmic-comp, already turns the built-in keyboard, touchpad and pointing
# stick off while the kernel's SW_TABLET_MODE switch is on (USB and Bluetooth
# ones keep working), and COSMIC has its own on-screen keyboard (cosmic-osk,
# started by cosmic-session, with a keyboard button on the login and lock
# screens). This adds what COSMIC 1.12 lacks:
# - a system helper that follows the switch and publishes it in /run; on
#   Chromebooks whose EC reports a lid angle but no switch, it makes the
#   switch itself (uinput) so libinput still turns the keyboard off;
# - a user helper that, in tablet mode only, turns on cosmic-osk's "show on
#   text input" setting and rotates the built-in screen with the
#   accelerometer (iio-sensor-proxy + cosmic-randr), and undoes both after;
# - `ujust tablet-mode` to show what a machine reports, or turn it off.
# Nothing runs on laptops without a tablet-mode switch or lid angle sensor.
# libinput-utils is for diagnosing switches and quirks on a machine
# (`sudo libinput debug-events`, `libinput quirks list`).
COPY scripts/tablet-mode /usr/libexec/fedora-mojo/tablet-mode
COPY conf/systemd/system/fedora-mojo-tablet-mode.service /usr/lib/systemd/system/fedora-mojo-tablet-mode.service
COPY conf/systemd/user/fedora-mojo-tablet-mode.path conf/systemd/user/fedora-mojo-tablet-mode.service /usr/lib/systemd/user/
COPY conf/udev/rules.d/80-fedora-mojo-tablet-mode.rules /usr/lib/udev/rules.d/80-fedora-mojo-tablet-mode.rules
COPY conf/libinput/tablet-mode-off.quirks /usr/share/fedora-mojo/tablet-mode-off.quirks
RUN set -eu; \
    for b in cosmic-osk cosmic-randr monitor-sensor libinput; do command -v "$b" > /dev/null || { echo "$b missing"; exit 1; }; done; \
    chmod 0755 /usr/libexec/fedora-mojo/tablet-mode; \
    chmod 0644 /usr/lib/systemd/system/fedora-mojo-tablet-mode.service /usr/lib/systemd/user/fedora-mojo-tablet-mode.path \
      /usr/lib/systemd/user/fedora-mojo-tablet-mode.service /usr/lib/udev/rules.d/80-fedora-mojo-tablet-mode.rules \
      /usr/share/fedora-mojo/tablet-mode-off.quirks; \
    systemctl enable fedora-mojo-tablet-mode.service; \
    systemctl --global enable fedora-mojo-tablet-mode.path

# Chromebook-specific ALSA UCM profiles not yet upstreamed into alsa-ucm-conf,
# pinned to an exact commit (tag 0.8's SHA — a git tag ref is not immutable,
# unlike a commit SHA). Everything must land under ucm2/conf.d/ — alsa-lib's
# resolver has the legacy flat ucm2/<name>/ lookup disabled by default
# (Define.V2Name "" in ucm.conf), so a flat copy is silently inert.
# Only sof-glkda7219ma is taken from overrides/: the rest (avs_*) target the
# AVS driver, which this image's forced SOF dsp_driver setting never loads.
# `-n` (no-clobber) is deliberate: codecs/hda/ in this overlay collides with
# alsa-ucm's own codecs/hda/, and a plain `cp -r` overwrites it in place —
# which, because alsa-ucm ships many files as hardlinks to shared content,
# silently corrupted an unrelated board's config (verified directly: a stray
# cp -r here rewrote /usr/share/alsa/ucm2/Intel/sof-glkda7219max/
# sof-glkda7219max.conf to generic stub content). -n guarantees we only ever
# add new files, never touch anything alsa-ucm already owns.
#
# `set -e` makes the whole script fail-fast on any step (mkdir/git/cp/test),
# which earlier && / ; mixing in this RUN did not do: if git fetch or a cp
# failed, execution could still reach past it via the trailing ; statements
# and the overall RUN could exit 0 anyway, silently shipping an image
# without the overlay. The rpm -V capture is the one expected exception —
# it always exits nonzero whenever any verify difference exists, including
# the harmless T-only ones container layering always produces — so its
# `|| true` lives *inside* the command substitution, neutralizing just that
# one expected nonzero exit without weakening set -e for anything else. The
# explicit `test -f` afterward independently proves the override landed.
RUN set -eu; \
    mkdir /tmp/alsa-ucm-conf-cros; \
    cd /tmp/alsa-ucm-conf-cros; \
    git init -q; \
    git fetch --depth 1 -q https://github.com/WeirdTreeThing/alsa-ucm-conf-cros a4e92135fd49e669b5ce096439289e05e25ae90c; \
    git checkout -q FETCH_HEAD; \
    cp -rn /tmp/alsa-ucm-conf-cros/ucm2/. /usr/share/alsa/ucm2/; \
    cp -rn /tmp/alsa-ucm-conf-cros/overrides/sof-glkda7219ma /usr/share/alsa/ucm2/conf.d/; \
    cd /; \
    rm -rf /tmp/alsa-ucm-conf-cros; \
    test -f /usr/share/alsa/ucm2/conf.d/sof-glkda7219ma/HiFi.conf; \
    rpm -q alsa-ucm > /dev/null; \
    raw="$(rpm -V alsa-ucm 2>&1 || true)"; \
    bad="$(printf '%s\n' "$raw" | grep -v '^\.\{7\}T\. ' || true)"; \
    [ -n "$raw" ] && [ -z "$bad" ] || { echo "alsa-ucm integrity check failed. Raw output: $raw"; exit 1; }

COPY conf/modprobe.d/inteldspcfg.conf /etc/modprobe.d/inteldspcfg.conf

# RPM Fusion for full ffmpeg + both Intel VAAPI drivers, per ADR-0001: a
# deliberate licensing trade-off accepted for complete codec/hardware-decode
# coverage across legacy (i965) and modern (iHD) Intel graphics.
#
# The release RPMs are checksum-pinned (matching the base image's own fixed
# "45" tag) before dnf ever touches them — there's no prior trust to check
# a GPG signature against the first time, since installing these IS what
# establishes that trust for everything RPM Fusion ships afterward.
#
# --allowerasing lets dnf remove whatever it needs to resolve the
# ffmpeg-free -> ffmpeg conflict. Rather than just document the expected
# removal set, this enforces it: diffs the full installed-package list
# before/after and fails the build if anything beyond ffmpeg-free's own 7
# split libraries (plus ffmpeg-free itself) gets removed.
#
# The ffmpeg swap and the two Intel VAAPI driver installs are one dnf
# transaction, not two: both only need RPM Fusion's repos (already
# configured by the release-RPM install above), so there's no ordering
# dependency forcing them apart, and combining them avoids a second
# repo-metadata resolution pass. (A plain `dnf install ffmpeg ... \
# --allowerasing` achieves the same conflict-driven removal as `dnf swap`
# would, since `swap` doesn't accept more than one install_spec — verified
# directly that the removed-package set is identical either way.)
#
# The repos are disabled (not removed) immediately after use, so a later
# `dnf`/`bootc` operation can't silently pull more from RPM Fusion without
# deliberately re-enabling it — the packages already installed stay put.
RUN set -eu; \
    curl -fsSL -o /tmp/rpmfusion-free.rpm https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-45.noarch.rpm; \
    echo '6f7f61e77f94f52ff46cd4ecf95302ff4f4409433e8b309eed267249c9f5ab75  /tmp/rpmfusion-free.rpm' | sha256sum -c -; \
    curl -fsSL -o /tmp/rpmfusion-nonfree.rpm https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-45.noarch.rpm; \
    echo 'cb9f9b90d42d19f68aef72b2ebeb5a50899ec0f6ec03a5eb55c0778812a33cbe  /tmp/rpmfusion-nonfree.rpm' | sha256sum -c -; \
    dnf $DNF_OPTS install -y /tmp/rpmfusion-free.rpm /tmp/rpmfusion-nonfree.rpm; \
    rm -f /tmp/rpmfusion-free.rpm /tmp/rpmfusion-nonfree.rpm; \
    rpm -qa --qf '%{NAME}\n' | sort > /tmp/pkgs-before.txt; \
    dnf $DNF_OPTS install -y ffmpeg intel-media-driver libva-intel-driver --allowerasing; \
    rpm -qa --qf '%{NAME}\n' | sort > /tmp/pkgs-after.txt; \
    removed="$(comm -23 /tmp/pkgs-before.txt /tmp/pkgs-after.txt)"; \
    rm -f /tmp/pkgs-before.txt /tmp/pkgs-after.txt; \
    allowed_sorted="$(printf '%s\n' ffmpeg-free libavcodec-free libavdevice-free libavfilter-free libavformat-free libavutil-free libswresample-free libswscale-free | sort)"; \
    removed_sorted="$(printf '%s\n' "$removed" | sort)"; \
    if [ "$removed_sorted" != "$allowed_sorted" ]; then \
      echo "Unexpected package removal during ffmpeg swap. Removed: $removed"; \
      exit 1; \
    fi; \
    dnf config-manager disable rpmfusion-free rpmfusion-free-updates rpmfusion-nonfree rpmfusion-nonfree-updates; \
    dnf clean all

# FlatPark (https://flatpark.org/docs/users/setup/) repo file, shipped with the
# image (it embeds FlatPark's signing key; re-fetch it from
# https://dl.flatpark.org/flatpark.flatpakrepo if they rotate the key). A boot
# service adds the remote on machines that were installed before it existed,
# since /var/lib/flatpak is not rewritten by `bootc upgrade`.
COPY conf/flatpak/flatpark.flatpakrepo /usr/share/fedora-mojo/flatpark.flatpakrepo
COPY conf/systemd/system/fedora-mojo-flatpak-remotes.service /usr/lib/systemd/system/
RUN systemctl enable fedora-mojo-flatpak-remotes.service

# Gear Lever (AppImage desktop integration) and Flatseal (per-app Flatpak
# permission management), both only officially distributed via Flathub. The
# FlatPark remote (signed) is added alongside Flathub so ArtCraft apps
# (https://flatpark.org/collections/artcraft/) can be installed from the
# software store; none are preinstalled.
# Pinned to specific commits (captured via `flatpak remote-info`), same as
# every other external fetch in this file — `flatpak update --commit=` is
# the verified way to pin, since `flatpak install <ref> <commit>` rejects a
# raw commit hash as an invalid app id. Both apps share the
# org.gnome.Platform//50 runtime, which is pinned the same way.
# The app pins run first with --no-deps, then the runtime pin: `flatpak
# update <app>` otherwise also updates the app's runtime to Flathub's
# latest, which silently undid the earlier runtime pin and failed the
# show-commit check below once Flathub published a newer GNOME 50 runtime.
#
# The runtime is installed by name and the apps with --no-deps, because the
# install fetches each app's newest release before it is pinned. When that
# release has moved to a newer runtime (Flatseal to GNOME 51), the newer
# runtime would be installed too and stay behind, failing the closed-set check.
# Installing a runtime by name also makes flatpak keep it forever; `flatpak pin
# --remove` undoes that, so machines can clean it up once no app needs it.
#
# Installing the runtime also transitively pulls in GL/VAAPI/codec runtime
# extensions. VAAPI.Intel is only auto-pulled when the build host has an
# Intel GPU (download-if=have-intel-gpu), so CI runners skip it; it is
# installed explicitly so the result is host-independent. The extensions (org.freedesktop.Platform.*), each commit-pinned and verified
# the same way as the apps. The closed-set check below is still kept on
# top of that: it's what catches an entirely unexpected extra ref showing
# up, which per-ref commit pins alone wouldn't notice.
#
# The initial `install` necessarily runs whatever is current on Flathub
# before the pin can be applied — there's no way around that TOFU window
# for a system that's never installed these refs before. What closes the
# gap is the explicit `[ = ]` verification after pinning: if the deployed
# commit doesn't match, `set -eu` fails the whole build rather than
# silently shipping an unverified version.
#
# The flathub and flatpark remotes are deliberately left enabled afterward, unlike
# RPM Fusion: this repo's own spec calls for Flathub to be a persistent,
# explicitly-configured remote available to end users (that's the whole
# point of this ticket), not a one-time build-time-only source the way
# RPM Fusion is.
RUN set -eu; \
    flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo; \
    flatpak remote-add --if-not-exists flatpark /usr/share/fedora-mojo/flatpark.flatpakrepo; \
    flatpak install -y --system flathub org.gnome.Platform//50 org.freedesktop.Platform.VAAPI.Intel//25.08; \
    flatpak pin --system --remove runtime/org.gnome.Platform/x86_64/50; \
    flatpak install -y --system --no-deps flathub it.mijorus.gearlever com.github.tchx84.Flatseal; \
    flatpak update -y --system --no-deps --commit=76f4b07aefffc823b3605f9ce11fb9bb9b8beb36e6082ad390408bc7ec778835 it.mijorus.gearlever; \
    flatpak update -y --system --no-deps --commit=ef9fe38e9cb96c170ea579fe1bbf8c76011255d4962d7fc4b3aa4e0a6063f8ae com.github.tchx84.Flatseal; \
    flatpak update -y --system --commit=ac43a2a40ddb855048f7d8e42c1cfd6ae2d0ad7d88b09939f5dc371a3735f464 org.gnome.Platform//50; \
    flatpak update -y --system --commit=faea141e54b9c74e75d571e3b001d6a80f2b6757221fd8f29b937ff2486ee2b9 org.freedesktop.Platform.GL.default//25.08; \
    flatpak update -y --system --commit=ea550d0bdbaa416e3b9dbd51a55f5f73612e7c3fe9b1d3733791ed4004f3020b org.freedesktop.Platform.GL.default//25.08-extra; \
    flatpak update -y --system --commit=f68c296a49c549b75e104104d9e602b8d2992ccb94a9c3482a40b09e6d6492d7 org.freedesktop.Platform.VAAPI.Intel//25.08; \
    flatpak update -y --system --commit=3bf3b955b0227dc63cc89d9b450a03559cf0700b6e04eeb08964d39642dc58ad org.freedesktop.Platform.codecs-extra//25.08-extra; \
    [ "$(flatpak info --system --show-commit org.gnome.Platform//50)" = "ac43a2a40ddb855048f7d8e42c1cfd6ae2d0ad7d88b09939f5dc371a3735f464" ]; \
    [ "$(flatpak info --system --show-commit it.mijorus.gearlever)" = "76f4b07aefffc823b3605f9ce11fb9bb9b8beb36e6082ad390408bc7ec778835" ]; \
    [ "$(flatpak info --system --show-commit com.github.tchx84.Flatseal)" = "ef9fe38e9cb96c170ea579fe1bbf8c76011255d4962d7fc4b3aa4e0a6063f8ae" ]; \
    [ "$(flatpak info --system --show-commit org.freedesktop.Platform.GL.default//25.08)" = "faea141e54b9c74e75d571e3b001d6a80f2b6757221fd8f29b937ff2486ee2b9" ]; \
    [ "$(flatpak info --system --show-commit org.freedesktop.Platform.GL.default//25.08-extra)" = "ea550d0bdbaa416e3b9dbd51a55f5f73612e7c3fe9b1d3733791ed4004f3020b" ]; \
    [ "$(flatpak info --system --show-commit org.freedesktop.Platform.VAAPI.Intel//25.08)" = "f68c296a49c549b75e104104d9e602b8d2992ccb94a9c3482a40b09e6d6492d7" ]; \
    [ "$(flatpak info --system --show-commit org.freedesktop.Platform.codecs-extra//25.08-extra)" = "3bf3b955b0227dc63cc89d9b450a03559cf0700b6e04eeb08964d39642dc58ad" ]; \
    expected_refs="$(printf '%s\n' \
      com.github.tchx84.Flatseal/x86_64/stable \
      it.mijorus.gearlever/x86_64/stable \
      org.freedesktop.Platform.GL.default/x86_64/25.08 \
      org.freedesktop.Platform.GL.default/x86_64/25.08-extra \
      org.freedesktop.Platform.VAAPI.Intel/x86_64/25.08 \
      org.freedesktop.Platform.codecs-extra/x86_64/25.08-extra \
      org.gnome.Platform/x86_64/50 \
      | sort)"; \
    actual_refs="$(flatpak list --system --columns=ref | sort)"; \
    if [ "$actual_refs" != "$expected_refs" ]; then \
      echo "Unexpected flatpak refs installed. Got: $actual_refs"; \
      exit 1; \
    fi

# LibreOffice and Thunderbird ship by default on some traditional Fedora
# Spins, but are NOT actually present on this Atomic image (verified
# directly: zero matching packages). Removed anyway, defensively, so the
# image stays correct if a future Fedora release starts including them.
RUN dnf remove -y 'libreoffice*' 'thunderbird*'

COPY --from=ffpolicy-builder /tmp/policies.json /usr/lib64/firefox/distribution/policies.json

COPY justfile /usr/share/fedora-mojo/justfile
COPY scripts/ujust /usr/bin/ujust
RUN chmod +x /usr/bin/ujust

# Unattended updates: /usr/libexec/fedora-mojo/update-all stages the next
# image (never reboots) and updates system Flatpaks, run daily by the system
# timer. Homebrew is per-user (ADR 0002), so its timer is a systemd *user*
# unit, enabled globally and gated on ~/.homebrew existing.
COPY scripts/update-all /usr/libexec/fedora-mojo/update-all
COPY conf/systemd/system/fedora-mojo-update.service conf/systemd/system/fedora-mojo-update.timer /usr/lib/systemd/system/
# ArtCraft office apps are installed during machine/first-user setup by
# `ujust install-artcraft-office`, not at image build: FlatPark apps use Flatpak
# extra-data, whose apply_extra step needs a bubblewrap sandbox that an
# unprivileged image build lacks.
COPY scripts/install-artcraft-office /usr/libexec/fedora-mojo/install-artcraft-office
RUN chmod 0755 /usr/libexec/fedora-mojo/install-artcraft-office
COPY conf/systemd/user/fedora-mojo-brew-update.service conf/systemd/user/fedora-mojo-brew-update.timer /usr/lib/systemd/user/
RUN chmod 0755 /usr/libexec/fedora-mojo/update-all; \
    systemctl enable fedora-mojo-update.timer; \
    systemctl --global enable fedora-mojo-brew-update.timer

# Hibernation: allow it in systemd-sleep (so COSMIC's power menu and
# `systemctl hibernate` offer it). The swap file and resume= kernel
# arguments are per-machine and are set up on request by
# `ujust hibernate-setup`, not baked in here. That recipe also installs the
# SELinux module below so /var/swap is labeled swapfile_t rather than var_t;
# logind can't read a var_t swap file, so CanHibernate fails and
# suspend-then-hibernate never hibernates (issue #53). It is installed per
# machine with `semodule -i` instead of at build time because the module store
# lives in /var/lib/selinux, which ostree doesn't update on existing installs.
COPY conf/systemd/sleep.conf.d/10-fedora-mojo-hibernate.conf /usr/lib/systemd/sleep.conf.d/10-fedora-mojo-hibernate.conf
COPY conf/selinux/fedora-mojo-swapfile.cil /usr/share/fedora-mojo/selinux/fedora-mojo-swapfile.cil

# Lid close: suspend, then hibernate after HibernateDelaySec. Same caveat as
# above: the hibernate step needs `ujust hibernate-setup` on the machine.
COPY conf/systemd/logind.conf.d/10-fedora-mojo-lid.conf /usr/lib/systemd/logind.conf.d/10-fedora-mojo-lid.conf

# Default wallpaper: system-default COSMIC config so cosmic-bg has a source on
# a user's first login. Without it, a fresh user's cosmic-bg starts with "No
# source for wallpaper" and ignores Settings changes until the next login.
COPY conf/cosmic/com.system76.CosmicBackground/ /usr/share/cosmic/com.system76.CosmicBackground/

# Default root filesystem for `bootc install` and bootc-image-builder. The
# fedora-ostree-desktops base doesn't ship one (unlike fedora-bootc), so
# without this the ISO build fails with "no default root filesystem type
# specified in container".
RUN mkdir -p /usr/lib/bootc/install && \
    printf '[install.filesystem.root]\ntype = "xfs"\n' \
      > /usr/lib/bootc/install/00-fedora-mojo.toml

# Rolling release number (ADR 0012), e.g. 45.20261222.0. CI passes the real one
# for a published image; any other build is 45.0.dev. bootc reads the label
# (`bootc status`), and without it would show the base image's own version.
# Last in the file because it changes on every release: anything after it would
# never be cached.
ARG IMAGE_VERSION=45.0.dev
COPY scripts/set-image-version /tmp/set-image-version
RUN set -eu; \
    /tmp/set-image-version "$IMAGE_VERSION"; \
    rm -f /tmp/set-image-version; \
    cat /usr/lib/os-release
LABEL org.opencontainers.image.version="$IMAGE_VERSION" \
      version="$IMAGE_VERSION"
