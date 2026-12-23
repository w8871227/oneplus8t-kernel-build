#!/usr/bin/env bash
set -euo pipefail

ROOT="${1:?usage: build.sh <tree-root> [baseline|monolithic]}"
MODE="${2:-baseline}"
K="$ROOT/kernel/msm-4.19"

export PATH="${CLANG_BIN:-}:$PATH"
export ARCH=arm64
export BRAND_SHOW_FLAG=oneplus
export LLVM=1
export CROSS_COMPILE=aarch64-linux-gnu-
export CLANG_TRIPLE=aarch64-linux-gnu-

if command -v ccache >/dev/null 2>&1; then
  CC_BIN="ccache clang"
else
  CC_BIN="clang"
fi

KCFLAGS_VALUE="-Wno-error=strict-prototypes -Wno-error=implicit-int -Wno-error=implicit-function-declaration -Wno-error=incompatible-pointer-types -Wno-error=designated-init -Wno-error=date-time -Wno-error=unknown-warning-option"

MAKE_ARGS=(
  O=out
  ARCH=arm64
  LLVM=1
  CC="$CC_BIN"
  KCFLAGS="$KCFLAGS_VALUE"
  OBJDUMP=aarch64-linux-gnu-objdump
  CROSS_COMPILE="$CROSS_COMPILE"
  CLANG_TRIPLE="$CLANG_TRIPLE"
)

echo "=== toolchain ==="
clang --version | head -2
ld.lld --version | head -1
aarch64-linux-gnu-gcc --version | head -1

echo "=== symlink sanity ==="
DANGLING=$(find "$K" -xtype l 2>/dev/null | wc -l)
echo "dangling symlinks: $DANGLING"
if [ "$DANGLING" -gt 0 ]; then
  find "$K" -xtype l 2>/dev/null | head -20
fi

cd "$K"

echo "=== configure ($MODE) ==="
make "${MAKE_ARGS[@]}" vendor/kona-perf_defconfig

# Save disk/RAM: no debug info in CI build
./scripts/config --file out/.config -d DEBUG_INFO
./scripts/config --file out/.config -d DEBUG_INFO_REDUCED || true

if [ "$MODE" = "monolithic" ]; then
  if [ -x "$ROOT/../action-repo/scripts/prepare_monolithic.sh" ]; then
    bash "$ROOT/../action-repo/scripts/prepare_monolithic.sh" "$ROOT"
  elif [ -x "$(dirname "$0")/prepare_monolithic.sh" ]; then
    bash "$(dirname "$0")/prepare_monolithic.sh" "$ROOT"
  else
    echo "ERROR: monolithic mode requested but prepare_monolithic.sh not found" >&2
    exit 1
  fi
fi

make "${MAKE_ARGS[@]}" olddefconfig

echo "=== build ==="
make -j"$(nproc)" "${MAKE_ARGS[@]}" Image.gz dtbs

echo "=== build outputs ==="
ls -lh out/arch/arm64/boot/Image* out/vmlinux out/System.map 2>/dev/null || true
find out/arch/arm64/boot/dts -name '*.dtb' -o -name '*.dtbo' 2>/dev/null | head -50
