#!/usr/bin/env bash
# Validation seam for fedora-mojo: asserts properties of a built image
# by running commands inside it via podman. No VM boot required.
set -euo pipefail

IMAGE="${1:?Usage: validate-image.sh <image-ref>}"

failures=0

check() {
  local description="$1"
  local command="$2"
  local output
  if output=$(podman run --rm "$IMAGE" bash -c "$command" 2>&1); then
    echo "PASS: $description"
  else
    echo "FAIL: $description"
    echo "$output" | sed 's/^/  /'
    failures=$((failures + 1))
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

check "ujust command present" \
  "command -v ujust"

check "Fedora Mojo Plymouth theme files present" \
  "test -f /usr/share/plymouth/themes/fedora-mojo/fedora-mojo.plymouth && \
   test -f /usr/share/plymouth/themes/fedora-mojo/fedora-mojo.script && \
   test -f /usr/share/plymouth/themes/fedora-mojo/logo-mark.png"

check "Fedora Mojo set as the default Plymouth theme" \
  "[ \"\$(plymouth-set-default-theme)\" = fedora-mojo ]"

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

check "WordCraft Flatpak present, from FlatPark, pinned" \
  "flatpak list --system --columns=application,origin | grep -qx 'ai.storyteller.wordcraft\sflatpark' && [ \"\$(flatpak info --system --show-commit ai.storyteller.wordcraft)\" = 63d94888e9ee29e5c5acb95b085cc332d61f55899616540fd286a850da6fbcba ]"

check "GridCraft Flatpak present, from FlatPark, pinned" \
  "flatpak list --system --columns=application,origin | grep -qx 'ai.storyteller.gridcraft\sflatpark' && [ \"\$(flatpak info --system --show-commit ai.storyteller.gridcraft)\" = d6766b453b66b05ec69df99c074e210aef912df74dffe657eb104482a1787ae6 ]"

check "DeckCraft Flatpak present, from FlatPark, pinned" \
  "flatpak list --system --columns=application,origin | grep -qx 'ai.storyteller.deckcraft\sflatpark' && [ \"\$(flatpak info --system --show-commit ai.storyteller.deckcraft)\" = 43c8191403d62d124007dca65a9b85f79b2bbe2058e715b69907d57e0d3763f5 ]"

check "PdfCraft Flatpak present, from FlatPark, pinned" \
  "flatpak list --system --columns=application,origin | grep -qx 'ai.storyteller.pdfcraft\sflatpark' && [ \"\$(flatpak info --system --show-commit ai.storyteller.pdfcraft)\" = 19fa541fd7e853b8b7d6f8ec20bc00ec75c828471a797e7b2dedf0ed8bc1dea7 ]"

check "ArtCraft Studio (launcher) Flatpak present, from FlatPark, pinned" \
  "flatpak list --system --columns=application,origin | grep -qx 'ai.artcraft.app\sflatpark' && [ \"\$(flatpak info --system --show-commit ai.artcraft.app)\" = 337b983efb7daecc81ca9ac079b98666361ebb61a015eae9727f197a21e9bdb6 ]"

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

check "org.freedesktop.Platform//26.08 pinned to the expected commit" \
  "[ \"\$(flatpak info --system --show-commit org.freedesktop.Platform//26.08)\" = df26daaf9d07610b4a72cc4585566194051275ac68396597b06474396f66427c ]"

check "org.freedesktop.Platform.GL.default//26.08 pinned to the expected commit" \
  "[ \"\$(flatpak info --system --show-commit org.freedesktop.Platform.GL.default//26.08)\" = 5aec1b8281d53c91bdac451eb577ec5331ca0e34d89cf0dcc8dba2360171eae6 ]"

check "org.freedesktop.Platform.GL.default//26.08-extra pinned to the expected commit" \
  "[ \"\$(flatpak info --system --show-commit org.freedesktop.Platform.GL.default//26.08-extra)\" = 4d87aeea9f59d46e1d7189c0c7b5c6ab608ef6400ac0960f4561adb9933241ff ]"

check "org.freedesktop.Platform.VAAPI.Intel//26.08 pinned to the expected commit" \
  "[ \"\$(flatpak info --system --show-commit org.freedesktop.Platform.VAAPI.Intel//26.08)\" = 5c21d37862eeba2aac022688ef5e4c0524e345aec1a215a822a24f4ab5a8984c ]"

check "org.freedesktop.Platform.codecs-extra//26.08-extra pinned to the expected commit" \
  "[ \"\$(flatpak info --system --show-commit org.freedesktop.Platform.codecs-extra//26.08-extra)\" = 2b9f95bc563d70b2530abecba6773b37e7d4785c9cf668301ae91a2782585280 ]"

check "org.gnome.Platform//51 pinned to the expected commit" \
  "[ \"\$(flatpak info --system --show-commit org.gnome.Platform//51)\" = 8aba85f0de529e165481ae5e7162643aae8b85ef3522e09680b7fb7fa277dcac ]"

check "Flathub remote explicitly configured" \
  "flatpak remotes --system --columns=name | grep -qx flathub"

check "FlatPark remote explicitly configured" \
  "flatpak remotes --system --columns=name | grep -qx flatpark"

check "No unexpected flatpak refs beyond the pinned/known set" \
  "expected=\$(printf '%s\n' com.github.tchx84.Flatseal/x86_64/stable it.mijorus.gearlever/x86_64/stable ai.storyteller.wordcraft/x86_64/stable ai.storyteller.gridcraft/x86_64/stable ai.storyteller.deckcraft/x86_64/stable ai.storyteller.pdfcraft/x86_64/stable ai.artcraft.app/x86_64/stable org.gnome.Platform/x86_64/50 org.freedesktop.Platform.GL.default/x86_64/25.08 org.freedesktop.Platform.GL.default/x86_64/25.08-extra org.freedesktop.Platform.VAAPI.Intel/x86_64/25.08 org.freedesktop.Platform.codecs-extra/x86_64/25.08-extra org.freedesktop.Platform/x86_64/26.08 org.freedesktop.Platform.GL.default/x86_64/26.08 org.freedesktop.Platform.GL.default/x86_64/26.08-extra org.freedesktop.Platform.VAAPI.Intel/x86_64/26.08 org.freedesktop.Platform.codecs-extra/x86_64/26.08-extra org.gnome.Platform/x86_64/51 | sort); [ \"\$(flatpak list --system --columns=ref | sort)\" = \"\$expected\" ]"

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

if [ "$failures" -gt 0 ]; then
  echo "$failures check(s) failed."
  exit 1
fi

echo "All checks passed."
