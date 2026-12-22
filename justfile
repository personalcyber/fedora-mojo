# fedora-mojo ujust recipes
#
# bios, bios-info, logs-this-boot, logs-last-boot, check-local-overrides and
# clean-system are adapted, with changes, from Bluefin
# (https://github.com/ublue-os/bluefin), Apache-2.0.

# Optional per-machine/fleet overrides and extra recipes; silently
# skipped when the file doesn't exist.
import? '/etc/fedora-mojo/60-custom.just'

# Must stay the first recipe: bare `ujust` runs the first recipe, which
# would otherwise be `update`.
_default:
    @ujust --list

# Update everything now: stage the latest image (applies on next reboot)
# and update system Flatpaks. The same updater runs daily via a timer;
# Homebrew is updated by a per-user timer (or `brew upgrade` yourself).
update:
    #!/usr/bin/env bash
    set -euo pipefail
    if systemctl is-active --quiet fedora-mojo-update.service; then
        echo "An automatic update is already running; follow it with:" >&2
        echo "  journalctl -fexu fedora-mojo-update.service" >&2
        exit 1
    fi
    sudo /usr/libexec/fedora-mojo/update-all

# Bootstrap a private Homebrew install for members of the "brew" group
brew-setup:
    #!/usr/bin/env bash
    set -euo pipefail
    if ! id -nG "$(whoami)" | tr ' ' '\n' | grep -qx brew; then
        echo "You are not a member of the 'brew' group — Homebrew access is restricted to brew-group members." >&2
        exit 1
    fi
    if [ -d "$HOME/.homebrew" ]; then
        echo "Homebrew is already installed at $HOME/.homebrew"
        exit 0
    fi
    # Pinned to an exact commit (tag 7.0.16's SHA — a git tag ref is not
    # immutable, unlike a commit SHA).
    mkdir "$HOME/.homebrew"
    (cd "$HOME/.homebrew" && git init -q && \
        git fetch --depth 1 -q https://github.com/Homebrew/brew 7ef183d10e7d6e5620d7124b744b1dfbf69fc108 && \
        git checkout -q FETCH_HEAD)
    echo "Homebrew installed at $HOME/.homebrew"
    echo "Add this to your shell profile to start using it:"
    echo "  eval \"\$($HOME/.homebrew/bin/brew shellenv)\""
    echo "Note: this is a private install outside Homebrew's standard prefix," >&2
    echo "so prebuilt bottles won't apply — most 'brew install' runs will build" >&2
    echo "from source and may be slower or fail for formulae needing extra" >&2
    echo "build dependencies. See docs/adr/0002-isolated-homebrew-per-brew-group-user.md." >&2

# Toggle a Chromebook-style keyboard layout on/off: top row becomes
# browser/media keys, and AltGr fills in the keys these keyboards lack
# outright (AltGr+Backspace = Delete, AltGr+arrows = Home/End/PgUp/PgDn).
# Uses xkeyboard-config's own upstream "chromebook" XKB model (set via
# localectl, so it applies to both X11 and Wayland/COSMIC sessions)
# rather than a hand-rolled remap -- it already defines exactly this.
chromebook-keyboard:
    #!/usr/bin/env bash
    set -euo pipefail
    current_layout="$(localectl status | awk -F': ' '/X11 Layout/{print $2}')"
    current_model="$(localectl status | awk -F': ' '/X11 Model/{print $2}')"
    # localectl prints the literal string "(unset)", not an empty value,
    # when nothing has been configured yet.
    if [ -z "$current_layout" ] || [ "$current_layout" = "(unset)" ]; then
        current_layout="us"
    fi
    if [ "$current_model" = "chromebook" ]; then
        sudo localectl set-x11-keymap "$current_layout" ""
        echo "Chromebook keyboard layout disabled. Standard layout restored."
    else
        sudo localectl set-x11-keymap "$current_layout" chromebook
        echo "Chromebook keyboard layout enabled: top row -> browser/media keys;"
        echo "AltGr+Backspace = Delete; AltGr+Up/Down/Left/Right = PgUp/PgDn/Home/End."
    fi
    echo "Log out and back in for the change to take effect."

# Tablet mode on 2-in-1 convertibles (issue #55): folding the screen back
# turns off the built-in keyboard and touchpad, pops the on-screen keyboard
# up on text fields and rotates the screen. With no argument, show what this
# machine reports. `off` stops all of it on this machine (if detection
# misfires), `on` undoes that; `rotation on|off` and `keyboard on|off`
# switch just the screen rotation or just the keyboard pop-up.
#
# Show or change tablet mode on 2-in-1 convertibles
tablet-mode *args:
    #!/usr/bin/env bash
    set -euo pipefail
    set -- {{args}}
    CONF=/etc/fedora-mojo/tablet-mode.conf
    QUIRKS=/etc/libinput/local-overrides.quirks
    BEGIN='# BEGIN fedora-mojo tablet-mode off'
    END='# END fedora-mojo tablet-mode off'
    usage() {
        echo "usage: ujust tablet-mode [status | on | off | rotation on|off | keyboard on|off]" >&2
        exit 2
    }
    set_key() { # set_key KEY on|off
        sudo mkdir -p "$(dirname "$CONF")"
        sudo touch "$CONF"
        sudo sed -i "/^$1=/d" "$CONF"
        echo "$1=$2" | sudo tee -a "$CONF" > /dev/null
    }
    remove_quirks() {
        [ -f "$QUIRKS" ] && sudo sed -i "/^$BEGIN/,/^$END/d" "$QUIRKS"
        return 0
    }
    case "${1:-status}" in
        status)
            exec /usr/libexec/fedora-mojo/tablet-mode status
            ;;
        off)
            set_key TABLET_MODE off
            remove_quirks
            sudo mkdir -p "$(dirname "$QUIRKS")"
            # libinput turns the internal keyboard, touchpad and pointing
            # stick off by itself on SW_TABLET_MODE; these sections tell it not to.
            { echo "$BEGIN"; cat /usr/share/fedora-mojo/tablet-mode-off.quirks; echo "$END"; } \
                | sudo tee -a "$QUIRKS" > /dev/null
            sudo systemctl restart fedora-mojo-tablet-mode.service
            echo "Tablet mode turned off on this machine. Reboot so the keyboard and touchpad"
            echo "stay on when the screen is folded back."
            ;;
        on)
            set_key TABLET_MODE on
            remove_quirks
            sudo systemctl restart fedora-mojo-tablet-mode.service
            echo "Tablet mode turned on. Reboot so libinput picks the change up."
            ;;
        rotation|keyboard)
            key=ROTATE; [ "$1" = keyboard ] && key=OSK
            case "${2:-}" in on|off) ;; *) usage ;; esac
            set_key "$key" "$2"
            systemctl --user try-restart fedora-mojo-tablet-mode.service 2> /dev/null || true
            echo "Done."
            ;;
        *)
            usage
            ;;
    esac

# Install the ArtCraft office apps (WordCraft, GridCraft, DeckCraft, PdfCraft)
# system-wide from the FlatPark remote, commit-pinned and verified. Run once
# when setting up a machine/first user; needs network and sudo. (They are not
# baked into the image: their Flatpak extra-data step can't run in an image
# build.)
install-artcraft-office:
    #!/usr/bin/env bash
    set -euo pipefail
    if [ "$(id -u)" -ne 0 ]; then
        exec sudo /usr/libexec/fedora-mojo/install-artcraft-office
    fi
    exec /usr/libexec/fedora-mojo/install-artcraft-office

# Factory-reset this machine's shared environment: deletes local
# (non-FreeIPA) user accounts, Flatpaks installed beyond the image
# baseline, every user's private Homebrew install, and this machine's
# Tailscale network join. FreeIPA-managed identities are never touched --
# FreeIPA is the system of record for this fleet, not this recipe.
# Destructive and irreversible; requires sudo and a typed confirmation.
reset-system:
    #!/usr/bin/env bash
    set -euo pipefail
    if [ "$(id -u)" -ne 0 ]; then
        echo "This resets the whole machine's shared environment -- run it with sudo." >&2
        exit 1
    fi

    echo "This will PERMANENTLY:"
    echo "  - delete all local (non-FreeIPA) user accounts and their home directories"
    echo "  - remove Flatpak apps installed beyond this image's baseline"
    echo "  - remove every user's private Homebrew install (~/.homebrew)"
    echo "  - leave this machine's Tailscale network"
    echo
    read -rp "Type RESET to continue: " confirm
    if [ "$confirm" != "RESET" ]; then
        echo "Aborted; nothing was changed."
        exit 1
    fi

    invoking_user="${SUDO_USER:-}"

    echo "==> Removing local (non-FreeIPA) user accounts..."
    while IFS=: read -r name _ uid _; do
        if [ "$uid" -lt 1000 ] || [ "$uid" -ge 60000 ]; then
            continue
        fi
        if [ "$name" = "$invoking_user" ]; then
            echo "  skipping $name (the account running this recipe)"
            continue
        fi
        echo "  removing $name"
        userdel -r "$name" 2>/dev/null || echo "    (failed to fully remove $name -- check for running processes)"
    done < <(getent -s files passwd)

    echo "==> Removing Flatpaks installed beyond the image baseline..."
    baseline_apps=$'com.github.tchx84.Flatseal\nit.mijorus.gearlever'
    for app in $(flatpak list --system --columns=application); do
        if ! grep -qxF "$app" <<< "$baseline_apps"; then
            echo "  removing $app"
            flatpak uninstall --system -y "$app" || true
        fi
    done
    flatpak uninstall --system --unused -y || true

    echo "==> Removing private Homebrew installs..."
    for home in /home/*; do
        [ -d "$home/.homebrew" ] || continue
        echo "  removing $home/.homebrew"
        rm -rf "$home/.homebrew"
    done

    echo "==> Leaving the Tailscale network..."
    tailscale down || true

    echo "Reset complete."

# Join your Tailscale network. --operator lets you manage the
# connection afterwards without sudo; --shields-up blocks inbound
# connections from the tailnet by default, since this is a shared
# laptop fleet, not a set of servers meant to accept connections. Run
# `sudo tailscale up --shields-up=false` directly if you need inbound
# access (e.g. to SSH into this machine from elsewhere on the tailnet).
tailscale-up:
    sudo tailscale up --operator="$(whoami)" --shields-up

# Leave your Tailscale network
tailscale-down:
    sudo tailscale down

# Enable hibernation (suspend-to-disk) on this machine: creates a swap
# file big enough to hold RAM, registers it, and sets the resume= kernel
# arguments (applied on next reboot). Per-machine because it depends on
# this disk's filesystem and size. Refuses if Secure Boot is enforcing
# kernel lockdown, which blocks hibernation. Safe to re-run: it also
# repairs the swap file's SELinux label (issue #53). Check the result after
# rebooting with `ujust hibernate-check`. Use `--undo` to revert.
hibernate-setup *args:
    #!/usr/bin/env bash
    set -euo pipefail
    set -- {{args}}
    SWAPFILE=/var/swap/hibernate.swap
    SWAPDIR="$(dirname "$SWAPFILE")"
    # Policy module labeling /var/swap(/.*)? as swapfile_t. Without it the
    # file is var_t, logind can't read it, and CanHibernate fails (#53).
    SEMODULE_NAME=fedora-mojo-swapfile
    SEMODULE_CIL=/usr/share/fedora-mojo/selinux/$SEMODULE_NAME.cil
    clear_resume_kargs() {
        local k
        for k in $(rpm-ostree kargs | tr ' ' '\n' | grep -E '^resume(_offset)?=' || true); do
            rpm-ostree kargs --delete-if-present="$k"
        done
    }
    if [ "$(id -u)" -ne 0 ]; then
        exec sudo "$0" "$@"
    fi
    if [ "${1:-}" = "--undo" ]; then
        swapoff "$SWAPFILE" 2>/dev/null || true
        sed -i "\#^$SWAPFILE #d" /etc/fstab
        rm -f "$SWAPFILE"
        rmdir "$SWAPDIR" 2>/dev/null || true
        semodule -l | grep -qx "$SEMODULE_NAME" && semodule -r "$SEMODULE_NAME"
        clear_resume_kargs
        echo "Hibernation setup removed. Reboot to finish."
        exit 0
    fi
    if grep -qs '\[integrity\]\|\[confidentiality\]' /sys/kernel/security/lockdown; then
        echo "Kernel lockdown is active (Secure Boot), which disables hibernation." >&2
        echo "Disable Secure Boot in firmware to use hibernation." >&2
        exit 1
    fi
    ram_mib=$(awk '/MemTotal/{printf "%d", ($2/1024)+1}' /proc/meminfo)
    # RAM plus a little headroom for compression variance.
    size_mib=$(( ram_mib + ram_mib / 8 ))
    if ! semodule -l | grep -qx "$SEMODULE_NAME"; then
        echo "==> Installing SELinux file context for $SWAPDIR (swapfile_t)..."
        semodule -i "$SEMODULE_CIL"
    fi
    mkdir -p "$SWAPDIR"
    fstype="$(findmnt -no FSTYPE -T "$SWAPDIR")"
    if [ ! -f "$SWAPFILE" ]; then
        echo "==> Creating ${size_mib} MiB swap file at $SWAPFILE ($fstype)..."
        if [ "$fstype" = btrfs ]; then
            btrfs filesystem mkswapfile --size "${size_mib}m" "$SWAPFILE"
        else
            fallocate -l "${size_mib}M" "$SWAPFILE"
            chmod 600 "$SWAPFILE"
            mkswap "$SWAPFILE" > /dev/null
        fi
    fi
    # Files created here inherit /var's var_t, so apply the policy label to
    # the directory and file every run (also repairs older setups).
    restorecon -R "$SWAPDIR"
    label="$(stat -c %C "$SWAPFILE" | cut -d: -f3)"
    if [ "$label" != swapfile_t ]; then
        echo "$SWAPFILE is labeled $label, not swapfile_t, even after restorecon." >&2
        echo "systemd-logind won't be able to use it for hibernation." >&2
        exit 1
    fi
    grep -q "^$SWAPFILE " /etc/fstab || echo "$SWAPFILE none swap defaults,pri=0 0 0" >> /etc/fstab
    swapon --show=NAME --noheadings | grep -qx "$SWAPFILE" || swapon "$SWAPFILE"
    uuid="$(findmnt -no UUID -T "$SWAPFILE")"
    if [ "$fstype" = btrfs ]; then
        offset="$(btrfs inspect-internal map-swapfile -r "$SWAPFILE")"
    else
        offset="$(filefrag -v "$SWAPFILE" | awk '$1=="0:"{gsub(/\.\./,"",$4); print $4; exit}')"
    fi
    echo "==> Setting resume=UUID=$uuid resume_offset=$offset (applies on next boot)..."
    clear_resume_kargs
    rpm-ostree kargs --append="resume=UUID=$uuid" --append="resume_offset=$offset"
    echo "Done. Reboot, run 'ujust hibernate-check', then test with: systemctl hibernate"

# Check that hibernation and lid-close suspend-then-hibernate will actually
# work: swap file present, active and labeled swapfile_t, resume= kernel
# arguments set, and logind answering "yes" to CanHibernate and
# CanSuspendThenHibernate (issue #53).
#
# Check that hibernation works; exits non-zero on any failure
hibernate-check:
    #!/usr/bin/env bash
    set -uo pipefail
    SWAPFILE=/var/swap/hibernate.swap
    failed=0
    pass() { echo "  ok    $*"; }
    fail() { echo "  FAIL  $*"; failed=1; }
    echo "==> Hibernation health check"
    if [ ! -f "$SWAPFILE" ]; then
        fail "$SWAPFILE does not exist"
    else
        pass "$SWAPFILE exists"
        label="$(stat -c %C "$SWAPFILE" 2>/dev/null | cut -d: -f3)"
        if [ "$label" = swapfile_t ]; then
            pass "SELinux label is swapfile_t"
        else
            fail "SELinux label is ${label:-unknown}, not swapfile_t (logind can't read it)"
        fi
        if swapon --show=NAME --noheadings | grep -qx "$SWAPFILE"; then
            pass "swap file is active"
        else
            fail "swap file is not active (swapon)"
        fi
    fi
    if grep -qw 'resume=[^ ]*' /proc/cmdline && grep -qw 'resume_offset=[0-9]*' /proc/cmdline; then
        pass "resume= and resume_offset= are on the kernel command line"
    else
        fail "resume=/resume_offset= missing from the kernel command line (reboot after setup?)"
    fi
    for method in CanHibernate CanSuspendThenHibernate; do
        answer="$(busctl call org.freedesktop.login1 /org/freedesktop/login1 \
            org.freedesktop.login1.Manager "$method" 2>&1)"
        if [ "$answer" = 's "yes"' ]; then
            pass "logind $method: yes"
        else
            fail "logind $method: $answer"
        fi
    done
    if [ "$failed" -ne 0 ]; then
        echo "Hibernation is NOT working. Run 'ujust hibernate-setup' (safe to re-run), reboot, and check again." >&2
        exit 1
    fi
    echo "Hibernation looks ready."

# upower owns the battery charge limit: this recipe sets it through upower's
# hwdb override and turns upower's charge limit on (docs/adr/0006). upower
# 1.91 keeps whatever the kernel already holds instead of the hwdb value and
# never re-applies after resume, so /usr/libexec/fedora-mojo/charge-limit
# writes the same values first, again before upower starts at boot, and after
# every resume, while upower's limit is on (issue #51, docs/adr/0009).
# Needs firmware/kernel support (ThinkPad, ASUS, Dell, Framework, ...).
#   ujust battery-limit              show the current state
#   ujust battery-limit 80 [75]      stop at 80%, resume charging below 75%
#   ujust battery-limit --undo       charge to 100% again
#
# Cap battery charging to extend battery life (`--undo` to charge to 100%)
battery-limit *args:
    #!/usr/bin/env bash
    set -euo pipefail
    set -- {{args}}
    HWDB=/etc/udev/hwdb.d/61-fedora-mojo-charge-limit.hwdb
    UP=org.freedesktop.UPower
    HELPER=/usr/libexec/fedora-mojo/charge-limit
    batteries() { upower -e | grep '/battery_' || true; }
    # upower reports a threshold it leaves to the firmware as G_MAXUINT.
    prop() { busctl get-property "$UP" "$1" "$UP.Device" "$2" | awk '{print ($2 == 4294967295 ? "firmware" : $2)}'; }
    show() {
        local found=0 dev
        for dev in $(batteries); do
            found=1
            echo "${dev##*/}: supported=$(prop "$dev" ChargeThresholdSupported)" \
                "enabled=$(prop "$dev" ChargeThresholdEnabled)" \
                "start=$(prop "$dev" ChargeStartThreshold)%" \
                "end=$(prop "$dev" ChargeEndThreshold)%"
        done
        [ "$found" = 1 ] || echo "No battery found."
        # What the kernel actually holds, with a warning when it differs
        # from the limit set here (firmware rejected or reset it).
        "$HELPER" status
        if [ -f "$HWDB" ]; then echo "Limit set by ujust in $HWDB"; fi
    }
    reload_upower() {
        systemd-hwdb update
        udevadm trigger --subsystem-match=power_supply --action=change
        udevadm settle
        systemctl restart upower.service
        sleep 1
    }
    set_enabled() {
        local dev
        for dev in $(batteries); do
            if [ "$(prop "$dev" ChargeThresholdSupported)" = true ]; then
                busctl call "$UP" "$dev" "$UP.Device" EnableChargeThreshold b "$1"
            fi
        done
    }
    if [ $# -eq 0 ]; then
        show
        exit 0
    fi
    if [ "$(id -u)" -ne 0 ]; then
        exec sudo "$0" "$@"
    fi
    if [ "$1" = "--undo" ]; then
        set_enabled false
        rm -f "$HWDB"
        reload_upower
        echo "Battery charge limit removed; the battery charges to 100% again."
        show
        exit 0
    fi
    end="$1"
    start="${2:-_}"
    valid() { [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -ge 50 ] && [ "$1" -le 100 ]; }
    if ! valid "$end"; then
        echo "End limit must be a whole number from 50 to 100, got '$end'." >&2
        exit 1
    fi
    if [ "$start" != _ ]; then
        if ! [[ "$start" =~ ^[0-9]+$ ]] || [ "$start" -ge "$end" ]; then
            echo "Start threshold must be a whole number below the end limit ($end), got '$start'." >&2
            exit 1
        fi
    fi
    supported=0
    for dev in $(batteries); do
        if [ "$(prop "$dev" ChargeThresholdSupported)" = true ]; then supported=1; fi
    done
    if [ "$supported" = 0 ]; then
        echo "upower reports no battery with charge limit support on this machine" >&2
        echo "(no charge_control_*_threshold in /sys/class/power_supply/BAT*)." >&2
        exit 1
    fi
    mkdir -p "$(dirname "$HWDB")"
    printf '# Written by `ujust battery-limit`; remove with `ujust battery-limit --undo`.\nbattery:*:*:dmi:*\n  CHARGE_LIMIT=%s,%s\n' "$start" "$end" > "$HWDB"
    # upower takes the kernel's current thresholds over CHARGE_LIMIT when it
    # starts, so put ours in the kernel before restarting it.
    "$HELPER" apply --force || true
    reload_upower
    set_enabled true
    echo "Battery charge limit set to ${end}%; it is applied again at every boot and resume."
    show

# Roll back to the previous image (applies on next reboot)
rollback:
    sudo bootc rollback
    @echo "Rolled back. Reboot to boot the previous image."

# Turn the daily automatic update timer on or off
toggle-updates:
    #!/usr/bin/env bash
    set -euo pipefail
    if systemctl is-enabled -q fedora-mojo-update.timer; then
        sudo systemctl disable --now fedora-mojo-update.timer
        echo "Automatic updates disabled."
    else
        sudo systemctl enable --now fedora-mojo-update.timer
        echo "Automatic updates enabled."
    fi

# Reboot into this machine's BIOS/UEFI setup screen
bios:
    #!/usr/bin/env bash
    set -euo pipefail
    if [ ! -d /sys/firmware/efi ]; then
        echo "Rebooting to legacy BIOS from the OS is not supported." >&2
        exit 1
    fi
    read -rp "Reboot into firmware setup now? [y/N] " answer
    case "$answer" in
        [yY]*) systemctl reboot --firmware-setup ;;
        *) echo "Cancelled." ;;
    esac

# Show firmware/board details
bios-info:
    #!/usr/bin/env bash
    set -euo pipefail
    sudo bash -c '
    echo "Manufacturer: $(dmidecode -s baseboard-manufacturer)"
    echo "Product Name: $(dmidecode -s baseboard-product-name)"
    echo "Version:      $(dmidecode -s bios-version)"
    echo "Release Date: $(dmidecode -s bios-release-date)"
    '

# Show all log messages from this boot
logs-this-boot:
    sudo journalctl --no-hostname -b 0

# Show all log messages from the previous boot
logs-last-boot:
    sudo journalctl --no-hostname -b -1

# List files in /etc that differ from the image defaults in /usr/etc
check-local-overrides:
    #!/usr/bin/env bash
    diff -qr --suppress-common-lines \
        --exclude 'passwd*' --exclude 'group*' --exclude 'shadow*' \
        --exclude 'gshadow*' --exclude 'subuid*' --exclude 'subgid*' \
        --exclude machine-id --exclude adjtime --exclude fstab \
        --exclude system-connections --exclude 'ssh_host*' \
        --exclude cmdline --exclude crypttab --exclude hostname \
        --exclude localtime --exclude 'locale*' --exclude '*lock' \
        --exclude '*LOCK' --exclude .updated --exclude 'vconsole*' \
        --exclude 00-keyboard.conf --exclude grub --exclude 'system.control*' \
        --exclude default.target \
        /usr/etc /etc 2>/dev/null \
        | sed -e '/Binary files /d' -e '/Common subdirectories/d' || true

# Free disk space: unused Flatpaks, old ostree data, Podman images, and
# your private Homebrew cache (if you have one)
clean-system:
    #!/usr/bin/env bash
    set -uo pipefail
    read -rp "Also prune ALL Podman images and volumes? [y/N] " answer
    case "$answer" in
        [yY]*) podman image prune -af; podman volume prune -f ;;
    esac
    flatpak uninstall --unused -y
    sudo rpm-ostree cleanup -bm
    if [ -x "$HOME/.homebrew/bin/brew" ]; then
        "$HOME/.homebrew/bin/brew" autoremove
        "$HOME/.homebrew/bin/brew" cleanup
    fi

# Grant a FreeIPA (or any SSSD-visible) group administrator rights on this
# machine, via both sudo and polkit (GUI auth prompts). Default group:
# "sysadmins". Usage:
#   ujust admin-group                 grant to "sysadmins"
#   ujust admin-group ops             grant to group "ops"
#   ujust admin-group --remove [grp]  revoke (default "sysadmins")
#   ujust admin-group --list          show groups granted by this recipe
# Per-machine and local: it writes /etc/sudoers.d and /etc/polkit-1/rules.d
# files named fedora-mojo-admin-<group>. FreeIPA's own central sudo rules
# (sudorule) are independent of this and unaffected.
admin-group *args:
    #!/usr/bin/env bash
    set -euo pipefail
    set -- {{args}}
    if [ "$(id -u)" -ne 0 ]; then
        exec sudo "$0" "$@"
    fi
    SUDOERS_DIR=/etc/sudoers.d
    POLKIT_DIR=/etc/polkit-1/rules.d
    PREFIX=50-fedora-mojo-admin-
    mode=grant
    case "${1:-}" in
        --remove) mode=remove; shift ;;
        --list)   mode=list;   shift ;;
    esac
    if [ "$mode" = list ]; then
        found=0
        for f in "$SUDOERS_DIR/$PREFIX"*; do
            [ -e "$f" ] || continue
            echo "${f##*/$PREFIX}"
            found=1
        done
        [ "$found" = 1 ] || echo "(no groups granted by this recipe)"
        exit 0
    fi
    group="${1:-sysadmins}"
    # Strict name check: the value ends up in a sudoers line and a
    # JavaScript string, so nothing beyond POSIX group-name characters.
    if ! [[ "$group" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
        echo "Invalid group name: $group" >&2
        exit 1
    fi
    sudoers="$SUDOERS_DIR/$PREFIX$group"
    rules="$POLKIT_DIR/$PREFIX$group.rules"
    if [ "$mode" = remove ]; then
        rm -f "$sudoers" "$rules"
        echo "Removed admin rights for group '$group' (members keep any rights granted elsewhere)."
        exit 0
    fi
    if ! getent group "$group" > /dev/null; then
        echo "Warning: group '$group' is not resolvable here yet (is this machine enrolled" >&2
        echo "in FreeIPA and sssd running?). Installing the rules anyway." >&2
    fi
    tmp="$(mktemp)"
    trap 'rm -f "$tmp"' EXIT
    printf '%%%s ALL=(ALL) ALL\n' "$group" > "$tmp"
    visudo -cf "$tmp" > /dev/null
    install -m 0440 -o root -g root "$tmp" "$sudoers"
    mkdir -p "$POLKIT_DIR"
    {
        echo "// Managed by \"ujust admin-group\": members of $group authenticate as"
        echo "// themselves (not root) for polkit administrator actions."
        echo "polkit.addAdminRule(function(action, subject) {"
        echo "    return [\"unix-group:$group\"];"
        echo "});"
    } > "$rules"
    chmod 0644 "$rules"
    echo "Group '$group' now has sudo and polkit administrator rights on this machine."
    echo "Members may need to log out and back in for group membership to refresh."

# Toggle TPM2 auto-unlock of this machine's LUKS-encrypted disk(s): the
# disk unlocks at boot without a passphrase when the TPM sees the same
# Secure Boot state (PCR 7). Your passphrase keeps working as a fallback.
# Per-machine (needs a TPM2 chip and an existing LUKS passphrase); applies
# on next reboot. Run again to turn it off. See
# docs/adr/0003-opt-in-tpm2-luks-auto-unlock.md for the trade-off.
toggle-tpm2:
    #!/usr/bin/env bash
    set -euo pipefail
    if [ "$(id -u)" -ne 0 ]; then
        exec sudo "$0" "$@"
    fi
    KARG=rd.luks.options=tpm2-device=auto
    if [ ! -e /dev/tpmrm0 ] && [ ! -e /dev/tpm0 ]; then
        echo "No TPM2 device found on this machine." >&2
        exit 1
    fi
    mapfile -t devices < <(lsblk -rnpo NAME,FSTYPE | awk '$2=="crypto_LUKS"{print $1}')
    if [ ${#devices[@]} -eq 0 ]; then
        echo "No LUKS-encrypted disks found; nothing to do." >&2
        exit 1
    fi
    enrolled() { cryptsetup luksDump "$1" | grep -q 'systemd-tpm2'; }
    # State is "on" if any LUKS device already has a TPM2 token.
    on=0
    for dev in "${devices[@]}"; do
        if enrolled "$dev"; then on=1; fi
    done
    if [ "$on" = 1 ]; then
        read -rp "TPM2 auto-unlock is ON. Turn it off? [y/N] " answer
        case "$answer" in [yY]*) ;; *) echo "Cancelled."; exit 0 ;; esac
        for dev in "${devices[@]}"; do
            if enrolled "$dev"; then
                echo "==> Removing TPM2 key from $dev..."
                systemd-cryptenroll --wipe-slot=tpm2 "$dev"
            fi
        done
        rpm-ostree kargs --delete-if-present="$KARG"
        rpm-ostree initramfs --disable || true
        echo "TPM2 auto-unlock disabled. Reboot to finish; you'll be asked for your passphrase again."
        exit 0
    fi
    if ! mokutil --sb-state 2>/dev/null | grep -q 'SecureBoot enabled'; then
        echo "Warning: Secure Boot is not enabled. TPM2 auto-unlock then protects far less" >&2
        echo "(PCR 7 no longer proves the boot chain is untampered)." >&2
    fi
    read -rp "Turn TPM2 auto-unlock ON for ${devices[*]}? You will be asked for an existing disk passphrase. [y/N] " answer
    case "$answer" in [yY]*) ;; *) echo "Cancelled."; exit 0 ;; esac
    for dev in "${devices[@]}"; do
        echo "==> Enrolling TPM2 key on $dev..."
        systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 "$dev"
    done
    rpm-ostree kargs --append-if-missing="$KARG"
    rpm-ostree initramfs --enable
    echo "TPM2 auto-unlock enabled. Reboot to finish; run this recipe again to turn it off."
    echo "If the disk ever asks for the passphrase after a firmware or Secure Boot change, just enter it."

# Fingerprint unlock for the lock screen (ADR 0007): enroll a finger for
# your own account with fprintd. The login screen still asks for your
# password. `ujust fingerprint --remove` deletes all your enrolled fingers.
fingerprint *args:
    #!/usr/bin/env bash
    set -euo pipefail
    if [ "$(id -u)" -eq 0 ]; then
        echo "Run this as yourself, not as root or with sudo." >&2
        exit 1
    fi
    case "{{args}}" in
        "")
            fprintd-list "$USER" || true
            echo "Touch the sensor when asked (it takes several touches)."
            fprintd-enroll
            echo "Done. Lock the screen (Super+Escape) and touch the sensor to unlock."
            ;;
        --remove)
            fprintd-delete "$USER"
            ;;
        --list)
            fprintd-list "$USER"
            ;;
        *)
            echo "Usage: ujust fingerprint [--list | --remove]" >&2
            exit 2
            ;;
    esac

# Lock screen PIN (ADR 0007): 6 to 12 digits, typed into the lock screen's
# password field. Locks after 5 wrong tries until you unlock with your
# password. The login screen still asks for your password.
# `ujust pin --remove` deletes it, `ujust pin --status` shows it.
pin *args:
    #!/usr/bin/env bash
    set -euo pipefail
    case "{{args}}" in
        "") exec /usr/libexec/fedora-mojo/pin-auth set ;;
        --remove) exec /usr/libexec/fedora-mojo/pin-auth remove ;;
        --status) exec /usr/libexec/fedora-mojo/pin-auth status ;;
        *)
            echo "Usage: ujust pin [--status | --remove]" >&2
            exit 2
            ;;
    esac
