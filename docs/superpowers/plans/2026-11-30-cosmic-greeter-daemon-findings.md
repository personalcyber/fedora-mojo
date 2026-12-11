# cosmic-greeter-daemon findings (Task 1 spike)

Source: `cosmic-greeter-1.12.0-1.fc45.src.rpm`, fetched via `dnf download --source cosmic-greeter-1.12.0-1.fc45` (matches the exact NEVRA installed in both this host and a fresh `quay.io/fedora-ostree-desktops/cosmic-atomic:45` container — verified directly). SHA256 of the SRPM was not separately recorded by `dnf download`; the Containerfile builder stage should re-run `dnf download --source` against the pinned NEVRA rather than trust a cached file, so the source always matches whatever that exact Fedora package build produced.

Fedora carries exactly one patch on top of upstream (`0001-Make-service-a-display-manager.patch`, aliases the systemd unit as `display-manager.service`) — irrelevant to this work.

## Enumeration is NOT AccountsService D-Bus — correction to prior research

Earlier grilling-phase research assumed the daemon calls AccountsService's `org.freedesktop.Accounts` D-Bus API to enumerate users. **That's wrong.** The real mechanism, in `daemon/src/main.rs`:

```rust
#[zbus::interface(name = "com.system76.CosmicGreeter")]
impl GreeterProxy {
    async fn get_user_data(&mut self) -> Result<String, GreeterError> {
        let user_filter = UserFilter::new().await;
        let users: Vec<_> = pwd::Passwd::iter()
            .filter(|user| user_filter.filter(user))
            .collect();
        let mut user_datas = Vec::new();
        for user in users {
            let mut user_data = UserData::from(user.clone());
            run_as_user(&user, || user_data.load_config_as_user())...;
            user_datas.push(user_data);
        }
        ron::to_string(&user_datas)...
    }
}
```

- Exposed as the `GetUserData` method on D-Bus service `com.system76.CosmicGreeter`, object path `/com/system76/CosmicGreeter` (the root-owned bus seen during grilling research) — this is the exact call the frontend makes to populate the login screen.
- Enumeration is `pwd::Passwd::iter()` — a safe wrapper (crate `pwd`, vendored) around libc `getpwent()`/NSS, **not** a D-Bus call. Whatever `nsswitch.conf` resolves (files, sssd, etc.) is what this sees. If SSSD's `enumerate = true` were set for the domain, domain users would already appear here with zero code change — but per Global Constraints this plan deliberately does not require that (fail-open architecture, `enumerate = false` assumed as the IPA-side default).
- `pwd::Passwd` (vendored crate `pwd` v0.3-ish, `vendor/pwd/src/unix.rs:17-25`) is a plain public struct, freely constructible:
  ```rust
  pub struct Passwd {
      pub name: String,
      pub passwd: Option<String>,
      pub uid: u32,
      pub gid: u32,
      pub gecos: Option<String>,
      pub dir: String,
      pub shell: String,
  }
  ```
  This matters for Task 4: a domain user fetched from SSSD InfoPipe can be converted into a synthetic `pwd::Passwd` and passed through the *exact same* `UserData::from(pwd::Passwd)` conversion local users use — no parallel `UserData` construction path needed.
- `UserFilter` (`daemon/src/lib.rs:17-84`): holds `uid_min`/`uid_max` (from `/etc/login.defs`, default 1000/65000) and `homed_uids` (systemd-homed dynamic UIDs). `pub fn filter(&self, user: &pwd::Passwd) -> bool` returns false for UIDs outside that range (unless homed) or for a shell ending in `false`/`nologin`. **This filter must not be applied to domain users** — FreeIPA UID ranges commonly fall outside a local `UID_MIN..UID_MAX` window, so Task 4's merge must add domain users to `user_datas` *after* this filter, not through it.
- `UserData` (`daemon/src/lib.rs:87-100`): the struct actually returned to the frontend (serialized as RON). Relevant fields: `uid: u32`, `name: String`, `full_name: String`, plus local-only fields (`icon_opt`, `theme_opt`, `bg_state`, etc.) populated by `load_config_as_user()`, which reads the *local* user's `~/.config` — **must not be called for domain users** (no local home directory guaranteed, and it's run via `run_as_user`, which `setuid`s to the target UID — do not call this for a domain UID that doesn't exist in local `/etc/passwd`). Domain users should get `UserData::from(synthetic_passwd)` with `load_config_as_user()` skipped entirely (defaults are `Default`-derived already). _Update (ADR 0008): patch 0004 now does call it for a domain user whose home already exists and is owned by their uid, through a non-panicking copy of `run_as_user`; seteuid works for any uid, and initgroups resolves domain users through SSSD's NSS module._
- AccountsService is used elsewhere in this codebase only for the user's icon file path (`/var/lib/AccountsService/icons/<name>`, see `load_icon_as_user` in `daemon/src/lib.rs:131-136`) — read directly from the filesystem, not via D-Bus. Irrelevant to enumeration/exclusion.

## Correction: `/etc/greetd/cosmic-greeter.toml` is NOT a daemon config file

The plan's Global Constraints assumed the two new config keys (`excluded_users`, `freeipa_enabled`) could be appended to the existing `/etc/greetd/cosmic-greeter.toml`. **This is wrong and the plan must change.** That file (installed by `cosmic-greeter.spec:101`, content confirmed on the live host) is **greetd's own session-launch config**:

```toml
[terminal]
vt = "1"
[general]
service = "cosmic-greeter"
[default_session]
command = "cosmic-greeter-start"
user = "cosmic-greeter"
```

It configures how greetd launches the greeter process; the daemon (`cosmic-greeter-daemon`) never reads it, and greetd itself would reject unknown keys appended to it. The daemon's only existing config mechanism is `cosmic-config` (crate `cosmic-greeter-config`), a per-user RON-based settings store (`Config { users: HashMap<NonZeroU32, UserState>, last_user }`) keyed by UID under the user's own `~/.config` — not an admin-editable system-wide file, and not a good fit for an admin-set exclusion list or domain-enumeration toggle.

**Ruling (ledgered):** introduce a new, dedicated system config file read directly by the daemon — `/etc/cosmic-greeter-mojo.toml` — parsed with the `toml` crate (new dependency on `daemon/Cargo.toml`; `serde`/`serde_derive` are already present). Read it once at the top of `get_user_data()` (or cache it in a `OnceLock` read once at daemon startup — simplicity favors per-call read given this method isn't hot-path/high-frequency; a `OnceLock` is a reasonable refinement left to the implementer). This supersedes Q12 of the grilling transcript (which assumed a false premise); Task 2 and the plan's Global Constraints are corrected accordingly.

## SSSD InfoPipe

Not yet introspected against a live method signature in this spike (needs a real domain-joined host actively activating `org.freedesktop.sssd.infopipe`, deferred to Task 4 Step 1 as originally planned — this machine is domain-joined per `freeipa-client` in the Containerfile, but the actual bus activation + introspection is Task 4's job, not duplicated here).

## Build implications for the Containerfile builder stage

- The 150+MB `vendor-*.tar.gz` in the SRPM is Fedora's own vendored-cargo-deps bundle (matches `vendor-config-1.12.0.toml`, a `.cargo/config.toml`-equivalent `source` override) — the builder stage must unpack both the real source tarball (`cosmic-greeter-1.12.0.tar.gz`) and the vendor tarball into place, and apply `vendor-config-1.12.0.toml` as `.cargo/config.toml` so `cargo build` resolves deps from the vendor directory instead of the network (this image build has no reliable network dependency guarantee at RUN time beyond what's already pinned elsewhere in this Containerfile).
- `daemon/Cargo.toml` requires `libc`, `nix`, several `cosmic-*` workspace crates, `zbus`, `ron`, `kdl`, `whitespace-conf`, `tokio` (full), `xdg`, and optionally `zbus_systemd` (the `systemd` feature, enabled by default — keep it enabled, since `get_homed_uids()` depends on it and dropping it would silently stop excluding systemd-homed dynamic UIDs correctly). This is a workspace crate (`workspace = true` dependencies) — building just `daemon/` standalone requires either vendoring the whole workspace (`src-tree/` root, which has the workspace `Cargo.toml`) or `cargo build -p cosmic-greeter-daemon` from the workspace root. Recommend building from the workspace root and only `COPY --from=`-ing the one resulting binary (`target/release/cosmic-greeter-daemon`), to avoid fighting workspace-relative dependency resolution.
- Binary install path confirmed via spec: `%{_bindir}/cosmic-greeter-daemon` (i.e. `/usr/bin/cosmic-greeter-daemon`), matching the plan's assumption in Task 1 Step 5.
- No version string/`--version` flag found in `daemon/src/main.rs` (no `clap`, no arg parsing at all — the binary takes no CLI args). Task 1 Step 6's validate-image.sh check must use the checksum-sidecar approach, not a `--version grep`.
