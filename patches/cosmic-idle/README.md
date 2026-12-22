# cosmic-idle patches

Patches applied, in order, to `cosmic-idle` (turns the screen off when idle, then locks the session), on top of the checksum-pinned Fedora SRPM source, with `patch -p1 --fuzz=0`, in the `cosmic-idle-builder` stage of the `Containerfile`.

- `0001-keep-the-screen-off-while-locked.patch`: while the session is locked, idle inhibitors no longer keep the screen on or turn it back on; the screen goes off even if the fade-to-black never gets drawn; a monitor that reconnects while the screen is off is turned off again. ADR 0011.

Generating a patch: check out the upstream `epoch-1.12.0` tag of https://github.com/pop-os/cosmic-idle, apply the earlier patches, edit, run `scripts/test-cosmic-idle.py target/release/cosmic-idle`, then `git diff > patches/cosmic-idle/000N-description.patch`. Bump the expected patch count in the `Containerfile` when adding one.

License: these patches are GPL-3.0-only, like the upstream source they change, not Apache-2.0 like the rest of this repo (see [`../LICENSE`](../LICENSE)). `git diff >` overwrites the license lines at the top of a patch file, so copy them back from another patch here after regenerating one; `patch` ignores them.
