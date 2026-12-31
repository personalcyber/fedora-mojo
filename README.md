<p align="center"><img src="assets/logo-landscape.svg" alt="Fedora Mojo" width="600"></p>

# Fedora Mojo

A custom Fedora Atomic (bootc) desktop image for a small fleet of
laptops — including repurposed Chromebooks — joined to a shared
FreeIPA domain. Built on Fedora COSMIC Atomic 45.

## Executive summary

fedora-mojo turns a stock Fedora COSMIC Atomic image into a
ready-to-deploy fleet image for a household or small organization that
wants centrally managed identity, consistent desktop software, and
hardware support for commodity/repurposed laptops (notably
Chromebooks), without the maintenance burden of hand-configuring each
machine.

Every machine built from this image:

- Joins a shared **FreeIPA** domain for centralized user accounts and
  group-based privilege gating (e.g. who gets Homebrew access).
- Gets a **COSMIC** desktop with common productivity and creative
  software pre-installed — no per-machine app installs needed.
- Has working **audio and keyboard support on legacy Chromebook
  hardware**, which upstream Fedora doesn't configure out of the box.
- Can self-update via `ujust update` (a thin wrapper over `bootc
  upgrade`) and join a private network via `ujust tailscale-up`.
- Manages its own Flatpak apps and permissions (Gear Lever, Flatseal)
  without the user needing to know Flatpak's CLI.
- Ships with locked-down Firefox defaults (telemetry off, tracking
  protection on, data cleared on exit) suitable for a shared-household
  or shared-fleet browser, applied automatically with no per-user
  setup.

The image is built reproducibly from a single `Containerfile`: every
external package, binary, and Flatpak it pulls in is pinned to an
exact commit hash or checksum, and a CI pipeline rebuilds and
re-verifies the image on every change before it's published.

## Detailed feature description

### Identity and privilege management

- **FreeIPA client** (`freeipa-client`) is installed so machines can
  be enrolled into a shared FreeIPA domain for centralized Unix
  accounts, group membership, and (optionally) Kerberos/SSO.
- **Brew-group isolated Homebrew.** Membership in the FreeIPA-managed
  `brew` Unix group is what grants a user Homebrew access on this
  image. Running `ujust brew-setup` as a `brew`-group member clones
  Homebrew (pinned to an exact commit) into `$HOME/.homebrew` — a
  private, fully independent install (own core, taps, cellar) per
  user, rather than one shared installation. See
  [`docs/adr/0002-isolated-homebrew-per-brew-group-user.md`](docs/adr/0002-isolated-homebrew-per-brew-group-user.md)
  for the trade-off this made (prebuilt bottles don't apply at this
  non-standard prefix, so most formulae build from source).

### Desktop and applications

- **COSMIC desktop environment**, Fedora's COSMIC Atomic spin as the
  base, with **cosmic-greeter** as the login screen (the base image's
  default display manager; SDDM is not installed). Panel, dock, and
  theme layout are configured through COSMIC Settings rather than
  image-shipped recipes.
- **ArtCraft** office/creative suite (WordCraft, GridCraft, DeckCraft,
  PdfCraft, ...) is available from the
  [FlatPark](https://flatpark.org/collections/artcraft/) Flatpak
  repository, which is configured system-wide so the apps install
  straight from the software store. Nothing from ArtCraft is preinstalled;
  `ujust install-artcraft-office` installs the office apps (WordCraft,
  GridCraft, DeckCraft, PdfCraft) system-wide as commit-pinned
  Flatpaks during machine setup.
- **Flatpak app management**: the Flathub and FlatPark remotes are
  configured system-wide (FlatPark is also re-added at boot if missing, so
  machines installed before it joined the image pick it up on update), and **Flatseal** is installed so users can inspect and
  adjust individual Flatpak apps' sandbox permissions without the CLI.
- **LibreOffice and Thunderbird are explicitly excluded** (not present
  on this Atomic base by default, but removed defensively in case a
  future Fedora release starts bundling them) — the office/creative
  need is covered by ArtCraft instead.
- **Firefox enterprise policy** is baked in at
  `/usr/lib64/firefox/distribution/policies.json`, generated at build
  time from [`policies.yaml`](policies.yaml) via the
  [Firefox Policy Generator](https://github.com/personalcyber/firefox-policy-generator).
  Defaults: telemetry/studies/Pocket disabled, strict tracking
  protection, TLS 1.2 minimum, DNS-over-HTTPS enabled (with plaintext
  fallback deliberately *off* — see the comment in `policies.yaml` for
  how to scope an exception for your FreeIPA domain's internal names),
  sensitive permissions (camera/mic/location/notifications) blocked by
  default, and browsing data cleared on shutdown.

### Hardware support (Chromebooks and Intel graphics)

- **Legacy Chromebook audio**: `alsa-sof-firmware` and `alsa-ucm` are
  installed, plus Chromebook-specific ALSA UCM profiles from
  [alsa-ucm-conf-cros](https://github.com/WeirdTreeThing/alsa-ucm-conf-cros)
  (pinned to an exact commit) that aren't yet upstreamed into Fedora's
  own `alsa-ucm-conf`. A modprobe override forces the SOF DSP driver
  (`snd-intel-dspcfg dsp_driver=3`) so the kernel doesn't instead load
  the incompatible AVS driver on affected hardware.
- **Chromebook keyboard layout**: `ujust chromebook-keyboard` toggles
  xkeyboard-config's own upstream `chromebook` XKB model (applied via
  `localectl`, so it covers both X11 and Wayland/COSMIC sessions),
  remapping the top row to match a Chromebook's physical keycaps
  (back/forward/refresh/fullscreen, brightness, mute, volume) and
  filling in the keys these keyboards lack outright via AltGr:
  `AltGr+Backspace` = Delete, `AltGr+Up/Down/Left/Right` =
  PageUp/PageDown/Home/End. Running it again restores the standard
  layout.
- **Intel graphics / hardware video decode**: both `intel-media-driver`
  (iHD, modern Intel GPUs) and `libva-intel-driver` (i965, older/
  legacy Intel GPUs found in most Chromebooks) are installed, so
  hardware-accelerated decode works across the whole age range of
  target hardware.
- **Enhanced multimedia**: RPM Fusion (free + nonfree) is enabled just
  long enough to swap in full `ffmpeg` (replacing Fedora's patent-safe
  `ffmpeg-free`) and install the Intel VAAPI drivers above, then
  disabled again — see
  [`docs/adr/0001-nonfree-codecs-via-rpm-fusion.md`](docs/adr/0001-nonfree-codecs-via-rpm-fusion.md)
  for the licensing trade-off this represents.

### Networking and system management

- **Tailscale** (`tailscale` package) ships pre-installed, with the
  `tailscaled` service enabled but not started — joining a tailnet is
  left as a per-machine, per-user decision. `ujust tailscale-up` joins
  (defaulting to `--shields-up`, blocking inbound connections, since
  this is a laptop fleet rather than a set of servers — pass
  `--shields-up=false` directly via `tailscale up` if a machine
  genuinely needs to accept inbound tailnet connections) and `ujust
  tailscale-down` leaves.
- **`ujust` command layer**: a thin, discoverable wrapper (backed by
  [`justfile`](justfile)) around the above operations, so end users
  never need to know the underlying `bootc`/`systemctl`/`git`
  commands. Run `ujust --list` on a deployed machine to see every
  available recipe (`update`, `rollback`, `toggle-updates`, `brew-setup`,
  `chromebook-keyboard`, `tailscale-up`, `tailscale-down`, `bios`,
  `bios-info`, `logs-this-boot`, `logs-last-boot`, `check-local-overrides`,
  `clean-system`, `admin-group`, `toggle-tpm2`, `hibernate-setup`,
  `battery-limit`, `tablet-mode`, `fingerprint`, `pin`, ...). Bare `ujust` lists them too, and extra
  recipes can be dropped into `/etc/fedora-mojo/60-custom.just`.
- **Unattended updates**: a daily systemd timer stages the newest
  published image (applied on next boot, never an automatic reboot) and
  updates system Flatpaks; `ujust update` runs the same updater on
  demand — see Deployment below.
- **Branded boot splash**: a Plymouth theme shows the Fedora Mojo spark
  mark and wordmark from early boot, so machines running this image
  are clearly identifiable as Fedora Mojo rather than stock Fedora.

### Administrator access for FreeIPA groups

`ujust admin-group [group]` grants a FreeIPA (or any SSSD-visible) group
administrator rights on that machine, defaulting to `sysadmins`: it writes
a `/etc/sudoers.d` rule (validated with `visudo`) and a polkit admin rule
so members authenticate as themselves for both `sudo` and GUI prompts.
`ujust admin-group --remove [group]` revokes it and `--list` shows what
the recipe has granted. It is per-machine; FreeIPA's own central sudo
rules are separate and unaffected.

### Power management (hibernation)

Hibernation (suspend-to-disk) is allowed image-wide via a systemd-sleep
drop-in, so `systemctl hibernate` and suspend-then-hibernate are
permitted. Because it needs a swap file sized for RAM and `resume=`
kernel arguments specific to each disk, it is enabled per machine:

```sh
ujust hibernate-setup          # create swap file, set resume= kargs; reboot after
ujust hibernate-check          # after the reboot: fails loudly if hibernation won't work
ujust hibernate-setup --undo   # remove it again
```

It refuses on machines where Secure Boot enforces kernel lockdown, which
blocks hibernation.

The swap file must carry the SELinux label `swapfile_t`. With the generic
`var_t` label systemd-logind can't read it, so `CanHibernate` fails with
"Permission denied" and closing the lid suspends but never hibernates
(issue #53). `ujust hibernate-setup` installs a file-context rule for
`/var/swap` and relabels it with `restorecon`; if you create or resize a
swap file there by hand, run `sudo restorecon -Rv /var/swap` afterwards.
Re-running `ujust hibernate-setup` repairs the label on older setups.

### CPU speed and BIOS power mode

The image sets the OS CPU governor to `powersave` (the correct setting
for intel_pstate) and does not cap clock speeds. If a laptop stays at
low clocks (for example ~1.0 GHz on P-cores, ~0.8 GHz on E-cores, or a
package power limit around 26 W), the cause is most often the
firmware, not Linux: set the BIOS/UEFI power mode to **Balanced** or
**Performance** instead of **Battery/Eco** (`ujust bios` reboots into
setup). Check first with `powerprofilesctl get` (should not be
`power-saver`) and
`cat /sys/firmware/acpi/platform_profile`.

Power profiles are served by the base image's tuned-ppd, which provides
the same D-Bus interface as power-profiles-daemon (`powerprofilesctl`
or COSMIC's power settings). Bluetooth is off by default:
`sudo systemctl enable --now bluetooth` when you need it.

### Screen off when idle

COSMIC turns the screen off and then locks after the time set in Settings >
Power (15 minutes unless you change it). An app that is playing a video can
keep the screen on, but only while the session is unlocked: once it is locked,
the screen goes off after that same time whatever is running. The stock
`cosmic-idle` lets the app win even on the lock screen, so the image ships a
patched one (see [ADR 0011](docs/adr/0011-turn-the-screen-off-while-locked.md)).

### Laptop power tools

Each power setting has exactly one owner, so the tools never fight
(see [ADR 0006](docs/adr/0006-one-owner-per-laptop-power-setting.md)):

| Tool | Owns | Default |
| --- | --- | --- |
| tuned + tuned-ppd (base image) | CPU governor, energy preference and turbo, platform profile, SATA link power, audio power save | On. Profiles: `power-saver`, `balanced` (switches to `balanced-battery` on battery), `performance`. |
| thermald | Thermal limits on Intel CPUs | Enabled; skipped automatically on AMD/ARM and in VMs. |
| upower (base image) | Battery charge thresholds | No limit until you set one with `ujust battery-limit`. A small helper writes the same limit again before upower starts and after every resume, because some firmware resets it. |
| powertop | Nothing: diagnostics only | Installed; its `--auto-tune` service is masked. |

power-profiles-daemon, TLP and auto-cpufreq are deliberately not
included: each would take over settings tuned-ppd already manages, and
the build fails if one appears.

```sh
powerprofilesctl set power-saver   # or use COSMIC's power settings
sudo powertop                      # see what is drawing power ("Tunables" tab)
ujust battery-limit                # show charge limit support and state, and warn if the battery ignores it
ujust battery-limit 80             # stop charging at 80% (kept across reboots and resume)
ujust battery-limit 80 75          # ...and resume charging only below 75%
ujust battery-limit --undo         # charge to 100% again
```

Charge limits need firmware support exposed by the kernel
(`/sys/class/power_supply/BAT*/charge_control_*_threshold`); ThinkPad,
ASUS, Dell, Framework, Huawei and others have it, and the recipe says
so if a machine doesn't. Avoid `powertop --auto-tune`: its changes
override tuned's until the next profile switch or reboot, and its USB
autosuspend can make some mice and keyboards stop responding. If a
laptop runs hot or throttles oddly with thermald, turn it off with
`sudo systemctl disable --now thermald`.

### Tablet mode (2-in-1 convertibles)

On a convertible laptop or Chromebook, folding the screen back into
tablet mode:

- turns the built-in keyboard, touchpad and pointing stick off (USB and
  Bluetooth keyboards and mice keep working). libinput does this itself
  whenever the kernel reports the `SW_TABLET_MODE` switch;
- makes COSMIC's on-screen keyboard pop up whenever a text field is
  focused (unless you already turned that on in Settings, Accessibility,
  On-screen keyboard, in which case it is left alone);
- rotates the built-in screen to follow the accelerometer.

Folding it back undoes all three and hides the on-screen keyboard. On the
login and lock screens, tap the keyboard button at the bottom to show the
on-screen keyboard; fingerprint and PIN unlock (below) also work.
Laptops that can't fold are not affected: nothing runs on them. See
[ADR 0010](docs/adr/0010-tablet-mode-on-2-in-1-convertibles.md).

Chromebooks whose embedded controller reports a hinge angle but no
tablet-mode switch get one made from the angle (tablet from 200 degrees,
laptop again below 160).

```sh
ujust tablet-mode                  # what this machine reports: switch, lid angle, accelerometer, current mode
ujust tablet-mode off              # never change anything when folded (then reboot); `on` undoes it
ujust tablet-mode rotation off     # keep the screen as it is in tablet mode; `on` again to rotate
ujust tablet-mode keyboard off     # don't pop the on-screen keyboard up automatically
sudo libinput debug-events         # watch "SWITCH_TOGGLE ... switch tablet-mode state 1/0" while folding
```

If a model reports tablet mode wrongly (keyboard turns off in laptop
mode, or never in tablet mode), `ujust tablet-mode off` is the quick fix.
For a lasting per-model fix, add a libinput quirk to
`/etc/libinput/local-overrides.quirks`, for example
`ModelTabletModeSwitchUnreliable=1` for a switch that lies or
`ModelTabletModeNoSuspend=1` for a keyboard the firmware already turns
off; check it with `libinput quirks list /dev/input/eventN`. Please add
any model that needs one to issue #55 so it can ship in the image.

### Supply-chain integrity

Every external artifact the build pulls in — git repositories, RPM
Fusion release packages, AppImages, Flatpak refs, and even the Python
packages used only inside the build-time Firefox-policy stage — is
pinned to an exact commit SHA or verified against a pinned sha256
checksum, never a floating tag, branch, or "latest". The build fails
closed (via `set -eu` and explicit diff/assertion checks) rather than
silently shipping an unverified or partially-applied change if any
pinned fetch doesn't match. [`scripts/validate-image.sh`](scripts/validate-image.sh)
re-asserts all of this (currently 41 checks) against the built image
itself — no VM boot required — and CI runs it on every push and pull
request before anything is published.

## Deployment

### Prerequisites

- A machine capable of running `podman` (for building/testing
  locally) — not required if you only consume the published image.
- A target machine already running a Fedora Atomic/bootc-based OS
  (e.g. a stock Fedora COSMIC Atomic install), or one being freshly
  installed from this image's ISO/disk image.
- Network access to `ghcr.io` (or your own registry, if you publish
  elsewhere) and, for ongoing use, to your FreeIPA server and Tailscale
  coordination server.

### 1. Build (CI, automatic)

[`.github/workflows/build.yml`](.github/workflows/build.yml) builds
and validates the image on every push and pull request. On a push to
`master`, and every Sunday at 3:00 Los Angeles time to pick up Fedora's latest
updates, it also publishes the image to GHCR under these tags:

| Tag | Example | Points at |
| --- | --- | --- |
| `latest` | `latest` | The newest release. Machines follow this one by default. |
| Fedora release | `45` | The newest release built on that Fedora release. |
| Version | `45.20261222.0` | One release. |
| Commit | `<commit-sha>` | The newest release built from that commit. |

#### Version numbers

Fedora Mojo is a rolling release, numbered like Fedora's Atomic desktops:
`45.20261222.0` is the Fedora release, the build date (UTC), and a counter
that starts at 0 each day. The counter can skip a number when a build fails.
Builds that aren't published (pull requests and local builds) are `45.0.dev`.
Each version is also a [GitHub release](https://github.com/personalcyber/fedora-mojo/releases)
listing the pull requests that went into it. A weekly rebuild with no merges
since the last release has none to list.

`bootc status` shows the version of the running, staged and rollback images.
It is also in the boot menu and in `/etc/os-release` (`IMAGE_VERSION`). To put
a machine on one particular release, and later back on the rolling one:

```sh
sudo bootc switch ghcr.io/<repository_owner>/fedora-mojo:45.20261222.0   # gets no image updates while on this
sudo bootc switch ghcr.io/<repository_owner>/fedora-mojo:latest
```

See [ADR 0012](docs/adr/0012-number-releases-by-fedora-release-and-build-date.md).

No manual steps are required for this — merging to `master` or the weekly
rebuild triggers a publish. GitHub can start a scheduled run late when it is
busy, and turns the schedule off after 60 days without activity in the
repository; turn it back on from the workflow's page under **Actions**. To build and validate locally instead (e.g. before
opening a PR):

```sh
podman build -t fedora-mojo:local -f Containerfile .
./scripts/validate-image.sh fedora-mojo:local
```

CI builds with [`scripts/build-image`](scripts/build-image), which skips
compiling the patched COSMIC programs when nothing that goes into them has
changed. See [ADR 0013](docs/adr/0013-reuse-compiled-cosmic-programs-in-ci.md).

### 2. Build an installable ISO (optional)

`bootc install` (next section) needs *some* already-running Linux with
`podman`/`bootc` to install from — fine if you already have one handy,
but not if you're provisioning a bare machine or one of this fleet's
repurposed Chromebooks from nothing. [`scripts/build-iso.sh`](scripts/build-iso.sh)
wraps [`bootc-image-builder`](https://github.com/osbuild/bootc-image-builder)
to turn the published image into a bootable installer ISO instead:

```sh
./scripts/build-iso.sh
```

This produces `output/bootiso/install.iso`. A few things worth knowing:

- It needs `--privileged` (loop devices) and `sudo`, since
  `bootc-image-builder` builds the disk image locally rather than in a
  remote service.
- **The installer is interactive**: it asks for language, keyboard,
  installation disk, network and the first local user and password, like
  a standard Fedora install. This comes from the empty kickstart block in
  [`iso.toml`](iso.toml); without it `bootc-image-builder` generates an
  unattended install. It wipes the disk you select, so try it in a VM
  first.
- **No credentials are baked into the ISO.** Local accounts are a normal
  way to log in on this image; FreeIPA is optional. Don't add a
  `[[customizations.user]]` section to `iso.toml` -- it would put a
  credential in an ISO that gets copied around. To use a different
  config, pass its path as the second argument.
- By default this builds from the published `:latest` image; pass a
  different ref as the first argument (e.g.
  `./scripts/build-iso.sh ghcr.io/<owner>/fedora-mojo:45.20261222.0`) to
  build from a specific build instead.

### 3. Provision a new machine from the image

Fedora Atomic images are installed via `bootc install`, typically from
a live/rescue environment booted against the container image itself —
either the ISO from the previous step, or any other Linux with
`podman`/`bootc` available:

```sh
sudo bootc install to-disk \
  --source ghcr.io/<repository_owner>/fedora-mojo:latest \
  /dev/<target-disk>
```

Consult [bootc's installation documentation](https://containers.github.io/bootc/)
for the full set of `bootc install` modes (`to-disk`, `to-existing-root`,
`to-filesystem`) and pick whichever matches how you're provisioning —
a brand-new disk, replacing an existing OS in place, or targeting an
already-partitioned filesystem.

### 4. First boot

On first boot:

1. **Log in** as the local user you created in the installer.
2. **Optionally join FreeIPA** with `sudo ipa-client-install --mkhomedir`
   (provided by the pre-installed `freeipa-client` package) pointed at
   your FreeIPA server. `--mkhomedir` creates each FreeIPA user's home
   directory the first time they log in; without it they have none. If
   the machine is already enrolled without it, run
   `sudo authselect enable-feature with-mkhomedir` and
   `sudo systemctl enable --now oddjobd`. Local accounts keep working
   after enrollment.
3. **Homebrew access** is granted by membership in the `brew` group:
   add FreeIPA users to it in FreeIPA, or for a local user create the
   group and add them (`sudo groupadd brew && sudo usermod -aG brew
   <user>`). They can then run `ujust brew-setup`.
4. Run `ujust --list` to see the available recipes, and apply whichever
   are relevant to that machine — e.g. `ujust chromebook-keyboard` on
   repurposed Chromebook hardware, `ujust tailscale-up` to join your
   tailnet. `ujust install-artcraft-office` installs the ArtCraft
   office apps (needs network and sudo).

#### Login screen: hide local users and list FreeIPA users (optional)

The login screen is cosmic-greeter with a patched daemon. Its settings
live in `/etc/cosmic-greeter-mojo.toml`, which ships with safe defaults:

```toml
excluded_users = []     # usernames to hide from the user list
freeipa_enabled = false # also list FreeIPA/SSSD domain users
```

`excluded_users` is a TOML array of exact, case-sensitive usernames, for
example `excluded_users = ["johntheadmin", "svc_backup"]`.

To change them, edit the file as root (`sudo nano /etc/cosmic-greeter-mojo.toml`).
The daemon re-reads it each time the greeter asks for the user list, so
restart the greeter (`sudo systemctl restart cosmic-greeter`) or reboot to
apply a change.

- **`excluded_users`** hides accounts from the list only. A hidden user can
  still log in by typing their username, so this is not access control.
- **`freeipa_enabled = true`** lists domain users, queried live from SSSD over
  D-Bus. The machine must be enrolled in the domain (step 2 above). If the
  domain is unreachable, the list fails back to local users within
  ~8 seconds rather than blocking login indefinitely.
  - This query only sees users SSSD has already resolved into its cache.
    With SSSD's default `enumerate = false` (the default this image keeps,
    to avoid a periodic full-domain sync), that cache starts empty on a
    machine and fills in one account at a time as each one is looked up —
    in practice, the first time that person logs into this specific
    machine. A brand-new domain user still has to type their username
    manually the first time; after that, they appear in the list on that
    machine going forward, including from a cold boot.
  - Once a domain user has signed in on the machine, the login screen shows
    their own wallpaper and theme, so it matches their lock screen. Before
    that (no home directory yet) it shows the COSMIC defaults. See ADR 0008.
  - On every boot, SSSD's domain backend takes several seconds to come
    online after starting, during which this query returns successfully
    but empty — not an error. The daemon retries for up to ~7.5 seconds to
    ride that out, under a hard 10-second cap on the whole retry sequence
    (not just one attempt — a half-reachable domain can't multiply that
    into minutes), which means the **entire login screen** (local users
    included) can take close to that long to appear on any boot where
    this is enabled. That delay is the accepted cost of domain users
    reliably showing up from a cold boot rather than only after a prior
    login.
  - To instead show the full domain roster from boot — not just users
    who've already logged into this machine — at the cost of a periodic
    background sync of every domain user, set `enumerate = true` under
    that domain's section in `/etc/sssd/sssd.conf` and
    `sudo systemctl restart sssd`.
- A value of the wrong type (for example `excluded_users = "bob"`) is logged
  and treated as empty. A TOML syntax error resets both keys to their
  defaults, which turns `freeipa_enabled` back off.

#### Lock screen: unlock with a fingerprint or a PIN (optional)

Each user can unlock the **lock screen** with a fingerprint, a PIN, or
their password. The **login screen** after a boot or logout always asks
for the password, because only the password unlocks the keyring and gets
a Kerberos ticket for FreeIPA users (the Mac model). Nothing here changes
`sudo`, `su`, SSH or admin prompts: they still need the password. See
[`docs/adr/0007-fingerprint-and-pin-on-the-lock-screen-only.md`](docs/adr/0007-fingerprint-and-pin-on-the-lock-screen-only.md).

- **Fingerprint:** run `ujust fingerprint` as yourself and touch the sensor
  when asked. Then lock the screen and touch the sensor to unlock; the
  password field keeps working while the reader listens. After 5 fingers
  that don't match, the lock screen stops listening until the next lock.
  `ujust fingerprint --list` shows enrolled fingers and
  `ujust fingerprint --remove` deletes them. Needs a reader that
  [libfprint supports](https://fprint.freedesktop.org/supported-devices.html);
  without one nothing changes.
- **PIN:** run `ujust pin` as yourself and type a 6 to 12 digit PIN twice.
  On the lock screen, type the PIN into the password field. After 5 wrong
  PINs the PIN stops working until you unlock once with your password.
  `ujust pin --status` shows whether one is set, `ujust pin --remove`
  deletes it. The PIN is stored as a hash in
  `~/.local/share/fedora-mojo/pin`; don't reuse a bank card PIN.
- FreeIPA users can use both after their first login on the machine.
  Fingerprints are kept per machine in `/var/lib/fprint`, so enroll on
  each machine.
- To reset someone's PIN (for example if they forgot their password and
  you reset it), deleting `~user/.local/share/fedora-mojo/pin` is enough;
  their password always unlocks the lock screen.

### 5. Ongoing updates

Machines keep themselves current. A daily timer
(`fedora-mojo-update.timer`, with a random delay, catching up after
sleep, and skipping metered connections) runs the updater, which:

- stages the newest published image with `bootc upgrade` — it takes
  effect on the **next reboot**; machines are never rebooted
  automatically;
- updates system Flatpaks and removes unused runtimes.

Each `brew`-group user also gets a per-user timer that runs `brew update
&& brew upgrade` on their private Homebrew while they are logged in
(skipped entirely for users without `~/.homebrew`).

To update right now:

```sh
ujust update
```

This runs the same updater via `sudo`. Check what the timers did with
`systemctl list-timers` and `journalctl -u fedora-mojo-update.service`.
There's no package manager drift to manage on these machines — all
package changes ship as a new image build through the same CI pipeline
that produced the one currently running.

### Customizing for your own fleet

If you fork this for your own deployment:

- Edit [`policies.yaml`](policies.yaml) and rebuild to change Firefox's
  managed policy defaults — don't edit the generated
  `policies.json` directly, since it's overwritten on every build. In
  particular, if your FreeIPA domain has internal hostnames that don't
  resolve over DoH, add an `ExcludedDomains` entry for your domain (see
  the comment above `DNSOverHTTPS` in that file).
- The RPM Fusion release RPM checksums and the `"45"` version string in
  the Containerfile are tied to this Fedora release; bumping the base
  image to a new Fedora version means re-pinning those checksums too.
- Every other pinned commit/checksum in the Containerfile (Homebrew,
  alsa-ucm-conf-cros, the Flatpak refs, the
  Firefox Policy Generator and its pip dependencies) can be bumped
  independently — re-run `./scripts/validate-image.sh` after any such
  change to confirm nothing broke.

## Project documentation

- [`GLOSSARY.md`](GLOSSARY.md) — domain vocabulary used throughout
  this repo's issues, commits, and docs.
- [`docs/branch-protection.md`](docs/branch-protection.md) — the rules
  for `master`, and how to import them into GitHub.
- [`docs/adr/`](docs/adr/) — architecture decision records explaining
  trade-offs made along the way (nonfree codecs via RPM Fusion,
  isolated per-user Homebrew).
- [`docs/agents/`](docs/agents/) — conventions for AI coding agents
  working in this repo (issue tracker, triage labels, domain-doc
  layout).

## License

Copyright 2026 Fedora Mojo contributors.

This repository's own work (the `Containerfile`, scripts, `justfile`,
configuration, artwork and docs) is licensed under the
[Apache License 2.0](LICENSE), with one exception:

- **[`patches/`](patches/) is GPL-3.0-only.** Those files change
  [cosmic-greeter](https://github.com/pop-os/cosmic-greeter) and
  [cosmic-idle](https://github.com/pop-os/cosmic-idle), so they stay under
  the upstream license ([`patches/LICENSE`](patches/LICENSE)).

A few `ujust` recipes are adapted from
[Bluefin](https://github.com/ublue-os/bluefin), which is also Apache-2.0;
the top of the [`justfile`](justfile) lists them.

**The built image is not covered by this repository's license.** It
bundles software from Fedora, COSMIC, RPM Fusion (including nonfree
packages), Flathub and
[alsa-ucm-conf-cros](https://github.com/WeirdTreeThing/alsa-ucm-conf-cros),
and each component keeps its own license. For an RPM package, run
`rpm -q --qf '%{LICENSE}\n' <package>` on a machine running the image;
license texts are under `/usr/share/licenses/`. The image's
`cosmic-greeter`, `cosmic-greeter-daemon` and `cosmic-idle` binaries are
rebuilt from the Fedora source packages pinned in the
[`Containerfile`](Containerfile) plus the patches in this repository.
