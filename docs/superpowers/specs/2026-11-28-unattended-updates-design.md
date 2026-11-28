# Unattended updates and an all-in-one updater

## Intent and why
Keep every laptop in the fleet current without anyone running anything by
hand, and give admins one command that updates everything the image ships.
Today `ujust update` only runs `sudo bootc upgrade`; Flatpaks and Homebrew
are never updated unless someone remembers.

## Goals
- A single updater script covering: bootc image, system Flatpaks, and
  per-user Homebrew.
- Runs unattended on a daily schedule.
- `ujust update` runs the same script manually (still requires root/sudo).

## Non-goals
- Dropping sudo for `ujust update` (explicitly skipped by the user).
- Automatic reboots (stage only; follow-up if wanted).
- AppImage/GearLever updates (no reliable headless path).

## Anti-goals
- Any update that interrupts a logged-in user (reboot, killing apps).
- One failing step blocking the others.
- Homebrew activity for users outside the `brew` group (ADR 0002).

## Constraints
- Image is Fedora COSMIC Atomic (bootc); `/usr` is read-only, units and
  scripts ship in the image via the `Containerfile`.
- Flatpaks are installed system-wide and pinned at build time; the updater
  deliberately moves past those pins.
- Homebrew is a private install at `$HOME/.homebrew`, so it must run as the
  owning user, not root.
- Laptops: may be asleep or on metered connections.

## Approaches considered
1. **One script + system timer + per-user Homebrew timer (chosen).** One
   code path for manual and unattended runs; Homebrew correctly runs as each
   user.
2. Use Fedora's stock `bootc-fetch-apply-updates.timer` plus separate
   Flatpak/Brew timers. Rejected: that unit applies and reboots, which the
   user ruled out, and splits logic across three places.
3. A long-running update daemon. Rejected: far more machinery than a daily
   timer needs.

## Design
- `/usr/libexec/fedora-mojo/update-all` (root): runs, each independently,
  `bootc upgrade` (stages only; never `--apply`), then
  `flatpak update --system -y --noninteractive` and
  `flatpak uninstall --system --unused -y`. Logs each step to the journal;
  exits non-zero if any step failed, but always attempts all steps.
- `fedora-mojo-update.service` (oneshot, root) runs the script.
- `fedora-mojo-update.timer`: `OnCalendar=daily`, `RandomizedDelaySec`,
  `Persistent=true`. Service skips when the connection is metered.
- `fedora-mojo-brew-update.service` + `.timer` as **systemd user units**,
  enabled globally, with `ConditionPathExists=%h/.homebrew`; runs
  `brew update && brew upgrade` from `%h/.homebrew/bin/brew`.
- `justfile` `update` recipe calls `update-all` via sudo.
- `Containerfile`: install script and units, `systemctl enable` the system
  timer, `systemctl --global enable` the user timer.
- README "Ongoing updates" section and `scripts/validate-image.sh` updated
  (script present and executable, timers enabled).

## Left to the builder
Exact schedule/delay values, metered-connection check mechanism, and log
wording.
