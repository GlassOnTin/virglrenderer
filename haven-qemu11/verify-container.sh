#!/usr/bin/env bash
set -euxo pipefail

chmod 1777 /tmp
export DEBIAN_FRONTEND=noninteractive

apt-get update -qq
# shellcheck disable=SC2046
apt-get install -y --no-install-recommends \
  ca-certificates zstd ovmf qemu-efi-aarch64 swtpm swtpm-tools \
  $(tr '\n' ' ' < /out/runtime-apt-packages.txt)

mkdir -p /opt
zstd -dc "/out/$ARTIFACT_NAME" | tar -C /opt -xf -

# Assert zero missing shared libraries across binaries and bundled libs
MISSING="$(
  ldd /opt/qemu11/bin/qemu-system-x86_64 \
      /opt/qemu11/bin/qemu-system-aarch64 \
      /opt/qemu11/bin/qemu-img \
      /opt/qemu11/lib/*.so* 2>&1 | grep 'not found' || true
)"
if [ -n "$MISSING" ]; then
  echo "Missing shared libraries in clean Ubuntu 26.04 rootfs:" >&2
  echo "$MISSING" >&2
  exit 1
fi

/opt/qemu11/bin/qemu-system-x86_64 --version
/opt/qemu11/bin/qemu-system-aarch64 --version
/opt/qemu11/bin/qemu-img --version
/opt/qemu11/bin/qemu-system-x86_64 -device help | grep -F "virtio-vga-gl"
