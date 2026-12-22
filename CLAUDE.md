## Agent skills

### Issue tracker

Issues and specs are tracked as GitHub issues on `personalcyber/fedora-mojo` (via the `gh` CLI). See `docs/agents/issue-tracker.md`.

### Triage labels

Default five canonical roles (needs-triage, needs-info, ready-for-agent, ready-for-human, wontfix). See `docs/agents/triage-labels.md`.

### Domain docs

Single-context layout: `GLOSSARY.md` + `docs/adr/` at the repo root. See `docs/agents/domain.md`.

## Login screen (cosmic-greeter fork)

`patches/cosmic-greeter-daemon/*.patch` and then `patches/cosmic-greeter/*.patch` (frontend: login and lock screen) are applied to Fedora's pinned `cosmic-greeter` source in the `Containerfile` builder stage; see `docs/adr/0004-fork-cosmic-greeter-daemon-for-freeipa-and-exclusion.md` and `docs/adr/0005-patch-cosmic-greeter-locker-to-clear-password.md`. Settings live in `/etc/cosmic-greeter-mojo.toml` (`conf/cosmic-greeter-mojo/`).

- There is no Rust toolchain on the dev machine. To test a patch change, reproduce the builder stage in a throwaway `fedora:45` podman container (download the pinned SRPM, apply the patches with `--fuzz=0`, `cargo test --release --offline -p cosmic-greeter-daemon`), then regenerate the patch from the edited tree.
- zbus runs D-Bus method handlers outside any tokio runtime. Don't call `tokio::time::*` (or anything needing a reactor) directly from `get_user_data`; it panics and the greeter exits. Run it on its own thread with a private runtime, and test it from a non-tokio executor (`#[tokio::test]` hides this bug).

## Idle screen-off (cosmic-idle patch)

`patches/cosmic-idle/*.patch` is applied to Fedora's pinned `cosmic-idle` source in its own `Containerfile` builder stage; see `docs/adr/0011-turn-the-screen-off-while-locked.md`. `scripts/test-cosmic-idle.py <binary>` tests a build against a mock Wayland compositor and needs no GPU or session.

## CI build cache

CI builds with `scripts/build-image`, which reuses the compiled `cosmic-greeter` and `cosmic-idle` from an earlier build while their `Containerfile` stages (`<name>-builder`, `<name>-built`) and the files those copy are unchanged; see `docs/adr/0013-reuse-compiled-cosmic-programs-in-ci.md`. In those stages use one-line `COPY` only, no `ADD` or `--mount`. A plain `podman build` still works and compiles everything.
