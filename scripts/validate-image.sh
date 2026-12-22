#!/usr/bin/env bash
# Validation seam for fedora-mojo: asserts properties of a built image
# by running commands inside it via podman. No VM boot required.
set -euo pipefail

IMAGE="${1:?Usage: validate-image.sh <image-ref>}"

# Each check runs in its own container, a few at a time; finish_checks prints
# the results in the order below.
max_jobs="$(nproc)"
checks=0
results="$(mktemp -d)"
trap 'rm -rf "$results"' EXIT

# start_check <description> <stdin> <podman run arguments...>
start_check() {
  local description="$1" input="$2" result
  shift 2
  checks=$((checks + 1))
  result="$results/$checks"
  while [ "$(jobs -rp | wc -l)" -ge "$max_jobs" ]; do wait -n || true; done
  {
    if podman run --rm "$@" < "$input" > "$result.output" 2>&1; then
      echo "PASS: $description" > "$result"
    else
      { echo "FAIL: $description"; sed 's/^/  /' "$result.output"; } > "$result"
    fi
  } &
}

check() {
  start_check "$1" /dev/null "$IMAGE" bash -c "$2"
}

# check_script <description> <file>: like check, but runs a script file
# inside the image (fed on stdin), for checks too long for one command line.
check_script() {
  start_check "$1" "$2" -i "$IMAGE" bash -s
}

# A check only counts as passed if it recorded a PASS.
finish_checks() {
  local i failures=0
  wait
  for ((i = 1; i <= checks; i++)); do
    cat "$results/$i" || echo "FAIL: check $i left no result"
    [[ "$(head -n 1 "$results/$i" 2> /dev/null)" == PASS:* ]] || failures=$((failures + 1))
  done
  if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed."
    exit 1
  fi
}

check_recipe_syntax() {
  local recipe="$1"
  # Header-line match is a prefix regex, not an exact ':' match, so this
  # also covers parameterized recipes (e.g. "name arg:").
  check "ujust $recipe recipe present and syntactically valid" \
    "set -o pipefail; ujust --list | grep -qw '$recipe' && just --justfile /usr/share/fedora-mojo/justfile --show '$recipe' | awk -v r=\"^$recipe([ :]|\\\$)\" '\$0~r{found=1; next} found' | bash -n"
}

check "COSMIC session package present" \
  "rpm -q cosmic-session"

check "COSMIC greeter is the enabled display manager" \
  "rpm -q cosmic-greeter && [ \"\$(readlink /etc/systemd/system/display-manager.service)\" = /usr/lib/systemd/system/cosmic-greeter.service ]"

check "SDDM absent" \
  "! rpm -q sddm"

# cosmic-greeter-daemon is rebuilt from source (fedora-mojo's FreeIPA listing
# + local-user exclusion fork); there's no --version flag to check (confirmed:
# daemon/src/main.rs has no CLI arg parsing). The checksum comparison proves
# self-consistency with the builder stage's own record; the marker grep
# proves the mojo fork patch (which reads /etc/cosmic-greeter-mojo.toml) is
# actually compiled into the binary — confirmed it survives dead-code
# elimination now that get_user_data() calls MojoConfig::load() (Task 3).
check "cosmic-greeter-daemon is the fedora-mojo rebuild, not the stock binary" \
  "[ \"\$(sha256sum /usr/bin/cosmic-greeter-daemon | cut -d' ' -f1)\" = \"\$(cat /usr/share/fedora-mojo/cosmic-greeter-daemon.sha256)\" ]"

check "cosmic-greeter-daemon binary contains the mojo config fork marker" \
  "grep -q '/etc/cosmic-greeter-mojo.toml' /usr/bin/cosmic-greeter-daemon"

check "cosmic-greeter-daemon binary contains the FreeIPA/InfoPipe fork marker" \
  "grep -q 'org.freedesktop.sssd.infopipe' /usr/bin/cosmic-greeter-daemon"

# The cosmic-greeter frontend (login + lock screen) is rebuilt too, with the
# lock-screen password-clearing patch (issue #45, ADR 0005). Same checksum +
# marker approach as the daemon above; the marker is a log string that only
# the patched locker contains.
check "cosmic-greeter is the fedora-mojo rebuild, not the stock binary" \
  "[ \"\$(sha256sum /usr/bin/cosmic-greeter | cut -d' ' -f1)\" = \"\$(cat /usr/share/fedora-mojo/cosmic-greeter.sha256)\" ]"

check "cosmic-greeter binary contains the lock-screen password-clearing marker" \
  "grep -q 'clearing typed password' /usr/bin/cosmic-greeter"

# cosmic-idle is rebuilt with patches/cosmic-idle/ (ADR 0011); the marker is a
# log string that only the patched binary contains.
check "cosmic-idle is the fedora-mojo rebuild, with the locked-screen patch" \
  "[ \"\$(sha256sum /usr/bin/cosmic-idle | cut -d' ' -f1)\" = \"\$(cat /usr/share/fedora-mojo/cosmic-idle.sha256)\" ] && grep -q 'output added while the screen is off' /usr/bin/cosmic-idle"

# sssd-dbus provides org.freedesktop.sssd.infopipe, which the FreeIPA listing
# feature calls at runtime. It isn't a direct dependency of anything this
# image installs explicitly — it only arrives transitively via
# freeipa-client -> sssd-tools -> sssd-dbus (confirmed with `dnf repoquery
# --whatrequires sssd-dbus`). If that chain is ever restructured upstream,
# freeipa_enabled = true becomes a silent no-op (fail-open swallows the
# resulting D-Bus ServiceUnknown error) rather than a loud failure.
check "sssd-dbus present (provides org.freedesktop.sssd.infopipe for FreeIPA listing)" \
  "rpm -q sssd-dbus"

check "cosmic-greeter-mojo.toml default config shipped" \
  "test -f /etc/cosmic-greeter-mojo.toml"

check "cosmic-greeter-mojo.toml parses and has both expected keys" \
  "python3 -c \"import tomllib; d = tomllib.load(open('/etc/cosmic-greeter-mojo.toml', 'rb')); assert 'excluded_users' in d; assert 'freeipa_enabled' in d\""

check "ujust command present" \
  "command -v ujust"

check "Fedora Mojo Plymouth theme files present" \
  "test -f /usr/share/plymouth/themes/fedora-mojo/fedora-mojo.plymouth && \
   test -f /usr/share/plymouth/themes/fedora-mojo/fedora-mojo.script && \
   test -f /usr/share/plymouth/themes/fedora-mojo/logo-mark.png"

check "Fedora Mojo set as the default Plymouth theme" \
  "[ \"\$(plymouth-set-default-theme)\" = fedora-mojo ]"

check "Default COSMIC wallpaper config 'all' shipped" \
  "test -f /usr/share/cosmic/com.system76.CosmicBackground/v1/all"

check "Default COSMIC wallpaper config 'same-on-all' shipped" \
  "test -f /usr/share/cosmic/com.system76.CosmicBackground/v1/same-on-all"

check "Default wallpaper image referenced by the shipped config exists" \
  "ls -la /usr/share/backgrounds/ /usr/share/backgrounds/cosmic/ >&2; img=\$(sed -n 's/.*source: Path(\"\\([^\"]*\\)\").*/\\1/p' /usr/share/cosmic/com.system76.CosmicBackground/v1/all); echo \"config image: \$img\" >&2; test -n \"\$img\" && test -f \"\$img\""

check "Montserrat resolves as its own font family (not a fallback) for the boot splash wordmark" \
  "[ \"\$(fc-match -f '%{family}' 'Montserrat:bold')\" = Montserrat ]"

check "Fedora Mojo Plymouth theme implements the LUKS passphrase prompt (not just cosmetics)" \
  "grep -q SetDisplayPasswordFunction /usr/share/plymouth/themes/fedora-mojo/fedora-mojo.script"

check "dracut hostonly=no in effect (shipped initramfs is generic, not tied to the build host)" \
  "grep -rq '^hostonly=no\$' /usr/lib/dracut/dracut.conf.d/ /etc/dracut.conf.d/ 2>/dev/null"

check_recipe_syntax "update"

check "ujust update runs the all-in-one updater" \
  "just --justfile /usr/share/fedora-mojo/justfile --show update | grep -q '/usr/libexec/fedora-mojo/update-all'"

check "FreeIPA client package present" \
  "rpm -q freeipa-client"

check "libatomic present (prebuilt Node used by user-installed agents like hermes needs libatomic.so.1)" \
  "ldconfig -p | grep -q libatomic.so.1"

check "C/C++ build toolchain present (node-pty has no Linux prebuild; hermes desktop compiles it with node-gyp)" \
  "command -v make && command -v gcc && command -v g++"

check_recipe_syntax "brew-setup"

check "alsa-sof-firmware package present" \
  "rpm -q alsa-sof-firmware"

check "alsa-ucm package present" \
  "rpm -q alsa-ucm"

check "alsa-ucm-conf-cros overlay file present" \
  "test -f /usr/share/alsa/ucm2/conf.d/sof-rt5682/sof-rt5682.conf"

check "alsa-ucm-conf-cros override file present" \
  "test -f /usr/share/alsa/ucm2/conf.d/sof-glkda7219ma/HiFi.conf"

check "snd_intel_dspcfg modprobe safety net present" \
  "grep -qx 'options snd-intel-dspcfg dsp_driver=3' /etc/modprobe.d/inteldspcfg.conf"

check "xkeyboard-config ships the \"chromebook\" XKB model the chromebook-keyboard recipe depends on" \
  "grep -q 'xkb_symbols \"chromebook\"' /usr/share/X11/xkb/symbols/inet"

check_recipe_syntax "chromebook-keyboard"

check "RPM Fusion free release package present" \
  "rpm -q rpmfusion-free-release"

check "RPM Fusion nonfree release package present" \
  "rpm -q rpmfusion-nonfree-release"

check "RPM Fusion repos disabled after use" \
  "! dnf repolist --enabled 2>/dev/null | grep -qi rpmfusion"

check "full ffmpeg installed (not the patent-safe default)" \
  "rpm -q ffmpeg && ! rpm -q ffmpeg-free"

check "intel-media-driver (iHD) present" \
  "rpm -q intel-media-driver"

check "libva-intel-driver (legacy i965) present" \
  "rpm -q libva-intel-driver"

check "Gear Lever present" \
  "flatpak list --system --columns=application | grep -qx it.mijorus.gearlever"

check "Gear Lever pinned to the expected commit" \
  "[ \"\$(flatpak info --system --show-commit it.mijorus.gearlever)\" = 76f4b07aefffc823b3605f9ce11fb9bb9b8beb36e6082ad390408bc7ec778835 ]"

check "org.gnome.Platform runtime pinned to the expected commit" \
  "[ \"\$(flatpak info --system --show-commit org.gnome.Platform//50)\" = ac43a2a40ddb855048f7d8e42c1cfd6ae2d0ad7d88b09939f5dc371a3735f464 ]"

check "org.freedesktop.Platform.GL.default//25.08 pinned to the expected commit" \
  "[ \"\$(flatpak info --system --show-commit org.freedesktop.Platform.GL.default//25.08)\" = faea141e54b9c74e75d571e3b001d6a80f2b6757221fd8f29b937ff2486ee2b9 ]"

check "org.freedesktop.Platform.GL.default//25.08-extra pinned to the expected commit" \
  "[ \"\$(flatpak info --system --show-commit org.freedesktop.Platform.GL.default//25.08-extra)\" = ea550d0bdbaa416e3b9dbd51a55f5f73612e7c3fe9b1d3733791ed4004f3020b ]"

check "org.freedesktop.Platform.VAAPI.Intel//25.08 pinned to the expected commit" \
  "[ \"\$(flatpak info --system --show-commit org.freedesktop.Platform.VAAPI.Intel//25.08)\" = f68c296a49c549b75e104104d9e602b8d2992ccb94a9c3482a40b09e6d6492d7 ]"

check "org.freedesktop.Platform.codecs-extra//25.08-extra pinned to the expected commit" \
  "[ \"\$(flatpak info --system --show-commit org.freedesktop.Platform.codecs-extra//25.08-extra)\" = 3bf3b955b0227dc63cc89d9b450a03559cf0700b6e04eeb08964d39642dc58ad ]"

check "Flathub remote explicitly configured" \
  "flatpak remotes --system --columns=name | grep -qx flathub"

check "FlatPark repo file shipped and remote-ensure service enabled" \
  "test -f /usr/share/fedora-mojo/flatpark.flatpakrepo && systemctl is-enabled fedora-mojo-flatpak-remotes.service"

check "FlatPark remote explicitly configured" \
  "flatpak remotes --system --columns=name | grep -qx flatpark"

check "No unexpected flatpak refs beyond the pinned/known set" \
  "expected=\$(printf '%s\n' com.github.tchx84.Flatseal/x86_64/stable it.mijorus.gearlever/x86_64/stable org.freedesktop.Platform.GL.default/x86_64/25.08 org.freedesktop.Platform.GL.default/x86_64/25.08-extra org.freedesktop.Platform.VAAPI.Intel/x86_64/25.08 org.freedesktop.Platform.codecs-extra/x86_64/25.08-extra org.gnome.Platform/x86_64/50 | sort); [ \"\$(flatpak list --system --columns=ref | sort)\" = \"\$expected\" ]"

check "ArtCraft office installer present and executable" \
  "test -x /usr/libexec/fedora-mojo/install-artcraft-office"

check "ArtCraft office installer pins every ref to a commit" \
  "[ \"\$(grep -c '^  \"[A-Za-z.]*[^|]*|[0-9a-f]\\{64\\}\"\$' /usr/libexec/fedora-mojo/install-artcraft-office)\" -eq 9 ]"

check_recipe_syntax "install-artcraft-office"

check "Flatseal present" \
  "flatpak list --system --columns=application | grep -qx com.github.tchx84.Flatseal"

check "Flatseal pinned to the expected commit" \
  "[ \"\$(flatpak info --system --show-commit com.github.tchx84.Flatseal)\" = ef9fe38e9cb96c170ea579fe1bbf8c76011255d4962d7fc4b3aa4e0a6063f8ae ]"

check "LibreOffice absent" \
  "! rpm -qa | grep -qi libreoffice"

check "Thunderbird absent" \
  "! rpm -qa | grep -qi thunderbird"

check "Firefox policies.json present at the Fedora path" \
  "test -f /usr/lib64/firefox/distribution/policies.json"

check "Firefox policies.json has expected policy keys as direct children (not nested under values)" \
  "python3 -c \"import json,sys; v=json.load(open('/usr/lib64/firefox/distribution/policies.json'))['policies']; sys.exit(0 if ('DisableTelemetry' in v and 'SanitizeOnShutdown' in v and 'values' not in v) else 1)\""

check "Firefox Policy Generator not present in the final image" \
  "! command -v ffpolicy && ! python3 -c 'import ffpolicy' 2>/dev/null"

check "tailscale package present" \
  "rpm -q tailscale"

check "tailscaled service enabled but not started" \
  "systemctl is-enabled tailscaled && [ \"\$(systemctl is-active tailscaled)\" != active ]"

check_recipe_syntax "tailscale-up"

check_recipe_syntax "tailscale-down"

check_recipe_syntax "reset-system"

check "update-all updater script present and executable" \
  "test -x /usr/libexec/fedora-mojo/update-all"

check "system update timer enabled" \
  "systemctl is-enabled fedora-mojo-update.timer"

check "Homebrew user update timer enabled globally" \
  "systemctl --global is-enabled fedora-mojo-brew-update.timer"

check "update units pass systemd-analyze verify" \
  "systemd-analyze verify /usr/lib/systemd/system/fedora-mojo-update.service /usr/lib/systemd/system/fedora-mojo-update.timer"

check "Homebrew update service is skipped silently when ~/.homebrew is absent" \
  "grep -qx 'ConditionPathExists=%h/.homebrew/bin/brew' /usr/lib/systemd/user/fedora-mojo-brew-update.service"

check "update timer catches up after sleep (Persistent=true)" \
  "grep -qx 'Persistent=true' /usr/lib/systemd/system/fedora-mojo-update.timer"

check "Homebrew user update is skipped (not failed) on metered connections" \
  "grep -qx 'ExecCondition=/usr/libexec/fedora-mojo/update-all --unmetered-only' /usr/lib/systemd/user/fedora-mojo-brew-update.service"

check "Homebrew user update runs at idle priority" \
  "grep -qx 'CPUSchedulingPolicy=idle' /usr/lib/systemd/user/fedora-mojo-brew-update.service && grep -qx 'Nice=19' /usr/lib/systemd/user/fedora-mojo-brew-update.service"

check "system update service has a start timeout (a hung run can't block future updates)" \
  "grep -qx 'TimeoutStartSec=2h' /usr/lib/systemd/system/fedora-mojo-update.service"

check_recipe_syntax "hibernate-setup"
for r in rollback toggle-updates bios bios-info logs-this-boot logs-last-boot check-local-overrides clean-system admin-group toggle-tpm2; do
  check_recipe_syntax "$r"
done
check "dmidecode installed (bios-info)" \
  "command -v dmidecode"
check "bare ujust lists recipes instead of running one" \
  "just --justfile /usr/share/fedora-mojo/justfile --show _default | grep -q \"ujust --list\""

check "hibernation allowed in systemd-sleep config" \
  "grep -qx 'AllowHibernation=yes' /usr/lib/systemd/sleep.conf.d/10-fedora-mojo-hibernate.conf && systemd-analyze cat-config systemd/sleep.conf | grep -qx 'AllowHibernation=yes'"

# Laptop power management (issue #46, ADR 0006): one owner per setting.
check "tuned and tuned-ppd present and enabled (the only tuning daemon)" \
  "rpm -q tuned tuned-ppd && systemctl is-enabled tuned.service && systemctl is-enabled tuned-ppd.service"

check "no conflicting tuning daemon installed (power-profiles-daemon, TLP, auto-cpufreq)" \
  "! rpm -q power-profiles-daemon && ! rpm -q tlp && ! rpm -q auto-cpufreq"

check "powertop installed for diagnostics, its auto-tune service masked" \
  "command -v powertop && [ \"\$(systemctl is-enabled powertop.service 2>/dev/null)\" = masked ]"

check "thermald installed and enabled" \
  "rpm -q thermald && systemctl is-enabled thermald.service"

check "thermald skipped on non-Intel CPUs and in VMs" \
  "systemctl cat thermald.service | grep -qx 'ExecCondition=/usr/bin/grep -qm1 GenuineIntel /proc/cpuinfo' && systemctl cat thermald.service | grep -qx 'ConditionVirtualization=no'"

check "thermald unit passes systemd-analyze verify" \
  "systemd-analyze verify /usr/lib/systemd/system/thermald.service"

# upower >= 1.90.5 has the charge-limit D-Bus API (EnableChargeThreshold)
# and reads CHARGE_LIMIT from its battery hwdb. Prints what it found so a
# failure says which part is missing.
check "upower supports charge limits (version and battery hwdb), used by ujust battery-limit" \
  "v=\$(rpm -q --qf '%{VERSION}' upower); echo \"upower \$v\" >&2; \
   [ \"\$(printf '%s\\n' 1.90.5 \"\$v\" | sort -V | head -1)\" = 1.90.5 ] && \
   grep -n CHARGE_LIMIT /usr/lib/udev/hwdb.d/60-upower-battery.hwdb >&2"

check_recipe_syntax "battery-limit"

# upower 1.91 keeps the kernel's thresholds over CHARGE_LIMIT and never
# re-applies after resume, so a helper writes the ujust values before upower
# starts and after every resume (issue #51, ADR 0009).
check "charge-limit helper installed, runs before upower and after resume" \
  "test -x /usr/libexec/fedora-mojo/charge-limit && bash -n /usr/libexec/fedora-mojo/charge-limit && \
   test -x /usr/lib/systemd/system-sleep/fedora-mojo-charge-limit && \
   systemctl is-enabled fedora-mojo-charge-limit.service && \
   systemctl cat fedora-mojo-charge-limit.service | grep -qx 'Before=upower.service' && \
   test -L /etc/systemd/system/upower.service.wants/fedora-mojo-charge-limit.service && \
   systemd-analyze verify /usr/lib/systemd/system/fedora-mojo-charge-limit.service"

check "charge-limit helper is a no-op when no limit is set" \
  "/usr/libexec/fedora-mojo/charge-limit apply && /usr/libexec/fedora-mojo/charge-limit status"

# Tablet mode on 2-in-1 convertibles (issue #55, ADR 0010).
check "on-screen keyboard, screen rotation tools and libinput tools present" \
  "rpm -q cosmic-osk cosmic-randr iio-sensor-proxy libinput-utils && command -v cosmic-osk monitor-sensor cosmic-randr libinput"

check "tablet-mode helper installed, enabled, and units valid" \
  "test -x /usr/libexec/fedora-mojo/tablet-mode && \
   python3 -I -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' /usr/libexec/fedora-mojo/tablet-mode && \
   systemctl is-enabled fedora-mojo-tablet-mode.service && \
   test -L /etc/systemd/user/graphical-session.target.wants/fedora-mojo-tablet-mode.path && \
   systemd-analyze verify /usr/lib/systemd/system/fedora-mojo-tablet-mode.service && \
   udevadm verify /usr/lib/udev/rules.d/80-fedora-mojo-tablet-mode.rules"

# Empty fake sysfs, so the CI host's own devices can't change the outcome.
check "tablet-mode helper is a no-op without a tablet-mode switch" \
  "set -e; e=\$(mktemp -d); export FEDORA_MOJO_TABLET_SYS_INPUT=\$e FEDORA_MOJO_TABLET_SYS_IIO=\$e; \
   /usr/libexec/fedora-mojo/tablet-mode daemon | grep -q 'not a convertible'; \
   test ! -e /run/fedora-mojo-tablet-mode/state; /usr/libexec/fedora-mojo/tablet-mode status"

# What `ujust tablet-mode off` appends must parse next to libinput's own quirks.
check "tablet-mode-off libinput quirks are valid" \
  "set -e; d=\$(mktemp -d); cp /usr/share/libinput/*.quirks \"\$d\"/; \
   cp /usr/share/fedora-mojo/tablet-mode-off.quirks \"\$d\"/99-fedora-mojo-tablet-mode-off.quirks; \
   libinput quirks validate --data-dir \"\$d\""

check_recipe_syntax "tablet-mode"

# Fingerprint and PIN unlock for the lock screen (issue #44, ADR 0007).
check "fprintd and its PAM module present" \
  "rpm -q fprintd fprintd-pam && test -f /usr/lib64/security/pam_fprintd.so"

check "cosmic-greeter binary contains the fingerprint/PIN unlock marker" \
  "grep -q 'cosmic-greeter-fingerprint' /usr/bin/cosmic-greeter && grep -q 'cosmic-greeter-unlock' /usr/bin/cosmic-greeter"

check "lock screen PAM services shipped (PIN then password; fingerprint only)" \
  "grep -Eq '^auth +\\[success=done default=ignore\\] +pam_exec.so quiet expose_authtok /usr/libexec/fedora-mojo/pin-auth verify' /etc/pam.d/cosmic-greeter-unlock && \
   grep -Eq '^auth +include +password-auth' /etc/pam.d/cosmic-greeter-unlock && \
   grep -Eq '^auth +\\[success=done default=die\\] +pam_fprintd.so' /etc/pam.d/cosmic-greeter-fingerprint && \
   ! grep -q pam_fprintd /etc/pam.d/cosmic-greeter-unlock"

# The login screen (greetd) and sudo/su/sshd must not accept a PIN.
check "PIN is only wired into the lock screen service" \
  "[ \"\$(grep -rl 'pin-auth' /etc/pam.d /usr/lib/pam.d 2>/dev/null)\" = /etc/pam.d/cosmic-greeter-unlock ]"

check "login screen still uses the stock cosmic-greeter PAM service" \
  "grep -qs 'service = \"cosmic-greeter\"' /etc/greetd/cosmic-greeter.toml /usr/share/greetd/cosmic-greeter.toml && \
   { [ -f /etc/pam.d/cosmic-greeter ] || [ -f /usr/lib/pam.d/cosmic-greeter ]; } && \
   ! grep -qs 'pin-auth' /etc/pam.d/cosmic-greeter /usr/lib/pam.d/cosmic-greeter"

check "pin-auth helper installed and its scrypt hash works" \
  "test -x /usr/libexec/fedora-mojo/pin-auth && python3 -I -c 'import hashlib; hashlib.scrypt(b\"0\", salt=b\"0\", n=2**14, r=8, p=1, maxmem=64*1024*1024)'"

# End to end in the image, through the real PAM stack: a throwaway user
# sets a PIN; cosmic-greeter-unlock then accepts the PIN and the password,
# refuses wrong ones, and locks the PIN after 5 wrong tries.
check_script "cosmic-greeter-unlock accepts the PIN or the password, and locks the PIN after 5 misses" \
  "$(dirname "$0")/test-pin-pam.sh"

check_recipe_syntax "fingerprint"
check_recipe_syntax "pin"

# Release number (ADR 0012): the label bootc shows and os-release must agree.
version_label="$(podman image inspect --format '{{index .Config.Labels "org.opencontainers.image.version"}}' "$IMAGE")"
check "image version '$version_label' is the same in the image label and os-release" \
  "[[ '$version_label' =~ ^[0-9]+\.([0-9]{8}\.[0-9]+|0\.dev)\$ ]] && . /etc/os-release && \
   [ \"\$IMAGE_ID\" = fedora-mojo ] && [ \"\$IMAGE_VERSION\" = '$version_label' ] && \
   [[ \"\$PRETTY_NAME\" == *'$version_label'* ]] && [[ \"\$VERSION_ID\" == '${version_label%%.*}' ]]"

check "bootc default root filesystem set (needed by bootc-image-builder)" \
  "grep -qx 'type = \"xfs\"' /usr/lib/bootc/install/00-fedora-mojo.toml"

finish_checks
echo "All checks passed."
