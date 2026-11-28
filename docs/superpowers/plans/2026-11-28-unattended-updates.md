# Unattended Updates Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One updater script (bootc stage-only, system Flatpaks, per-user Homebrew) run daily by systemd timers and by `ujust update`.

**Architecture:** `scripts/update-all` is a bash script shipped to `/usr/libexec/fedora-mojo/update-all`; each step runs independently and the script exits non-zero if any failed. A system timer runs it as root; a systemd *user* timer runs Homebrew as each `brew`-group user. Tested with PATH stubs (host-side) and by extra checks in `scripts/validate-image.sh` (in-image).

**Tech Stack:** bash, systemd units, podman (existing CI), NetworkManager `nmcli` (metered detection).

**Spec:** `docs/superpowers/specs/2026-11-28-unattended-updates-design.md`

## Global Constraints

- bootc step is `bootc upgrade` only: never `--apply`, never reboots (stage only).
- Flatpak steps: `flatpak update --system -y --noninteractive` then `flatpak uninstall --system --unused -y --noninteractive`.
- Each step runs even if an earlier one failed; exit status is non-zero if any step failed.
- Unattended (timer) runs skip when the connection is metered; manual runs never skip.
- Homebrew runs as the owning user from `%h/.homebrew/bin/brew`, only when that file exists (ADR 0002); never as root.
- System timer: `OnCalendar=daily`, `RandomizedDelaySec`, `Persistent=true`.
- `ujust update` still requires sudo (sudo removal is a non-goal).
- No AppImage/GearLever updates, no automatic reboot.

## Review Focus

- A failing `bootc upgrade` must not stop the Flatpak steps, and the script must still exit non-zero.
- A timer run overlapping a manual `ujust update` must not run two updaters at once: the second exits cleanly with a message.
- Metered network: `--unattended` exits 0 without touching bootc/flatpak; a manual run on the same network proceeds.
- `nmcli` missing or erroring must be treated as "not metered", not as a failure.
- A user with no `~/.homebrew` must see no failed user unit (condition skips it silently).

---

### Task 1: `update-all` script with stub-based tests

**Files:**
- Create: `scripts/update-all`
- Create: `scripts/test-update-all.sh`
- Modify: `.github/workflows/build.yml` (add a step before "Build image": `run: ./scripts/test-update-all.sh`)

**Interfaces:**
- Produces: `update-all [--unattended]`. Exit 0 = all steps ok (or skipped for metered). Exit 1 = at least one step failed or lock held. Env override `FEDORA_MOJO_UPDATE_LOCK` (default `/run/fedora-mojo-update.lock`) for the lock path. Prints `==> <step>` before each step and `FAILED: <step>` on failure.

Test harness (`scripts/test-update-all.sh`): creates a temp dir of stub `bootc`, `flatpak`, `nmcli` executables that append their argv to a log file and exit with codes taken from env vars (`STUB_BOOTC_RC`, `STUB_FLATPAK_RC`, `STUB_NMCLI_OUT`, `STUB_NMCLI_RC`), prepends it to `PATH`, and runs `update-all` with `FEDORA_MOJO_UPDATE_LOCK` in the temp dir. Same `check`/failure-count style as `validate-image.sh`.

- [ ] **Step 1: Write the failing tests** in `scripts/test-update-all.sh`, one case each:
  - `happy_path`: all stubs rc 0 → exit 0; log contains exactly `bootc upgrade`, `flatpak update --system -y --noninteractive`, `flatpak uninstall --system --unused -y --noninteractive`, in that order, and no `--apply`.
  - `bootc_failure_continues`: `STUB_BOOTC_RC=1` → exit 1, flatpak update and uninstall still in log, output contains `FAILED: bootc upgrade`.
  - `flatpak_failure_exits_nonzero`: `STUB_FLATPAK_RC=1` → exit 1.
  - `metered_unattended_skips`: `STUB_NMCLI_OUT='GENERAL.METERED:yes'`, `--unattended` → exit 0, log has no bootc/flatpak lines.
  - `metered_manual_proceeds`: same nmcli, no flag → exit 0, bootc and flatpak lines present.
  - `nmcli_missing_not_metered`: stub dir without `nmcli` (and `command -v nmcli` failing), `--unattended` → exit 0, bootc/flatpak lines present.
  - `nmcli_error_not_metered`: `STUB_NMCLI_RC=1`, `--unattended` → proceeds, exit 0.
  - `lock_held_exits`: hold the lock with `flock` in a background `sleep`, run the script → exit 1, output contains `already running`, log empty.

- [ ] **Step 2: Run to verify failure:** `bash scripts/test-update-all.sh` → every case FAIL (script missing).

- [ ] **Step 3: Implement `scripts/update-all`** (`#!/usr/bin/env bash`, `set -uo pipefail`, executable). Take the lock with `exec 9>"$lock"; flock -n 9` and exit 1 with `update-all already running` if held. Metered check only when `$1 = --unattended`: `command -v nmcli` and `nmcli -t -f GENERAL.METERED device show` output containing a line starting `GENERAL.METERED:yes`; any nmcli failure means not metered. Run the three steps through a small `run_step <label> <cmd...>` helper that prints the banner, records failure, and keeps going; `exit $failed`.

- [ ] **Step 4: Run to verify pass:** `bash scripts/test-update-all.sh` → all PASS, "All tests passed.", exit 0. Also `bash -n scripts/update-all`.

- [ ] **Step 5: Commit** `scripts/update-all scripts/test-update-all.sh .github/workflows/build.yml` — `feat: add update-all script with stubbed tests`.

---

### Task 2: systemd units, Containerfile wiring, image checks

**Files:**
- Create: `conf/systemd/system/fedora-mojo-update.service`
- Create: `conf/systemd/system/fedora-mojo-update.timer`
- Create: `conf/systemd/user/fedora-mojo-brew-update.service`
- Create: `conf/systemd/user/fedora-mojo-brew-update.timer`
- Modify: `Containerfile` (after the `COPY scripts/ujust` / `chmod` lines, ~line 271)
- Modify: `scripts/validate-image.sh` (new `check`s before the final failure summary)

**Interfaces:**
- Consumes: `scripts/update-all` from Task 1, installed at `/usr/libexec/fedora-mojo/update-all` (mode 0755).
- Produces: enabled units `fedora-mojo-update.timer` (system) and `fedora-mojo-brew-update.timer` (global user).

Unit contents (values fixed by the spec): system service `Type=oneshot`, `ExecStart=/usr/libexec/fedora-mojo/update-all --unattended`, `After=network-online.target`, `Wants=network-online.target`. System timer `OnCalendar=daily`, `RandomizedDelaySec=1h`, `Persistent=true`, `WantedBy=timers.target`. User service `Type=oneshot`, `ConditionPathExists=%h/.homebrew/bin/brew`, `ExecStart=%h/.homebrew/bin/brew update` then `ExecStart=%h/.homebrew/bin/brew upgrade`. User timer same schedule keys as the system timer.

- [ ] **Step 1: Write the failing checks** in `validate-image.sh` (each via `check`):
  - script present: `test -x /usr/libexec/fedora-mojo/update-all`
  - system timer enabled: `systemctl is-enabled fedora-mojo-update.timer`
  - user timer enabled globally: `systemctl --global is-enabled fedora-mojo-brew-update.timer`
  - units verify: `systemd-analyze verify /usr/lib/systemd/system/fedora-mojo-update.service /usr/lib/systemd/system/fedora-mojo-update.timer`
  - brew service is skipped silently without Homebrew: `grep -qx 'ConditionPathExists=%h/.homebrew/bin/brew' /usr/lib/systemd/user/fedora-mojo-brew-update.service`
  - timer is catch-up capable: `grep -qx 'Persistent=true' /usr/lib/systemd/system/fedora-mojo-update.timer`

- [ ] **Step 2: Verify they fail** against the current image: `podman build -t fedora-mojo:ci -f Containerfile . && ./scripts/validate-image.sh fedora-mojo:ci` → the six new checks FAIL (CI is the fallback if a local build is impractical).

- [ ] **Step 3: Create the four unit files** per the values above, and add to the `Containerfile`: `COPY` the script to `/usr/libexec/fedora-mojo/update-all`, the system units to `/usr/lib/systemd/system/`, the user units to `/usr/lib/systemd/user/`; then one `RUN chmod 0755 ...; systemctl enable fedora-mojo-update.timer; systemctl --global enable fedora-mojo-brew-update.timer`.

- [ ] **Step 4: Verify pass:** rebuild and re-run `validate-image.sh` → all PASS including the six new checks.

- [ ] **Step 5: Commit** the unit files, `Containerfile`, `validate-image.sh` — `feat: ship update timers and wire them into the image`.

---

### Task 3: `ujust update` and docs

**Files:**
- Modify: `justfile` (the `update` recipe, lines 3-5)
- Modify: `scripts/validate-image.sh` (new check next to `check_recipe_syntax "update"`)
- Modify: `README.md` ("Ongoing updates" section ~line 254-265; the `bootc upgrade` bullet ~line 132)

**Interfaces:**
- Consumes: `/usr/libexec/fedora-mojo/update-all` (Task 2).

- [ ] **Step 1: Write the failing check:** `check "ujust update runs the all-in-one updater"` with `just --justfile /usr/share/fedora-mojo/justfile --show update | grep -q '/usr/libexec/fedora-mojo/update-all'`. Run `validate-image.sh` → FAIL.

- [ ] **Step 2: Change the recipe** so `update:` runs `sudo /usr/libexec/fedora-mojo/update-all` (comment updated to say it updates the image, Flatpaks; Homebrew is handled by the per-user timer or `brew upgrade`).

- [ ] **Step 3: Update the README:** "Ongoing updates" now describes the daily timers (image staged, never auto-rebooted — takes effect on next reboot; system Flatpaks; Homebrew for `brew`-group users while logged in), that `ujust update` runs the same updater on demand, and how to check results: `journalctl -u fedora-mojo-update.service` and `systemctl list-timers`. Fix the line ~132 bullet to match.

- [ ] **Step 4: Verify pass:** rebuild; `./scripts/validate-image.sh fedora-mojo:ci` → all PASS (including `check_recipe_syntax "update"`).

- [ ] **Step 5: Commit** — `feat: ujust update runs the all-in-one updater; document unattended updates`.
