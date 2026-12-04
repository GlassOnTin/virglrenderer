#!/usr/bin/env bash
set -euxo pipefail

chmod 1777 /tmp
export DEBIAN_FRONTEND=noninteractive

apt-get update -qq
apt-get install -y --no-install-recommends \
  build-essential git curl ca-certificates xz-utils zstd file binutils \
  meson ninja-build pkg-config \
  python3 python3-venv python3-pip python3-setuptools python3-wheel \
  python3-packaging python3-mako python3-yaml \
  libepoxy-dev libdrm-dev libgbm-dev libegl-dev libgles-dev \
  libvulkan-dev libglib2.0-dev libpixman-1-dev libfdt-dev zlib1g-dev \
  libslirp-dev libusb-1.0-0-dev libusbredirparser-dev \
  libgnutls28-dev libjpeg-dev libpng-dev libzstd-dev

PREFIX=/opt/qemu11
WORK=/tmp/qemu11-src
mkdir -p "$WORK/virglrenderer" "$PREFIX"

git -C "$WORK/virglrenderer" init -q
git -C "$WORK/virglrenderer" remote add origin "$VIRGL_REPO"
git -C "$WORK/virglrenderer" fetch -q --depth 1 origin "$VIRGL_COMMIT"
git -C "$WORK/virglrenderer" checkout -q --force FETCH_HEAD
test "$(git -C "$WORK/virglrenderer" rev-parse HEAD)" = "$VIRGL_COMMIT"

meson setup "$WORK/virgl-build" "$WORK/virglrenderer" \
  --prefix="$PREFIX" --libdir=lib --buildtype=release \
  -Dvenus=true -Dplatforms=egl -Dtests=false -Dfuzzer=false
ninja -C "$WORK/virgl-build"
ninja -C "$WORK/virgl-build" install

TARBALL="qemu-${QEMU_VERSION}.tar.xz"
curl -fL --retry 3 -o "$WORK/$TARBALL" "https://download.qemu.org/$TARBALL"
printf '%s  %s\n' "$QEMU_SHA256" "$WORK/$TARBALL" | sha256sum -c -
tar -xf "$WORK/$TARBALL" -C "$WORK"
patch -d "$WORK/qemu-${QEMU_VERSION}" -p1 < /work/haven-qemu11/qemu-egl-surfaceless.patch

mkdir -p "$WORK/qemu-build"
(
  cd "$WORK/qemu-build"
  PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}" \
    "$WORK/qemu-${QEMU_VERSION}/configure" \
    --prefix="$PREFIX" \
    --libdir="$PREFIX/lib" \
    --target-list=x86_64-softmmu,aarch64-softmmu \
    --enable-opengl \
    --enable-virglrenderer \
    --enable-vnc \
    --enable-slirp \
    --enable-libusb \
    --enable-usb-redir \
    --enable-tpm \
    --enable-tools \
    --disable-werror \
    --disable-docs \
    --disable-download \
    --extra-ldflags="-Wl,-rpath,$PREFIX/lib"
  ninja -j"$(nproc)"
  ninja install
)

rm -rf "$PREFIX/include" "$PREFIX/lib/pkgconfig"
find "$PREFIX/bin" "$PREFIX/lib" "$PREFIX/libexec" -type f 2>/dev/null | while IFS= read -r f; do
  if file -b "$f" | grep -q '^ELF'; then
    strip --strip-unneeded "$f" || true
  fi
done

printf '%s\n' "$VIRGL_COMMIT" > "$PREFIX/virgl-commit.txt"
printf '%s  %s\n' "$QEMU_SHA256" "$TARBALL" > "$PREFIX/qemu-sha256.txt"
printf 'prebuilt-ubuntu-26.04-aarch64\n' > "$PREFIX/install-source.txt"

# Resolve exact runtime APT packages for every dynamic library outside /opt/qemu11
find "$PREFIX/bin" "$PREFIX/lib" "$PREFIX/libexec" -type f 2>/dev/null | while IFS= read -r f; do
  if file -b "$f" | grep -q '^ELF'; then
    ldd "$f" 2>/dev/null || true
  fi
done | awk '$2 == "=>" && $3 ~ /^\// { print $3 }' | { grep -v '^/opt/qemu11/' || true; } | sort -u > /tmp/ext-libs.txt

: > /tmp/runtime-pkgs.raw
while IFS= read -r lib; do
  [ -z "$lib" ] && continue
  real_lib="$(readlink -f "$lib" || echo "$lib")"
  pkg="$(
    {
      dpkg -S "$lib" 2>/dev/null ||
      dpkg -S "/usr$lib" 2>/dev/null ||
      dpkg -S "${lib#/usr}" 2>/dev/null ||
      dpkg -S "$real_lib" 2>/dev/null ||
      dpkg -S "${real_lib#/usr}" 2>/dev/null ||
      true
    } | grep -v '^diversion by ' | head -n 1
  )"
  if [ -n "$pkg" ]; then
    echo "$pkg" | cut -d: -f1 >> /tmp/runtime-pkgs.raw
  else
    echo "UNOWNED_LIB=$lib (real=$real_lib)" >&2
    exit 1
  fi
done < /tmp/ext-libs.txt

sort -u /tmp/runtime-pkgs.raw > "$PREFIX/runtime-apt-packages.txt"
cp "$PREFIX/runtime-apt-packages.txt" /work/out/runtime-apt-packages.txt

tar -C /opt -cf - qemu11 | zstd -19 -T0 -o "/work/out/$ARTIFACT_NAME"
