# Reuse compiled COSMIC programs in CI

A build took 20 to 30 minutes, and about 13 of them compiled the patched `cosmic-greeter` and `cosmic-idle`, whose source, patches and pins rarely change. CI now builds with `scripts/build-image`, which keeps the two compiled programs as small images in `ghcr.io/<owner>/fedora-mojo-build-cache` and hands them to the `Containerfile` through the `COSMIC_GREETER_BUILT` and `COSMIC_IDLE_BUILT` build arguments. Without those arguments (a plain `podman build`) everything is compiled as before.

An entry is named after a hash of the program's `Containerfile` stages (which hold the source checksum and the build commands) and of every repository file they copy, so changing a patch, a pin or a test compiles that program again, tests included. The hash does not cover Fedora's compiler or libraries: a reused program keeps the ones it was built with. The final stage still checks each program's version against the base image, its checksum and its patch markers, and now also that all its libraries are present. To force a rebuild, delete the entry from the package's page on GitHub, where unused entries can be deleted too.

Pull request builds may read the entries `master` wrote, but write their own under `pr-` names, which `master` never reads. A published image therefore only contains programs compiled from `master`, at the cost of compiling a changed patch once more after the merge.

Only the compiled programs are reused. The final stage runs in full every time, because reusing its `dnf install` layers would publish images without Fedora's latest updates.

Considered and rejected:

- podman's own `--cache-from`/`--cache-to`: its entries depend on the exact `fedora:45` image, which Fedora keeps replacing, so they would often miss for no reason, and it would also reuse the final stage's packages.
- Publishing the image the pull request built instead of building again on `master`: it has no release number, and it would let pull request builds decide what is published.
