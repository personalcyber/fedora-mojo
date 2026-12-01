# cosmic-greeter FreeIPA Listing & Local-User Exclusion Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fork `cosmic-greeter-daemon` (only — the GUI frontend crate is untouched) so the COSMIC login screen (a) lists FreeIPA/SSSD domain users alongside local users, and (b) hides a configurable list of local accounts from the displayed list. Auth behavior is unchanged: any valid username, listed or not, local or domain, can still log in via greetd/PAM.

**Architecture:** Add a new Rust-toolchain builder stage to the `Containerfile` that fetches the exact source Fedora 45's `cosmic-atomic` image ships for `cosmic-greeter` (`dnf download --source`), applies a small patch to `daemon/src/main.rs`'s `GreeterProxy::get_user_data()` — the D-Bus method (`com.system76.CosmicGreeter`/`GetUserData`) that enumerates users via `pwd::Passwd::iter()` (libc/NSS `getpwent`, confirmed by reading the real upstream source — **not** AccountsService D-Bus, correcting an earlier assumption) — and rebuilds just the daemon binary. The final image stage `COPY --from=` the patched binary over the stock one, matching the existing `alsa-ucm-conf-cros` builder-stage pattern already in this Containerfile. New behavior is driven by two new keys in a new system config file the daemon reads directly, `/etc/cosmic-greeter-mojo.toml` (see Task 1 findings note for why the originally-assumed `/etc/greetd/cosmic-greeter.toml` turned out to be greetd's own unrelated launch config): `excluded_users` (list of usernames to drop from the daemon's enumerated list) and `freeipa_enabled` (bool, gates the SSSD InfoPipe query). FreeIPA users are fetched live via SSSD's `org.freedesktop.sssd.infopipe` D-Bus interface on every daemon start, converted into synthetic `pwd::Passwd` values and merged into the same `UserData` list already fed to the frontend, and the fetch fails open (local users only) if SSSD/the IPA server is unreachable.

**Tech Stack:** Rust (cargo, the daemon's existing `zbus`/`accounts-service` D-Bus dependencies), Fedora SRPM/`dnf download --source`, Podman/`Containerfile` multi-stage build, TOML config.

**Spec:** This plan's own header + the grilling transcript that produced it; tracked as [personalcyber/fedora-mojo#37](https://github.com/personalcyber/fedora-mojo/issues/37). Decisions settled during grilling:
- Fork scope: `cosmic-greeter-daemon` only, frontend crate untouched, no visual distinction between local/domain users.
- FreeIPA users enumerated via SSSD InfoPipe D-Bus directly from the daemon (not via AccountsService, which does not and will not enumerate SSSD users on this system — confirmed empirically: this system's `org.freedesktop.Accounts.User` interface has no `Hidden` property at all, only `SystemAccount`/`LocalAccount`/`Locked`).
- No caching of the domain-user enumeration; queried fresh on every greeter start.
- SSSD/IPA unreachable → fail open, local users only, never block login.
- Exclusion is display-only (hides from the list); excluded users can still type their username manually and log in.
- Exclusion list is a bespoke config key (no existing OS-level hidden-user mechanism to extend).
- Build is local-only, baked into the Containerfile at image-build time — no COPR project.

## Global Constraints

- Base image: `quay.io/fedora-ostree-desktops/cosmic-atomic:45` (do not bump as part of this work).
- Upstream source must be Fedora 45's exact shipped SRPM for `cosmic-greeter` (via `dnf download --source cosmic-greeter`), not a fresh clone of `pop-os/cosmic-greeter` — the rebuilt binary must drop in as a replacement for the one Fedora's `cosmic-atomic:45` image already ships.
- No change to greetd, PAM, or any auth path. No change to the frontend/GUI crate.
- Config keys live in a new, dedicated system config file read directly by the daemon, `/etc/cosmic-greeter-mojo.toml` — NOT `/etc/greetd/cosmic-greeter.toml`, which is greetd's own session-launch config (vt/service/default_session) and is never read by `cosmic-greeter-daemon` (corrected during Task 1 — see findings note).
- Follow this repo's pinned-commit discipline for anything fetched in the Containerfile (exact tag/commit + checksum, per the `alsa-ucm-conf-cros` and `ffpolicy` stages already in the file).
- Document the new config keys and the fork's existence in `GLOSSARY.md` and a new ADR under `docs/adr/`, per `docs/agents/domain.md`.

## Review Focus

- **Malformed/missing `excluded_users` or `freeipa_enabled` key** (admin typo, wrong type, or field omitted entirely): daemon must not crash — treat as empty exclusion list / `freeipa_enabled = false` respectively, and still show local users. (Task 3, Task 4)
- **SSSD InfoPipe unreachable or returns an error** (network down, VPN not up, `sssd` service stopped): daemon must fail open — greeter still starts and shows local users only, within a bounded time (no indefinite hang blocking the login screen). (Task 4)
- **Username collision between a local account and a domain account** (e.g. a local `jsmith` and an IPA `jsmith`): list must not show a duplicate or crash — local entry wins (local accounts are authoritative; this also matches "exclude" semantics, since an excluded local user's domain namesake should still appear). (Task 4)
- **Excluding every local user, or excluding a user who doesn't exist** (typo in config, or the last local account gets excluded): the greeter must still render a non-empty, functional login screen (showing remaining/domain users, or a manual-entry option) rather than an empty/broken list. (Task 3)
- **Upstream SRPM for Fedora 45 not matching the running image's installed `cosmic-greeter` version** (package updated upstream between image builds): Task 1's fetch step must pin and verify the exact version/release currently installed in the base image, not just "latest available," so the rebuilt binary is a true drop-in replacement. (Task 1)

---

### Task 0: File the tracking issue — DONE

**Files:** none (GitHub only)

- [x] **Step 1:** `gh` located at `/var/home/linuxbrew/.linuxbrew/bin/gh`, re-authenticated by the user.
- [x] **Step 2:** Issue created: [personalcyber/fedora-mojo#37](https://github.com/personalcyber/fedora-mojo/issues/37).
- [x] **Step 3:** Spec line above updated with the issue link.

---

### Task 1: Vendor and inspect upstream source; stand up an unmodified builder stage

This is a spike: the exact file/function names in Tasks 2–4 depend on what this task finds in real upstream source, which is not available on this machine today. Its deliverable is a working, unmodified rebuild of `cosmic-greeter-daemon` baked into the image — proof the builder stage and pinning are correct — plus a short findings note fixing the exact names Tasks 2–4 will patch.

**Files:**
- Create: `docs/superpowers/plans/2026-11-30-cosmic-greeter-daemon-findings.md` (the findings note: exact crate/file where user enumeration happens, the AccountsService call(s) used today, the data structure handed to the frontend, and the exact NEVRA of the installed `cosmic-greeter` package this was built against)
- Modify: `Containerfile` — new stage, e.g. `cosmic-greeter-daemon-builder`, inserted before `FROM quay.io/fedora-ostree-desktops/cosmic-atomic:45`
- Modify: `scripts/validate-image.sh` — add a check that the rebuilt daemon binary is the one installed (see Step 6)

**Interfaces:**
- Produces: the findings note's exact names are consumed verbatim by Tasks 2–4 — do not let those tasks guess at names this task already pinned down.

- [x] **Step 1:** Done — both the host and the pinned base image report `cosmic-greeter-1.12.0-1.fc45.x86_64`; fetched the matching SRPM via `dnf download --source`.
- [x] **Step 2:** Done — see findings note. Enumeration is `pwd::Passwd::iter()` in `daemon/src/main.rs`'s `GreeterProxy::get_user_data()`, not AccountsService D-Bus.
- [x] **Step 3:** Done — `docs/superpowers/plans/2026-11-30-cosmic-greeter-daemon-findings.md`, including the correction on `/etc/greetd/cosmic-greeter.toml` not being a daemon config file.
- [x] **Step 4:** Done — `cosmic-greeter-daemon-builder` stage added to `Containerfile`, verified locally in a scratch container before committing to the Containerfile (unmodified daemon built successfully with `cargo build --release --offline -p cosmic-greeter-daemon`, `Finished release profile [optimized] target(s)`).
- [x] **Step 5:** Done — `COPY --from=` + sha256 checksum verification added right after the existing `dnf install` line in the final stage.
- [x] **Step 6:** Done — `validate-image.sh` check added (checksum comparison, since there's no `--version` flag on this binary).
- [x] **Step 7:** Done — full `podman build` succeeded end-to-end (all 32 final-stage steps, tagged `localhost/fedora-mojo:cosmic-greeter-task1`), and `scripts/validate-image.sh localhost/fedora-mojo:cosmic-greeter-task1` reports **all checks passed**, including the new one.
- [ ] **Step 8: Commit**

```bash
git add Containerfile scripts/validate-image.sh docs/superpowers/plans/2026-11-30-cosmic-greeter-daemon-findings.md
git commit -m "build: rebuild cosmic-greeter-daemon from Fedora's pinned source as a builder stage"
```

---

### Task 2: Add and wire the two new config keys

**Dev workflow (applies to Tasks 2-4 alike):** the daemon's source isn't tracked in this repo — it's fetched fresh from Fedora's SRPM at image-build time (Task 1). Develop and run tests in the scratch checkout at the builder container's `/tmp/extracted/src` (or a fresh copy of it), then `git diff` that scratch checkout against its pristine state to produce a numbered `.patch` file under `patches/cosmic-greeter-daemon/`, which is what this repo actually tracks and what the Containerfile's builder stage applies. Each task's "Files" below name the scratch-checkout paths being edited; the commit step adds the resulting `.patch` file(s), not the scratch-checkout paths themselves.

**Files:**
- Create: a new module in the daemon crate, e.g. `daemon/src/mojo_config.rs`, with a `MojoConfig` struct (`excluded_users: Vec<String>` default empty, `freeipa_enabled: bool` default `false`) and a `MojoConfig::load() -> MojoConfig` that reads `/etc/cosmic-greeter-mojo.toml` via the `toml` crate, returning `MojoConfig::default()` on any read/parse error (missing file, malformed TOML) rather than erroring — logged via the existing `tracing` setup, not propagated.
- Modify: `daemon/Cargo.toml` — add `toml` as a dependency (serde/serde_derive already present as workspace deps).
- Modify: `Containerfile` — `COPY conf/cosmic-greeter-mojo.toml /etc/cosmic-greeter-mojo.toml` (or an equivalent default-empty file) into the final image stage; create `conf/cosmic-greeter-mojo.toml` in this repo as the shipped default (empty `excluded_users`, `freeipa_enabled = false`, with comments documenting the keys for an admin editing it post-install).
- Test: new test file/module (e.g. `daemon/src/mojo_config.rs`'s own `#[cfg(test)]` block, consistent with Rust convention for a small struct+loader).

**Interfaces:**
- Produces: `MojoConfig.excluded_users: Vec<String>`, `MojoConfig.freeipa_enabled: bool`, consumed by Task 3 and Task 4 respectively.

- [x] **Step 1-4:** Done in a scratch dev checkout (RED confirmed via `cargo test -p cosmic-greeter-daemon mojo_config` failing on missing `from_str`, then GREEN with all 3 tests passing). `MojoConfig::from_str`/`load` implemented as planned; module declared via `mod mojo_config;` in `daemon/src/main.rs` (binary-only, not part of the public lib API).
- [x] **Step 5: Commit** — generated `patches/cosmic-greeter-daemon/0001-add-mojo-config.patch` via `git diff` in the scratch checkout, verified it applies cleanly (`patch -p1 --no-backup-if-mismatch --fuzz=0`) against a fresh pristine extraction, added `conf/cosmic-greeter-mojo/cosmic-greeter-mojo.toml` (shipped default) + wired into `Containerfile`, full image rebuild + `validate-image.sh` green. Commit 3ecc8ea.

Note: `excluded_users`/`freeipa_enabled` aren't called from any live code path yet (that's Task 3/4) — `cargo build --release` dead-code-eliminates `MojoConfig` and its `CONFIG_PATH` string from the binary, confirmed directly. A security-review-suggested marker-grep check was attempted and reverted for this reason; it'll land with whichever of Task 3/4 first calls `MojoConfig::load()`.

---

### Task 3: Local-user exclusion

**Files:**
- Modify: `daemon/src/main.rs` — in `GreeterProxy::get_user_data()`, filter the `pwd::Passwd::iter()` results against `MojoConfig.excluded_users` before they're converted to `UserData` and handed to the frontend.
- Test: a `#[cfg(test)]` block alongside the new function (co-located in `daemon/src/main.rs`, or extracted to `daemon/src/lib.rs` if that's more idiomatic given `UserFilter`/`UserData` already live there — implementer's call, but keep it next to `UserFilter` for symmetry since both are pre-filters over the same `pwd::Passwd` stream).

**Interfaces:**
- Consumes: `MojoConfig.excluded_users: Vec<String>` from Task 2.
- Produces: `filter_excluded(users: Vec<pwd::Passwd>, excluded: &[String]) -> Vec<pwd::Passwd>` — Task 4 must call this (or compose it into the same filter chain) before converting to `UserData`, and must add domain users *after* this filter runs (domain users are never subject to local exclusion — Review Focus item on collision already covers the inverse case).

- [x] **Step 1-6:** Done in the scratch dev checkout. RED confirmed (`todo!()` panicked on all 3 tests), then GREEN with all 3 tests (the two planned plus a third, "excluding a nonexistent user leaves the list unchanged", for extra coverage of the Review Focus edge case). `filter_excluded` wired into `get_user_data()` right after the existing `UserFilter` filter, before the `UserData::from` conversion loop.
- [x] **Step 7: Commit** — `patches/cosmic-greeter-daemon/0002-exclude-local-users.patch` generated via `git diff` on top of patch 0001's committed state in the scratch checkout; verified both patches apply cleanly in sequence against a fresh pristine extraction. Confirmed directly that `MojoConfig`/the config-path string now survive dead-code elimination (Task 2's deferred marker-grep checks re-added to `Containerfile` and `validate-image.sh` here, since this is the task that makes them live). Full image rebuild + `validate-image.sh` green, including the marker check. Commit de8882d.

---

### Task 4: FreeIPA/SSSD InfoPipe enumeration, merged and fail-open

**Files:**
- Create: `daemon/src/sssd_infopipe.rs` — `fn list_domain_users() -> Result<Vec<pwd::Passwd>, SssdError>` (returns synthetic `pwd::Passwd` values — see Task 1 findings on why that type, not a bespoke one, is the right return type: it lets domain users flow through the exact same `UserData::from` conversion local users use) that calls `org.freedesktop.sssd.infopipe`'s user-listing method (confirm exact method name/signature against the InfoPipe D-Bus introspection on this machine: `busctl --system introspect org.freedesktop.sssd.infopipe /org/freedesktop/sssd/infopipe/Users` once that service is activated by a real query — it showed as `(activatable)` during grilling research, not yet introspected).
- Modify: `daemon/src/main.rs`'s `get_user_data()` — when `MojoConfig.freeipa_enabled` is true, call `list_domain_users()` *after* Task 3's `filter_excluded` has run (domain users are never excluded), merge with `merge_users`, and on any `SssdError` (timeout, D-Bus error, domain unreachable) log via `tracing::warn!` and continue with the local-only list instead of propagating the error up through `GreeterError`.
- Modify: `daemon/Cargo.toml` — `sssd_infopipe.rs` reuses the already-present `zbus` dependency; no new crate needed unless InfoPipe's D-Bus signature calls for one.
- Test: `#[cfg(test)]` in `sssd_infopipe.rs` for `merge_users`, with `list_domain_users` itself exercised only by Step 8's manual check (it talks to a live D-Bus service — not unit-testable without a fake bus, which is out of scope here per YAGNI; its `Result` plumbing is what Step 4's test covers, via a stubbed closure/trait rather than the real function).

**Interfaces:**
- Consumes: `MojoConfig.freeipa_enabled: bool` (Task 2), `filter_excluded` and its `Vec<pwd::Passwd>` output (Task 3).
- Produces: the final merged `Vec<pwd::Passwd>`, converted to `Vec<UserData>` exactly as local-only users were before this task — this is the end of the pipeline; no later task consumes it.

- [ ] **Step 1:** `busctl --system introspect org.freedesktop.sssd.infopipe /org/freedesktop/sssd/infopipe/Users` (this activates the service) to get the exact method signature; record it in the findings note from Task 1 if it wasn't already captured.
- [ ] **Step 2: Write the failing test** for the merge function (name it, e.g., `merge_users(local: Vec<pwd::Passwd>, domain: Vec<pwd::Passwd>) -> Vec<pwd::Passwd>`): given one local user and one distinct domain user, assert both appear in the result (covers "FreeIPA users show up").
- [x] **Step 1:** Done, with the user's help running `sudo busctl` (I lack sudo here) — confirmed `Users.ListByName(su) -> ao`, and per-user properties `name`, `uidNumber`, `gidNumber`, `homeDirectory`, `loginShell`, `gecos` on `org.freedesktop.sssd.infopipe.Users.User`. Tested live against this host's real `twojs.us` FreeIPA domain (it's genuinely domain-joined) — confirms calls require root (the daemon's actual runtime identity), not an unprivileged caller.
- [x] **Step 2-5:** Done. RED confirmed (`todo!()` panics), then GREEN with `merges_distinct_local_and_domain_users`, `local_wins_on_name_collision_with_domain`, and `falls_back_to_local_only_on_domain_fetch_error` (the latter via an extracted `apply_domain_result(local, Result<...>)` pure function, since `get_user_data()`'s D-Bus interface macro isn't directly unit-testable).
- [x] **Step 6:** Done — `list_domain_users()` implemented via `zbus::Proxy` calls (`ListByName("*", 0)` then `Properties.GetAll`-equivalent per-property `get_property` calls on each returned object path), mapping InfoPipe's properties onto `pwd::Passwd` fields 1:1 (`gecos`→`gecos`, no InfoPipe equivalent for `passwd`/hashed-password field, left `None`).
- [x] **Step 7:** Done — wired into `get_user_data()` gated on `freeipa_enabled`, via `apply_domain_result`. Provenance tracked via a `HashSet<u32>` of local UIDs captured before merging, so `run_as_user`/`load_config_as_user` only runs for genuinely local users.
- [x] **Step 8 (partial):** Confirmed the real InfoPipe interface/property shape against this host's live, genuinely domain-joined `twojs.us` FreeIPA setup (with the user's help, since it needs root). Did **not** run the actual patched `cosmic-greeter-daemon` binary live end-to-end on this host, since it would conflict with the real `cosmic-greeter-daemon.service` already managing this machine's active login session — an unacceptable risk to the live system for a research/verification step. Fail-open behavior is covered by the `falls_back_to_local_only_on_domain_fetch_error` unit test instead of a live network-disconnect test. A full live E2E check (domain users appearing on an actual booted greeter screen) should happen on a disposable test machine, not this one — noted as a follow-up on [issue #37](https://github.com/personalcyber/fedora-mojo/issues/37).
- [x] **Step 9:** Done — `cargo test -p cosmic-greeter-daemon` reports 9/9 passing (3 mojo_config + 3 exclusion_tests + 3 sssd_infopipe tests).
- [x] **Step 10: Commit** — `patches/cosmic-greeter-daemon/0003-freeipa-enumeration.patch` generated via `git diff` on top of patch 0002's committed state; verified all three patches apply cleanly in sequence against a fresh pristine extraction. Full image rebuild + `validate-image.sh` green (two build attempts hit transient RPM Fusion mirror flakiness unrelated to this code — a third attempt succeeded cleanly). Commit 4218069.

---

### Task 5: Documentation and final image validation

**Files:**
- Create: `docs/adr/00XX-fork-cosmic-greeter-daemon-for-freeipa-and-exclusion.md` (next free ADR number) — summarizing the decision to fork only the daemon, enumerate via SSSD InfoPipe directly rather than patching AccountsService, and keep exclusion display-only.
- Modify: `GLOSSARY.md` — add an entry for `excluded_users` / the fork, using this repo's existing term-entry style (see the `Brew group` entry for format).
- Modify: `scripts/validate-image.sh` — add a check that `/etc/cosmic-greeter-mojo.toml` is shipped and parses (e.g. `test -f /etc/cosmic-greeter-mojo.toml` plus a basic TOML syntax check), per the config contract from Task 2.

**Interfaces:**
- Consumes: nothing new — this task only documents and smoke-tests prior tasks' outputs.

- [x] **Step 1:** Done — `docs/adr/0004-fork-cosmic-greeter-daemon-for-freeipa-and-exclusion.md`.
- [x] **Step 2:** Done — `GLOSSARY.md` entry for "cosmic-greeter-mojo fork".
- [x] **Step 3:** Done — added a second check (`cosmic-greeter-mojo.toml parses and has both expected keys`, via `python3 -c "import tomllib; ..."`) alongside the existing "shipped" check.
- [x] **Step 4:** Done — full image build (100% cache hit, since only `validate-image.sh` changed, not the `Containerfile`) + `scripts/validate-image.sh` end-to-end: **all 79 checks passed**, including both new mojo-config checks and the marker-grep/checksum checks from earlier tasks.
- [x] **Step 5: Commit** — commit df8fac9.
