#!/bin/bash
# Build a WSL2 kernel from upstream Linux stable + this repo's port patch.
#
# Usage: ./scripts/build.sh [kernel-version]
#   kernel-version defaults to 7.3.6
#
# Outputs: out/bzImage, out/modules.vhdx
set -euo pipefail

VER="${1:-7.3.6}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${WORK:-$ROOT/.build}"
OUT="$ROOT/out"

# Resolve which patch to use
PATCH=$(ls "$ROOT"/patches/wsl2-port-"$VER".patch 2>/dev/null | head -1 || true)
if [ -z "$PATCH" ]; then
    echo "ERROR: no patch for $VER (expected patches/wsl2-port-$VER.patch)" >&2
    exit 1
fi

CONFIG="$ROOT/configs/config-wsl-$VER"
if [ ! -f "$CONFIG" ]; then
    echo "ERROR: missing $CONFIG" >&2
    exit 1
fi

MAJOR=$(echo "$VER" | cut -d. -f1)

mkdir -p "$WORK" "$OUT"
cd "$WORK"

# ---- 1. fetch upstream ----
TARBALL="linux-$VER.tar.xz"
if [ ! -f "$TARBALL" ]; then
    echo "==> downloading $TARBALL"
    curl -fsSL --retry 3 -o "$TARBALL" \
        "https://cdn.kernel.org/pub/linux/kernel/v${MAJOR}.x/$TARBALL"
fi
ls -lh "$TARBALL"

SRC="$WORK/linux-$VER"
if [ ! -d "$SRC" ]; then
    echo "==> extracting"
    tar -xf "$TARBALL"
fi

# ---- 2. apply the port ----
cd "$SRC"
if [ ! -f .port-applied ]; then
    echo "==> applying $(basename "$PATCH")"
    patch -p1 --batch --forward < "$PATCH"
    touch .port-applied
fi

# ---- 3. configure ----
echo "==> configuring"
cp "$CONFIG" .config
make olddefconfig

RELEASE=$(make -s kernelrelease)
echo "==> building $RELEASE"

# ---- 4. build ----
make -j"$(nproc)" bzImage modules

# ---- 5. install modules to a staging tree ----
echo "==> installing modules"
rm -rf modules
mkdir -p modules
make INSTALL_MOD_PATH="$PWD/modules" modules_install

# ---- 6. pack modules.vhdx ----
echo "==> packing modules.vhdx"
STAGE="$WORK/staging"
rm -rf "$STAGE"
mkdir -p "$STAGE/$RELEASE"
cp -a "modules/lib/modules/$RELEASE" "$STAGE/$RELEASE/modules"
rm -f "$STAGE/$RELEASE/modules/build" "$STAGE/$RELEASE/modules/source"

size=$(du -bs "$STAGE" | awk '{print $1}')
size=$((size + 256 * 1024 * 1024))
files=$(find "$STAGE" | wc -l)

rm -f "$WORK/modules.img" "$OUT/modules.vhdx"
mke2fs -q -L '' -d "$STAGE" -N $((files + 4096)) -b 1024 -t ext4 \
    "$WORK/modules.img" $((size / 1024))
qemu-img convert -O vhdx "$WORK/modules.img" "$OUT/modules.vhdx"
rm -f "$WORK/modules.img"

# ---- 7. publish ----
cp arch/x86/boot/bzImage "$OUT/bzImage"
cp .config "$OUT/config-7.3.6-built"

echo
echo "Done."
ls -lh "$OUT"
echo
echo "Install: point %USERPROFILE%\\.wslconfig at $OUT/bzImage and $OUT/modules.vhdx,"
echo "         then run: wsl --shutdown"
