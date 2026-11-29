#!/usr/bin/env bash
# Build a bootable installer ISO from a published (or local) fedora-mojo
# image via bootc-image-builder. See README.md's "Build an installable
# ISO" section for the full explanation. The default config (iso.toml)
# bakes in no credentials: the installer prompts for the first local user.
set -euo pipefail

IMAGE="${1:-ghcr.io/personalcyber/fedora-mojo:latest}"
CONFIG="${2:-iso.toml}"
OUTPUT_DIR="${3:-output}"

if [ ! -f "$CONFIG" ]; then
    echo "Config file $CONFIG not found." >&2
    exit 1
fi

mkdir -p "$OUTPUT_DIR"

# --privileged + the containers/storage bind mount are how
# bootc-image-builder works with loop devices and reuses the local image
# store; --security-opt is needed under SELinux enforcing, same as
# every published example of this command, and is a no-op otherwise.
exec sudo podman run --rm -it \
    --privileged \
    --pull=newer \
    --security-opt label=type:unconfined_t \
    -v "$(pwd)/$OUTPUT_DIR:/output" \
    -v "$(pwd)/$CONFIG:/config.toml:ro" \
    -v /var/lib/containers/storage:/var/lib/containers/storage \
    quay.io/centos-bootc/bootc-image-builder:latest \
    --type iso \
    --rootfs xfs \
    --config /config.toml \
    "$IMAGE"
