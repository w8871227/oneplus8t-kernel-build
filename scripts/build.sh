#!/usr/bin/env bash
set -euo pipefail

ROOT="${1:?usage: build.sh <tree-root> [baseline|monolithic]}"
MODE="${2:-baseline}"
K="$ROOT/kernel/msm-4.19"
PREINTEGRATED="${SOURCE_PREINTEGRATED:-0}"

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

KCFLAGS_VALUE="-Wno-error=strict-prototypes -Wno-error=implicit-int -Wno-error=implicit-function-declaration -Wno-error=incompatible-pointer-types -Wno-error=date-time -Wno-error=unknown-warning-option"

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

if command -v ccache >/dev/null 2>&1; then
  echo "=== ccache before ==="
  ccache --version | head -1
  ccache --show-stats
  trap 'echo "=== ccache after ==="; ccache --show-stats' EXIT
fi

# OPLUS Android build normally passes all feature variables from the product
# configuration into the kernel make invocation. Export them here so that
# sub-directory Makefiles (ifeq/ifneq checks) see the same values as CFLAGS.
if [ -f "$K/oplus_native_features.mk" ]; then
  while IFS= read -r line; do
    case "$line" in
      ''|\#*) continue ;;
      *=*)
        name="${line%%=*}"
        value="${line#*=}"
        export "$name=$value"
        ;;
    esac
  done < "$K/oplus_native_features.mk"
fi
echo "OPLUS_FEATURE_UFSPLUS=${OPLUS_FEATURE_UFSPLUS:-<unset>} OPLUS_FEATURE_MEMLEAK_DETECT=${OPLUS_FEATURE_MEMLEAK_DETECT:-<unset>} OPLUS_FEATURE_PROCESS_RECLAIM=${OPLUS_FEATURE_PROCESS_RECLAIM:-<unset>}"

echo "=== symlink sanity ==="
DANGLING=$(find "$K" -xtype l 2>/dev/null | wc -l)
echo "dangling symlinks: $DANGLING"
if [ "$DANGLING" -gt 0 ]; then
  find "$K" -xtype l 2>/dev/null | head -20
fi

cd "$K"

if [ "$PREINTEGRATED" != "1" ]; then
  echo "=== configuration cleanup patches ==="
  WARNING_PATCH_DIR="$(cd "$ROOT/../action-repo/patches/warnings" && pwd)"
  (
    cd "$ROOT"
    patch_file="$WARNING_PATCH_DIR/0001-normalize-kconfig-and-defconfig.patch"
    git apply --check "$patch_file"
    git apply "$patch_file"
  )
fi

echo "=== configure ($MODE) ==="
make "${MAKE_ARGS[@]}" vendor/kona-perf_defconfig

# Save disk/RAM: no debug info in CI build
./scripts/config --file out/.config -d DEBUG_INFO
./scripts/config --file out/.config -d DEBUG_INFO_REDUCED || true
# Build split DTBO overlays like Android does
./scripts/config --file out/.config -e BUILD_ARM64_DT_OVERLAY
# Print the actual symbols involved in section mismatches for cleanup.
./scripts/config --file out/.config -e DEBUG_SECTION_MISMATCH

if [ "$MODE" = "monolithic" ] && [ "$PREINTEGRATED" = "1" ]; then
  ./scripts/config --file out/.config -d MODULES
  ./scripts/config --file out/.config -d MODVERSIONS
  ./scripts/config --file out/.config -d MODULE_SIG
  ./scripts/config --file out/.config -d MODULE_SIG_FORCE
  ./scripts/config --file out/.config -e QCA_CLD_WLAN
  for sym in QCOM_LLCC_PERFMON MSM_RDBG DVB_MPQ DVB_MPQ_DEMUX WIL6210 MSM_11AD WIGIG_SENSING_SPI; do
    ./scripts/config --file out/.config -d "$sym" || true
  done
fi

# Build only the OnePlus 8T (19805) device tree; the generic qcom reference
# dts directory is incomplete in the public OPLUS devicetree repo.
DTS_ROOT="$ROOT/vendor/qcom/proprietary/devicetree-4.19"
if [ -f "$DTS_ROOT/Makefile" ]; then
  sed -i 's/^[[:space:]]*subdir-y[[:space:]]*+=[[:space:]]*qcom[[:space:]]*$/# disabled for OnePlus 8T CI build: &/' "$DTS_ROOT/Makefile"
  for p in 19821 19855 19811 20809 20828 20801 20813; do
    sed -i "/^[[:space:]]*subdir-y[[:space:]]*+=[[:space:]]*${p}[[:space:]]*$/d" "$DTS_ROOT/Makefile"
  done
fi

if [ "$MODE" = "monolithic" ] && [ "$PREINTEGRATED" != "1" ]; then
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
cp out/.config out/config.txt

echo "=== build ==="
make -j"$(nproc)" "${MAKE_ARGS[@]}" Image.gz dtbs

# Assemble the single concatenated dtb expected by the boot image / AnyKernel3
# (stock order for 19805: kona-v2.1.dtb, kona-v2.dtb, kona.dtb).
DTS_OUT="out/arch/arm64/boot/dts/vendor/19805"
if [ -f "$DTS_OUT/kona-v2.1.dtb" ] && [ -f "$DTS_OUT/kona-v2.dtb" ] && [ -f "$DTS_OUT/kona.dtb" ]; then
  cat "$DTS_OUT/kona-v2.1.dtb" "$DTS_OUT/kona-v2.dtb" "$DTS_OUT/kona.dtb" > out/dtb
  echo "combined dtb: $(stat -c%s out/dtb) bytes"
else
  echo "ERROR: expected 19805 dtbs not found" >&2
  exit 1
fi

echo "=== build outputs ==="
ls -lh out/arch/arm64/boot/Image* out/vmlinux out/System.map 2>/dev/null || true
find out/arch/arm64/boot/dts -name '*.dtb' -o -name '*.dtbo' 2>/dev/null | head -50
