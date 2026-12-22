# cosmic-greeter-daemon patches

Patches applied, in order, on top of Fedora's `cosmic-greeter` SRPM source (`dnf download --source cosmic-greeter-1.12.0-1.fc45`, pinned by checksum in `Containerfile`) before building `cosmic-greeter-daemon`. Applied with `patch -p1` from the source tree root (the directory containing `daemon/`, `Cargo.toml`, etc.).

See `docs/superpowers/plans/2026-11-30-cosmic-greeter-daemon-findings.md` for how this source maps to upstream's `daemon/src/main.rs`/`daemon/src/lib.rs`.

Generating a patch: make the change in a scratch checkout of the extracted source (`git init` it first so `git diff` can produce the patch), run the daemon's tests there, then `git diff > patches/cosmic-greeter-daemon/000N-description.patch` from that scratch checkout once green.

License: these patches are GPL-3.0-only, like the upstream source they change, not Apache-2.0 like the rest of this repo (see [`../LICENSE`](../LICENSE)). `git diff >` overwrites the license lines at the top of a patch file, so copy them back from another patch here after regenerating one; `patch` ignores them.
