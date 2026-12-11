# cosmic-greeter (frontend) patches

Patches applied, in order, to the `cosmic-greeter` frontend crate (the login screen and the lock screen, `src/`), on top of the same pinned Fedora SRPM source as `patches/cosmic-greeter-daemon/`. The `Containerfile` applies the daemon patches first, then these, with `patch -p1 --fuzz=0` from the source tree root, and runs `cargo test -p cosmic-greeter --lib` before building.

- `0001-locker-clear-password-on-lock-unlock-and-sleep.patch`: the lock screen kept the last password in its prompt after an unlock, showed it again on the next lock (for example after suspend), and let Enter submit it again. Issue #45, ADR 0005.

Generating a patch: same workflow as the daemon patches (scratch checkout with all earlier patches applied, `git diff > patches/cosmic-greeter/000N-description.patch`). Bump the expected frontend patch count in the `Containerfile` when adding one. The upstream `epoch-1.12.0` tag of https://github.com/pop-os/cosmic-greeter matches the SRPM tarball closely enough for the patches to apply with `--fuzz=0`, so a plain `cargo build` of that tag (with network) is a quick way to check a patch before a full image build.
