# Bluefin `just` files: what fedora-mojo can adopt

Reviewed: `ublue-os/bluefin` `system_files/shared/usr/share/ublue-os/just/`
(`00-entry`, `apps`, `changelog`, `default`, `shared`, `system`, `update`),
against fedora-mojo's `justfile`, `scripts/ujust` and `Containerfile`.

## What fedora-mojo has already

`update`, `brew-setup`, `chromebook-keyboard`, `install-apps`, `reset-system`,
`tailscale-up/down`, `hibernate-setup`. Bluefin has no equivalents for the
FreeIPA, Chromebook, Tailscale, hibernate or ArtCraft recipes; those are
fedora-mojo's own.

## Structural ideas

| Bluefin pattern | Value for fedora-mojo |
|---|---|
| `00-entry.just` with `_default` that lists recipes, plus `import?` of an optional `60-custom.just` | `ujust` with no args currently errors or lists everything. A friendly default and a per-machine/fleet override file (`/etc/fedora-mojo/60-custom.just`) would be cheap wins. |
| `[group('Apps')]` / `[group('System')]` and one file per theme | The justfile is growing (about 170 lines). Splitting into `system.just`, `apps.just`, `network.just` with groups makes `ujust --list` readable. |
| `set allow-duplicate-recipes`, `set ignore-comments` | Minor. `ignore-comments` keeps the long explanatory comments from being treated as recipe docs; only worth it if the comments move. |
| `gum confirm` / `gum choose` for prompts | Friendlier than `read -rp`. Needs `gum` in the image (not in Fedora repos; Charm repo or a pinned release binary, in line with the pin-everything policy). |

## Recipes worth adopting (ranked)

1. **`bios` / `bios-info`**: `systemctl reboot --firmware-setup`, plus `dmidecode`
   output. Very useful on Chromebooks where the firmware key combo is obscure.
   `dmidecode` must be installed. Low effort.
2. **`logs-this-boot` / `logs-last-boot`**: one-line `journalctl` wrappers. Good
   for supporting non-technical fleet users. Trivial.
3. **`toggle-updates`**: enable/disable `fedora-mojo-update.timer` (bluefin
   targets `uupd.timer`/`rpm-ostreed-automatic.timer`). It also guards against
   a running update, which our `update` recipe lacks:
   `systemctl is-active --quiet fedora-mojo-update.service`. Complements the
   unattended-updates spec (`docs/superpowers/specs/2026-11-28-unattended-updates-design.md`).
4. **`device-info`**: `bootc status --verbose`, `fpaste --sysinfo`, flatpak list
   to a pastebin. Needs `fpaste`; the paste target is a public pastebin, so
   consider printing to a file instead, given this is a managed fleet. The
   value is support triage.
5. **`check-local-overrides`**: `diff -r /usr/etc /etc`. Reveals per-machine
   drift from the image. Directly useful for a fleet with FreeIPA, where
   `/etc` edits (sssd, krb5) are expected but should be auditable. No new
   packages needed.
6. **`clean-system`**: podman/flatpak/ostree cleanup (`flatpak uninstall
   --unused`, `rpm-ostree cleanup -bm`). Useful on small Chromebook disks.
   Drop the Docker/linuxbrew parts; adapt to `~/.homebrew` (`brew autoremove &&
   brew cleanup` from the per-user prefix).
7. **`toggle-tpm2`** (LUKS TPM2 auto-unlock): bluefin ships a helper script
   (`/usr/bin/luks-tpm2-autounlock`). Many Chromebooks have TPM/firmware
   security chips, but it is a security trade-off for a shared fleet. Worth an
   ADR before adding. `systemd-cryptenroll` is in Fedora already, so no
   third-party dependency would be needed.
8. **`changelogs`**: reads bluefin's GitHub release notes using
   `image-info.json`. fedora-mojo has no release notes or `image-info.json`.
   Adoptable only if CI starts publishing GitHub Releases or if we add
   `/usr/share/fedora-mojo/image-info.json`; otherwise
   `rpm-ostree db diff` against the staged deployment is a cheaper
   equivalent ("what will change on next reboot").
9. **`toggle-user-motd`**: only relevant if a MOTD is shipped. Skip for now.
10. **`benchmark`, `check-idle-power-draw`**: `stress-ng`/`powerstat` are
    brew-installed in bluefin. `check-idle-power-draw` pairs well with
    `hibernate-setup` for battery-sensitive laptops, but needs `powertop`/
    `powerstat` in the image. Optional.

## Recipes that are specific to bluefin, so skip

- `enroll-secure-boot-key`: that is for ublue's akmods/Nvidia key. If we ever
  sign our own kernel modules or use shim MOK, an equivalent would be needed;
  not today.
- `bluefin-cli`, `toggle-devmode`, `dx-group`, `install-system-flatpaks`,
  `bluefin-apps`, `rebase-helper`: depend on `-dx` image variants,
  `ublue-bling`, ublue Brewfiles and `ublue-rollback-helper`. Note that bluefin's
  Homebrew is a shared `/home/linuxbrew`, which is the opposite of ADR 0002.
- `install-jetbrains-toolbox`, `install-opentabletdriver`, `bbrew`, `cncf`:
  app installers. OpenTabletDriver's udev/modprobe approach is a reusable
  pattern if tablet support is ever wanted, but it downloads the "latest"
  release unpinned, which conflicts with the supply-chain policy.
- `powerwash` (`bootc install reset --experimental`): fedora-mojo's
  `reset-system` already covers this and preserves FreeIPA identities. Borrow
  only the two-step confirmation wording if desired; it is also experimental.

## Gaps this exposes in fedora-mojo's own recipes

- **`update` does not guard against a concurrent run** of the timer service
  (bluefin checks `systemctl is-active`).
- **No `rollback` recipe.** Bluefin's `rebase-helper` aliases `rollback-helper`.
  A small `rollback` wrapping `sudo bootc rollback` would be sensible for a
  fleet.
- **No post-update user guidance.** Bluefin's `update` also upgrades user-scope
  Flatpaks; ours only handles system ones.
- **`reset-system` baseline list is hardcoded** in the recipe. Bluefin keeps
  app lists in data files (Brewfiles); a `/usr/share/fedora-mojo/flatpaks.list`
  shared by the image build, `reset-system` and `validate-image.sh` would avoid
  drift.

## Suggested first batch

A small PR adding: `bios`, `bios-info`, `logs-this-boot`, `logs-last-boot`,
`check-local-overrides`, `toggle-updates`, `rollback`, `clean-system` (podman +
flatpak + ostree + per-user brew), a no-arg `_default` listing, and an optional
`60-custom.just` import. Only `dmidecode` would be a new package. Defer `gum`,
`toggle-tpm2`, `changelogs` and `device-info`, which each need a design
decision.
