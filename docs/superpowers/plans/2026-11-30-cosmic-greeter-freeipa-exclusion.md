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

- [ ] **Step 1:** On a Fedora 45 host (or inside a throwaway `quay.io/fedora-ostree-desktops/cosmic-atomic:45` container), run `rpm -q cosmic-greeter --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n'` to get the exact NEVRA this image ships, and `dnf download --source cosmic-greeter-<that-NEVRA>` to fetch the matching SRPM (not just "latest").
- [ ] **Step 2:** Unpack the SRPM (`rpm2cpio ... | cpio -idmv`, then extract the actual tarball/patches it references) and locate the enumeration logic: grep for `AccountsService`, `org.freedesktop.Accounts`, `ListCachedUsers`, or similar in the extracted source tree.
- [ ] **Step 3:** Write `docs/superpowers/plans/2026-11-30-cosmic-greeter-daemon-findings.md` recording: the source crate path, the exact function(s) that build the user list, the exact type/struct handed to the frontend (field names), the SRPM's exact NEVRA and download URL/checksum, and confirmation of whether `com.system76.CosmicGreeter`'s own D-Bus interface (seen at `busctl --system list` as root-owned) exposes anything relevant.
- [ ] **Step 4:** Add a `cosmic-greeter-daemon-builder` stage to `Containerfile`: start from a Rust builder image (match the existing `ffpolicy-builder` pattern — pin a specific `rust:<version>-slim` or similar tag by digest), `dnf download --source` the pinned SRPM inside the stage (or `COPY` it in from a repo-local cache if offline builds are required — match whatever this repo already does for reproducibility; check `ffpolicy`'s pinned-tarball-plus-sha256 pattern for precedent), unpack, and `cargo build --release` the **unmodified** daemon to prove the toolchain and dependencies resolve.
- [ ] **Step 5:** In the final image stage, add `COPY --from=cosmic-greeter-daemon-builder /path/to/target/release/cosmic-greeter-daemon /usr/bin/cosmic-greeter-daemon` (adjust path per Step 1's findings) immediately after the existing `dnf install` line, and add a `test -f`/`rpm -q`-style verification following this Containerfile's established pattern (see the `alsa-ucm-conf-cros` stage for the idiom).
- [ ] **Step 6:** Add a check to `scripts/validate-image.sh`: `check "cosmic-greeter-daemon is the fedora-mojo rebuild" "cosmic-greeter-daemon --version | grep -q <marker>"` — if the upstream binary has no version/marker string to grep, instead compare the installed binary's checksum against a checksum baked in by the builder stage (e.g. a sidecar file written in Step 5).
- [ ] **Step 7:** Build the image (`podman build` per this repo's existing build process) and confirm it builds successfully and boots to the greeter unchanged (manual check — no new behavior yet, this task only proves the rebuild pipeline).
- [ ] **Step 8: Commit**

```bash
git add Containerfile scripts/validate-image.sh docs/superpowers/plans/2026-11-30-cosmic-greeter-daemon-findings.md
git commit -m "build: rebuild cosmic-greeter-daemon from Fedora's pinned source as a builder stage"
```

---

### Task 2: Add and wire the two new config keys

**Files:**
- Create: a new module in the daemon crate, e.g. `daemon/src/mojo_config.rs`, with a `MojoConfig` struct (`excluded_users: Vec<String>` default empty, `freeipa_enabled: bool` default `false`) and a `MojoConfig::load() -> MojoConfig` that reads `/etc/cosmic-greeter-mojo.toml` via the `toml` crate, returning `MojoConfig::default()` on any read/parse error (missing file, malformed TOML) rather than erroring — logged via the existing `tracing` setup, not propagated.
- Modify: `daemon/Cargo.toml` — add `toml` as a dependency (serde/serde_derive already present as workspace deps).
- Modify: `Containerfile` — `COPY conf/cosmic-greeter-mojo.toml /etc/cosmic-greeter-mojo.toml` (or an equivalent default-empty file) into the final image stage; create `conf/cosmic-greeter-mojo.toml` in this repo as the shipped default (empty `excluded_users`, `freeipa_enabled = false`, with comments documenting the keys for an admin editing it post-install).
- Test: new test file/module (e.g. `daemon/src/mojo_config.rs`'s own `#[cfg(test)]` block, consistent with Rust convention for a small struct+loader).

**Interfaces:**
- Produces: `MojoConfig.excluded_users: Vec<String>`, `MojoConfig.freeipa_enabled: bool`, consumed by Task 3 and Task 4 respectively.

- [ ] **Step 1: Write the failing test** — a parsing test asserting that a TOML string `excluded_users = ["svc_backup"]\nfreeipa_enabled = true` parses into those exact field values, and a second test asserting an empty TOML string parses with `excluded_users == vec![]` and `freeipa_enabled == false` (covers the Review Focus item: malformed/missing key must not crash), and a third test asserting a malformed TOML string (e.g. `excluded_users = "not-a-list"`) causes `MojoConfig::load()`'s caller-facing behavior (parse-from-str helper, not the file-reading wrapper) to fall back to defaults rather than panic.
- [ ] **Step 2: Run the tests to verify they fail** (type doesn't exist yet) — `cargo test -p cosmic-greeter-daemon mojo_config -- --nocapture`.
- [ ] **Step 3: Implement `MojoConfig`** with `#[derive(serde::Deserialize, Default)]` and `#[serde(default)]` on both fields, plus a pure `MojoConfig::from_str(s: &str) -> MojoConfig` (defaults on parse error — this is what Step 1's malformed-TOML test exercises) and a thin `MojoConfig::load() -> MojoConfig` that reads `/etc/cosmic-greeter-mojo.toml` and calls `from_str`, defaulting on a missing file too.
- [ ] **Step 4: Run the tests to verify they pass.**
- [ ] **Step 5: Commit**

```bash
git add daemon/src/mojo_config.rs daemon/Cargo.toml daemon/src/main.rs conf/cosmic-greeter-mojo.toml Containerfile
git commit -m "feat: add /etc/cosmic-greeter-mojo.toml with excluded_users and freeipa_enabled keys"
```

---

### Task 3: Local-user exclusion

**Files:**
- Modify: `daemon/src/main.rs` — in `GreeterProxy::get_user_data()`, filter the `pwd::Passwd::iter()` results against `MojoConfig.excluded_users` before they're converted to `UserData` and handed to the frontend.
- Test: a `#[cfg(test)]` block alongside the new function (co-located in `daemon/src/main.rs`, or extracted to `daemon/src/lib.rs` if that's more idiomatic given `UserFilter`/`UserData` already live there — implementer's call, but keep it next to `UserFilter` for symmetry since both are pre-filters over the same `pwd::Passwd` stream).

**Interfaces:**
- Consumes: `MojoConfig.excluded_users: Vec<String>` from Task 2.
- Produces: `filter_excluded(users: Vec<pwd::Passwd>, excluded: &[String]) -> Vec<pwd::Passwd>` — Task 4 must call this (or compose it into the same filter chain) before converting to `UserData`, and must add domain users *after* this filter runs (domain users are never subject to local exclusion — Review Focus item on collision already covers the inverse case).

- [ ] **Step 1: Write the failing test** for `filter_excluded`: given a `Vec<pwd::Passwd>` including one entry whose `.name` matches an entry in `excluded`, assert the returned list omits it and retains all others, case-sensitively (NSS usernames are case-sensitive on this system).
- [ ] **Step 2: Write a second failing test** covering the Review Focus edge case: `excluded` lists every name in the input (or a name not present at all) — assert `filter_excluded` returns an empty (or unchanged) list without panicking.
- [ ] **Step 3: Run tests to verify they fail.**
- [ ] **Step 4: Implement `filter_excluded`** as a pure function over `Vec<pwd::Passwd>`.
- [ ] **Step 5: Wire `filter_excluded` into `get_user_data()`**: after `pwd::Passwd::iter().filter(|user| user_filter.filter(user))`, apply `filter_excluded` with `MojoConfig::load().excluded_users` before the `UserData::from` conversion loop.
- [ ] **Step 6: Run tests to verify they pass.**
- [ ] **Step 7: Commit**

```bash
git add daemon/src/main.rs
git commit -m "feat: hide excluded local users from the greeter's user list"
```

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
- [ ] **Step 3: Write the failing test** for the Review Focus dedup case: a local user and a domain user share the same `.name` — assert the merged result contains exactly one entry for that name and it is the local one (local wins).
- [ ] **Step 4: Write the failing test** for fail-open: using a stubbed `Result<Vec<pwd::Passwd>, SssdError>` value (don't call the real D-Bus-backed `list_domain_users` in a unit test), assert the enumeration path's `match`/fallback logic returns the (filtered) local-only list rather than propagating the error — extract the merge-or-fallback logic into a small testable function if `get_user_data()`'s own body isn't directly unit-testable due to the D-Bus interface macro.
- [ ] **Step 5: Run tests to verify they fail.**
- [ ] **Step 6: Implement `list_domain_users`** against the InfoPipe interface found in Step 1 (map each InfoPipe user record into a synthetic `pwd::Passwd` — `uid`/`gid` from InfoPipe's reported values, `shell`/`dir` from whatever InfoPipe exposes or a sane placeholder if it doesn't, since domain users never go through `run_as_user`/`load_config_as_user`), and `merge_users` with local-wins dedup by `.name`.
- [ ] **Step 7: Wire it into `get_user_data()`**: when `freeipa_enabled`, call `list_domain_users()`, `match` on its `Result`, log a warning and fall back to local-only on `Err`, otherwise `merge_users`; then convert the merged `Vec<pwd::Passwd>` to `Vec<UserData>`, calling `load_config_as_user()`/`run_as_user` only for entries that came from the local branch (track provenance through the merge, e.g. by checking membership in the original local-only `Vec` by UID, or by tagging during merge — implementer's call on the cleanest way to avoid calling `run_as_user` for a domain UID with no local account).
- [ ] **Step 8: Manual verification** (not automated — needs a real FreeIPA domain): with the test machine joined to the IPA domain, confirm domain users appear on the actual greeter screen; then disconnect network/stop `sssd` and confirm the greeter still starts and shows local users within a few seconds (no indefinite hang) — record the observed behavior in a comment on [issue #37](https://github.com/personalcyber/fedora-mojo/issues/37).
- [ ] **Step 9: Run automated tests to verify they pass.**
- [ ] **Step 10: Commit**

```bash
git add daemon/src/sssd_infopipe.rs daemon/src/main.rs daemon/Cargo.toml
git commit -m "feat: list FreeIPA/SSSD domain users on the greeter, fail open if unreachable"
```

---

### Task 5: Documentation and final image validation

**Files:**
- Create: `docs/adr/00XX-fork-cosmic-greeter-daemon-for-freeipa-and-exclusion.md` (next free ADR number) — summarizing the decision to fork only the daemon, enumerate via SSSD InfoPipe directly rather than patching AccountsService, and keep exclusion display-only.
- Modify: `GLOSSARY.md` — add an entry for `excluded_users` / the fork, using this repo's existing term-entry style (see the `Brew group` entry for format).
- Modify: `scripts/validate-image.sh` — add a check that `/etc/cosmic-greeter-mojo.toml` is shipped and parses (e.g. `test -f /etc/cosmic-greeter-mojo.toml` plus a basic TOML syntax check), per the config contract from Task 2.

**Interfaces:**
- Consumes: nothing new — this task only documents and smoke-tests prior tasks' outputs.

- [ ] **Step 1:** Write the ADR per this repo's existing ADR format (see `docs/adr/0002-isolated-homebrew-per-brew-group-user.md` for the "chosen approach, why, known consequences, rejected alternatives" structure).
- [ ] **Step 2:** Add the `GLOSSARY.md` entry.
- [ ] **Step 3:** Add the `validate-image.sh` check.
- [ ] **Step 4:** Build the full image and run `scripts/validate-image.sh` end-to-end; confirm all checks (new and pre-existing) pass.
- [ ] **Step 5: Commit**

```bash
git add docs/adr/00XX-*.md GLOSSARY.md scripts/validate-image.sh
git commit -m "docs: record the cosmic-greeter fork decision and validate it in CI"
```
