#!/usr/bin/env bash
# Convert the OnePlus 8T OOS 13.1 kernel build to a fully monolithic build
# (all stock modules built into the kernel, CONFIG_MODULES=n).
set -euo pipefail

ROOT="${1:?usage: prepare_monolithic.sh <tree-root>}"
K="$ROOT/kernel/msm-4.19"
V="$ROOT/vendor"
CFG="$K/out/.config"

WLAN_SRC="$V/qcom/opensource/wlan"
AUDIO_SRC="$V/qcom/opensource/audio-kernel"
DM_SRC="$V/qcom/opensource/data-kernel"
OPLUS_AUDIO="$V/oplus/kernel_4.19/audio"
ZSTD_PATCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../patches/zstd" && pwd)"
WARNING_PATCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../patches/warnings" && pwd)"

cfg() { "$K/scripts/config" --file "$CFG" "$@"; }

echo "=== [monolithic] kernel config ==="
# Disable loadable modules entirely (this also disables MODVERSIONS / MODULE_SIG)
cfg -d MODULES || true
cfg -d MODVERSIONS || true
cfg -d MODULE_SIG || true
cfg -d MODULE_SIG_FORCE || true
# WLAN in-tree
cfg -e QCA_CLD_WLAN
# Keep optional/unrelated stock modules out of the way (not needed on 8T daily use)
for sym in QCOM_LLCC_PERFMON MSM_RDBG DVB_MPQ DVB_MPQ_DEMUX WIL6210 MSM_11AD WIGIG_SENSING_SPI; do
  cfg -d "$sym" || true
done

echo "=== [monolithic] zstd 1.5.7 patches ==="
(
  cd "$K"
  for patch_file in "$ZSTD_PATCH_DIR"/*.patch; do
    echo "applying $(basename "$patch_file")"
    git apply --check "$patch_file"
    git apply "$patch_file"
  done
)

echo "=== [monolithic] audio techpack ==="
rm -rf "$K/techpack/audio"
cp -a "$AUDIO_SRC" "$K/techpack/audio"

# Fix hardcoded Android-tree paths for in-tree kbuild
grep -rlF 'KDIR := $(TOP)/kernel/msm-4.19' "$K/techpack/audio" | while read -r f; do
  sed -i 's#KDIR := \$(TOP)/kernel/msm-4.19#KDIR := $(srctree)#' "$f"
done
grep -rlF 'AUDIO_BLD_DIR := $(shell pwd)/kernel/msm-4.19' "$K/techpack/audio" | while read -r f; do
  sed -i 's#AUDIO_BLD_DIR := \$(shell pwd)/kernel/msm-4.19#AUDIO_BLD_DIR := $(srctree)#' "$f"
done

# Build all audio sub-modules as built-in
sed -i 's/=m[[:space:]]*$/=y/' "$K/techpack/audio/config/konaauto.conf"

# Stock Android build defined these in the module Kbuild; make sure C macros exist too
for sym in SND_SOC_AK4376; do
  if ! grep -q "^#define CONFIG_${sym} " "$K/techpack/audio/config/konaautoconf.h"; then
    echo "#define CONFIG_${sym} 1" >> "$K/techpack/audio/config/konaautoconf.h"
  fi
done

# Avoid -Werror breaking on newer clang warnings in legacy QC/OPLUS audio code;
# clang does not support -Wmaybe-uninitialized (GCC-only name).
find "$K/techpack/audio" -type f \( -name Kbuild -o -name Makefile \) -exec sed -i \
  -e 's/[[:space:]]*-Werror//g' \
  -e 's/-Wmaybe-uninitialized/-Wuninitialized/g' {} +

# OPLUS appends a second `.bss : { RTIC_BSS }` output section after _end in
# vmlinux.lds.S, which lld places far away from .text and breaks relocations
# (R_AARCH64_ADR_PREL_PG_HI21 out of range). Fold .bss.rtic into the main BSS.
python3 - "$K/arch/arm64/kernel/vmlinux.lds.S" "$K/include/asm-generic/vmlinux.lds.h" <<'PY'
import sys
lds, hdr = sys.argv[1], sys.argv[2]
s = open(lds).read()
block = "\t.bss : {\t\t\t/* bss segment\t\t*/\n         RTIC_BSS\n\t}\n"
if block in s:
    s = s.replace(block, "", 1)
    open(lds, "w").write(s)
h = open(hdr).read()
if "KEEP(*(.bss.rtic))" not in h:
    old = "\t\t*(BSS_MAIN)\t\t\t\t\t\t\\\n"
    new = old + "\t\tKEEP(*(.bss.rtic))\t\t\t\t\t\\\n"
    if old in h:
        h = h.replace(old, new, 1)
        open(hdr, "w").write(h)
PY

# smartpa_pm.c links against set/get_smartpa_pm_*_apr defined in q6afe.c,
# but upstream marks them static while still EXPORT_SYMBOL'ing them.
python3 - "$K/techpack/audio/dsp/q6afe.c" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
for fn in ("set_smartpa_pm_status_apr", "get_smartpa_pm_result_apr"):
    s = s.replace("static int " + fn + "(void *buf, int cmd_size)",
                  "int " + fn + "(void *buf, int cmd_size)")
open(p, "w").write(s)
PY

# OPLUS audio codecs (ak4376 / tfa98xx-v6 / max989xx / audio_extend)
mkdir -p "$K/techpack/audio/oplus_codecs"
cp -a "$OPLUS_AUDIO/codecs/ak4376" "$K/techpack/audio/oplus_codecs/ak4376"
cp -a "$OPLUS_AUDIO/codecs/smartpa_pm" "$K/techpack/audio/oplus_codecs/smartpa_pm"
cp -a "$OPLUS_AUDIO/codecs/tfa98xx-v6" "$K/techpack/audio/oplus_codecs/tfa98xx-v6"
cp -a "$OPLUS_AUDIO/codecs/max989xx" "$K/techpack/audio/oplus_codecs/max989xx"
cp -a "$OPLUS_AUDIO/driver" "$K/techpack/audio/oplus_codecs/audio_extend"

cat > "$K/techpack/audio/oplus_codecs/Kbuild" <<'EOF'
obj-y += audio_extend/
obj-y += max989xx/
obj-y += tfa98xx-v6/
obj-y += ak4376/
EOF

find "$K/techpack/audio/oplus_codecs" -type f -name Kbuild -exec sed -i \
  -e 's/^obj-m +=/obj-y +=/' \
  -e 's/^[[:space:]]*obj-m +=/obj-y +=/' \
  -e 's#AUDIO_BLD_DIR := \$(shell pwd)/kernel/msm-4.19#AUDIO_BLD_DIR := $(srctree)#' \
  -e 's/[[:space:]]*-Werror//g' \
  -e 's/-Wmaybe-uninitialized/-Wuninitialized/g' {} +

# Hook OPLUS codecs into the techpack audio build (after asoc)
if ! grep -q 'oplus_codecs' "$K/techpack/audio/Makefile"; then
  echo 'obj-y += oplus_codecs/' >> "$K/techpack/audio/Makefile"
fi

echo "=== [monolithic] WLAN (qcacld qca6390) ==="
rm -rf "$K/drivers/staging/qcacld-3.0" "$K/drivers/staging/qca-wifi-host-cmn" "$K/drivers/staging/fw-api"
cp -a "$WLAN_SRC/qcacld-3.0" "$K/drivers/staging/qcacld-3.0"
cp -a "$WLAN_SRC/qca-wifi-host-cmn" "$K/drivers/staging/qca-wifi-host-cmn"
cp -a "$WLAN_SRC/fw-api" "$K/drivers/staging/fw-api"

# Use the qca6390 profile in in-tree (KERNEL_BUILD=y) mode
sed -i 's/^[[:space:]]*WLAN_PROFILE := default/WLAN_PROFILE := qca6390/' "$K/drivers/staging/qcacld-3.0/Kbuild"
# clang does not support GCC's -Wmaybe-uninitialized
sed -i 's/-Wmaybe-uninitialized/-Wuninitialized/g' "$K/drivers/staging/qcacld-3.0/Kbuild"
# Clang 16 enables -Wunused-but-set-variable in this legacy driver, which
# has many configuration-specific dead stores. Keep the diagnostics visible
# without allowing them to fail the whole kernel build; scope this to qcacld.
echo 'cppflags-y += -Wno-error=unused-but-set-variable' >> "$K/drivers/staging/qcacld-3.0/Kbuild"

# qca6390 profile enables WLAN_SYSFS but not WLAN_POWER_DEBUG, leaving
# hdd_sysfs_create_driver_root_obj() declared but compiled out.
echo 'CONFIG_WLAN_POWER_DEBUG := y' >> "$K/drivers/staging/qcacld-3.0/configs/qca6390_defconfig"

# qca6390 profile disables IPA offload, but FEATURE_RUNTIME_PM still compiles
# dp_runtime_suspend() which references IPA_TCL_DATA_RING_IDX unconditionally.
python3 - "$K/drivers/staging/qca-wifi-host-cmn/dp/wifi3.0/dp_main.c" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = "\t\t\tif (i == IPA_TCL_DATA_RING_IDX)\n\t\t\t\tcontinue;\n"
new = "#ifdef IPA_OFFLOAD\n" + old + "#endif\n"
if old in s and new not in s:
    s = s.replace(old, new, 1)
    open(p, "w").write(s)
PY

# Clang 16 diagnoses these dead stores as -Wunused-but-set-variable.
# Remove only the unused non-HELIUMPLUS word64 and unused psoc local;
# the callback arguments and actual descriptor writes remain unchanged.
python3 - "$K/drivers/staging/qcacld-3.0/core/dp/ol/inc/ol_htt_tx_api.h" \
  "$K/drivers/staging/qcacld-3.0/core/hdd/src/wlan_hdd_assoc.c" <<'PY'
import sys


def replace_once(path, old, new):
    with open(path) as f:
        s = f.read()
    count = s.count(old)
    if count != 1:
        raise SystemExit(f"unexpected patch match count in {path}: {count}")
    with open(path, "w") as f:
        f.write(s.replace(old, new, 1))


htt, assoc = sys.argv[1], sys.argv[2]
replace_once(htt, """\t\tuint32_t u32h = (uint32_t)((u64 >> 32) & 0x1f);
\t\tuint64_t *word64;
""", """\t\tuint32_t u32h = (uint32_t)((u64 >> 32) & 0x1f);
""")
replace_once(htt, """\t\tword32 = (uint32_t *) (((char *)desc) +
\t\t\t HTT_TX_DESC_LEN + frag_num * 8);
\t\tword64 = (uint64_t *)word32;
""", """\t\tword32 = (uint32_t *) (((char *)desc) +
\t\t\t HTT_TX_DESC_LEN + frag_num * 8);
""")
replace_once(assoc, "\tstruct wlan_objmgr_psoc **psoc;\n", "")
replace_once(assoc, "\tpsoc = cbk_data;\n\n", "")
PY

# Fix another dead store and make the populate_mdie declaration match its
# definition; Clang 16 checks both unused-but-set variables and array bounds.
python3 - "$K/drivers/vservices/session.c" \
  "$K/drivers/staging/qcacld-3.0/core/mac/src/include/parser_api.h" <<'PY'
import sys


def replace_once(path, old, new):
    with open(path) as f:
        s = f.read()
    count = s.count(old)
    if count != 1:
        raise SystemExit(f"unexpected patch match count in {path}: {count}")
    with open(path, "w") as f:
        f.write(s.replace(old, new, 1))


session, parser = sys.argv[1], sys.argv[2]
replace_once(session, """int vs_session_handle_message(struct vs_session_device *session,
\t\tstruct vs_mbuf *mbuf, vs_service_id_t service_id)
{
\tstruct vs_service_device *service;
\tstruct vs_transport *transport;
\tunsigned long flags;

\ttransport = session->transport;

\tservice = vs_session_get_service(session, service_id);
""", """int vs_session_handle_message(struct vs_session_device *session,
\t\tstruct vs_mbuf *mbuf, vs_service_id_t service_id)
{
\tstruct vs_service_device *service;
\tunsigned long flags;

\tservice = vs_session_get_service(session, service_id);
""")
replace_once(parser, "\t\t   uint8_t mdie[]);",
             "\t\t   uint8_t mdie[SIR_MDIE_SIZE]);")
PY

# With CONFIG_MODULES=n, stock userspace's "modprobe qca_cld3_qca6390"
# fails and nothing writes the built-in driver's /sys/kernel/boot_wlan
# trigger, so wlan never initializes. Auto-load it from a delayed work with
# retries (userspace/CNSS firmware must be ready first).
python3 - "$K/drivers/staging/qcacld-3.0/core/hdd/src/wlan_hdd_main.c" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = """#else
static int __init hdd_module_init(void)
{
\tint ret = -EINVAL;

\tret = wlan_init_sysfs();
\tif (ret)
\t\thdd_err("Failed to create sysfs entry");

\treturn ret;
}
#endif"""
new = """#else
static void hdd_auto_load_work(struct work_struct *work);
static DECLARE_DELAYED_WORK(hdd_auto_load_delayed_work, hdd_auto_load_work);
static int hdd_auto_load_retries;

static void hdd_auto_load_work(struct work_struct *work)
{
\tint ret;

\tif (wlan_loader && wlan_loader->loaded_state)
\t\treturn;

\tret = hdd_driver_load();
\tif (!ret) {
\t\tif (wlan_loader)
\t\t\twlan_loader->loaded_state = MODULE_INITIALIZED;
\t\treturn;
\t}

\thdd_err("auto load wlan driver failed: %d (attempt %d)",
\t\tret, hdd_auto_load_retries + 1);
\tif (++hdd_auto_load_retries < 30)
\t\tschedule_delayed_work(&hdd_auto_load_delayed_work,
\t\t\t\t      msecs_to_jiffies(2000));
}

static int __init hdd_module_init(void)
{
\tint ret = -EINVAL;

\tret = wlan_init_sysfs();
\tif (ret) {
\t\thdd_err("Failed to create sysfs entry");
\t\treturn ret;
\t}

\t/*
\t * In modular builds userspace's modprobe loads wlan.ko; with
\t * CONFIG_MODULES=n the built-in driver needs to load itself once
\t * userspace and CNSS firmware are available.
\t */
\tschedule_delayed_work(&hdd_auto_load_delayed_work, msecs_to_jiffies(5000));
\treturn ret;
}
#endif"""
if old in s and "hdd_auto_load_work" not in s:
    s = s.replace(old, new, 1)
    if "#include <linux/workqueue.h>" not in s:
        s = s.replace("#include <linux/kernel.h>\n",
                      "#include <linux/kernel.h>\n#include <linux/workqueue.h>\n#include <linux/jiffies.h>\n", 1)
    open(p, "w").write(s)
PY

if ! grep -q 'drivers/staging/qcacld-3.0/Kconfig' "$K/drivers/staging/Kconfig"; then
  echo 'source "drivers/staging/qcacld-3.0/Kconfig"' >> "$K/drivers/staging/Kconfig"
fi
if ! grep -q 'qcacld-3.0' "$K/drivers/staging/Makefile"; then
  echo 'obj-$(CONFIG_QCA_CLD_WLAN) += qcacld-3.0/' >> "$K/drivers/staging/Makefile"
fi

echo "=== [monolithic] rmnet_shs / rmnet_perf ==="
rm -rf "$K/drivers/net/rmnet"
mkdir -p "$K/drivers/net/rmnet"
cp -a "$DM_SRC/drivers/rmnet/perf" "$K/drivers/net/rmnet/perf"
cp -a "$DM_SRC/drivers/rmnet/shs" "$K/drivers/net/rmnet/shs"
sed -i 's/^obj-m +=/obj-y +=/' "$K/drivers/net/rmnet/perf/Kbuild" "$K/drivers/net/rmnet/shs/Kbuild"
cat > "$K/drivers/net/rmnet/Kbuild" <<'EOF'
obj-y += perf/
obj-y += shs/
EOF
if ! grep -q 'rmnet/' "$K/drivers/net/Makefile"; then
  echo 'obj-y += rmnet/' >> "$K/drivers/net/Makefile"
fi

echo "=== [monolithic] warning cleanup patches ==="
(
  cd "$ROOT"
  for patch_file in "$WARNING_PATCH_DIR"/000[234]*.patch; do
    echo "applying $(basename "$patch_file")"
    git apply --check "$patch_file"
    git apply "$patch_file"
  done
)

echo "=== [monolithic] done ==="
