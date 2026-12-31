# Number releases by Fedora release and build date

Published images had only `latest` and a commit SHA as tags, and `bootc status` and the boot menu showed the version of the Fedora base image, which doesn't change when we do. Every image published from `master` (after a merge, or by the weekly rebuild) now gets a version like Fedora's Atomic desktops use, `<Fedora release>.<YYYYMMDD>.<N>` (`45.20261222.0`). It is the `org.opencontainers.image.version` label (what bootc shows), `IMAGE_VERSION` in os-release, and a registry tag next to `latest`, the Fedora release (`45`) and the commit SHA.

The date is the UTC day the CI run was created, and `N` is how many publishing runs (pushes to `master` and the weekly rebuild) started earlier that day. Counting runs rather than looking for the next free registry tag means that two builds running side by side can't take the same version, and that re-running a build keeps its version (and moves its tag to the rebuilt image). The cost is that a failed build leaves a gap.

In os-release the base image's number is replaced in `VERSION`, `PRETTY_NAME` and `OSTREE_VERSION`, so the boot menu tells our releases apart. `ID` and `VERSION_ID` stay Fedora's, because dnf and other tools depend on them. Pull request and local builds are `45.0.dev`, so they can't be mistaken for a release.

Once the image is pushed, a separate CI job creates a git tag and a GitHub release with the same number, with notes generated from the merged pull requests, so the number and its changes can be seen on GitHub. It is separate because it needs write access to the repository, which the build job, also run for pull requests, shouldn't have.

Moving to a new Fedora release means changing the default `IMAGE_VERSION` in the `Containerfile` together with the base image tag; the build fails if they disagree.

Considered and rejected: the CI run number as the last part (unique, but it doesn't restart each day as Fedora's does).
