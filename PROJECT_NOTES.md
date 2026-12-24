# OnePlus 8T (KB2000) OOS 13.1 内核自动化构建项目总结

> 目标：用 GitHub Actions 全自动编译 OnePlus 8T（KB2000，OOS 13.1 / Android 13，`4.19.157-perf+`）内核，并采用“全内建 + `CONFIG_MODULES=n`”方案，产出可刷入的 `Image.gz`、合并后的 `dtb`、`vmlinux`、`System.map`、19805 `dtbo` 等。
>
> 当前状态（2026-12-24）：单源码仓库 `w8871227/oneplus8t-kernel` 已建立，ZyC Clang 16.0.6 + Ubuntu 24.04 + zstd 1.5.7 构建已成功，最新一次成功构建为 Run `51479617215`（workflow commit `6fed9e3`），Artifact 名称 `oneplus8t-kernel-27`。6 个 section mismatch 已修复，Kconfig、defconfig 和浅克隆 Git 警告已清理。此前 Clang 11 构建已在设备上正常使用；新工具链与 zstd 1.5.7 产物尚未进行实机刷写验证。

---

## 分支说明：`single`（扁平单树构建）

本分支用于编译扁平化的单树仓库 `w8871227/oneplus8t-kernel-single`（由 `oneplus8t-kernel` 的 `kernel/msm-4.19` + `vendor/` 拼装实体化而来，ppajda 风格）。

与 `main` 分支的差异：

- `scripts/build.sh`：内核根即 `$ROOT`，直接 `vendor/kona-perf-8t_defconfig` 配置后构建，不再做 OPLUS 变量导出、`scripts/config` 开关、dts 裁剪、告警 `KCFLAGS`（这些均已合入单树源码）
- `.github/workflows/build.yml`：克隆 `oneplus8t-kernel-single`，产物路径由 `tree/kernel/msm-4.19/out/...` 改为 `tree/out/...`，`workflow_dispatch` 不再有 mode 选项，ccache key 改为 `ccache-zy16-single-*`
- `scripts/prepare_monolithic.sh`、`patches/` 在本分支不再被调用，仅作存档

---

## 0. 给后续 AI 的快速入口

- 构建仓库：`/workspace/oneplus8t-kernel-build`，GitHub：`https://github.com/w8871227/oneplus8t-kernel-build`，分支 `main`
- 单源码仓库：`https://github.com/w8871227/oneplus8t-kernel`，分支 `main`，已包含全内建整合、zstd 1.5.7 和警告清理；CI 直接克隆该仓库。
- 官方源码分析副本（**保持干净，不要在里面修改或编译**）：
  - `/workspace/android_kernel_oneplus_sm8250`
  - `/workspace/android_kernel_modules_and_devicetree_oneplus_sm8250`
- 核心文件：
  - `.github/workflows/build.yml`：克隆整合后的单源码仓库、下载 clang、构建、缓存 ccache、上传产物
  - `scripts/build.sh`：配置/编译主脚本，解析并导出 OPLUS 特征变量、写 `config.txt`、合并 19805 dtb
  - `scripts/prepare_monolithic.sh`：把 audio / OPLUS codecs / WLAN / rmnet 全部改造成 built-in 并打补丁
  - `/workspace/collect_wifi_diag.sh`：设备端 root WiFi 诊断脚本，输出 `/sdcard/wifi_diag.txt`
- 常用命令：
  ```bash
  cd /workspace/oneplus8t-kernel-build
  git status
  gh run list --repo w8871227/oneplus8t-kernel-build --limit 5
  gh run watch <run_id> --repo w8871227/oneplus8t-kernel-build --exit-status --interval 30
  gh run view <run_id> --repo w8871227/oneplus8t-kernel-build --log-failed > /tmp/run.log
  gh run download <run_id> --repo w8871227/oneplus8t-kernel-build -n oneplus8t-kernel-<N>
  ```
- **不要**在本沙箱直接编完整内核（资源约 4GiB RAM、无 swap，不够），一律走 GitHub Actions；有 ccache 时完整构建约 3 分钟。
- 修改仓库并 push 到 `main` 会自动触发构建；workflow 的 `workflow_dispatch` 默认模式为 `monolithic`。
- 设备端排错时优先抓 `dmesg` 的 `cnss` / `wlan` / `qcacld` / `hdd` / `ipa` 相关行，以及 `logcat` 的 `wifi` / `wlan` / `WifiService` / `wificond` 行，不要被 `bpfloader`、`netd`、无关 `failed/error` 淹没。

---

## 1. 源码与构建环境

### 1.1 官方仓库

均使用 OnePlusOSS 官方仓库，分支 `oneplus/sm8250_t_13.1_op9r`：

- `https://github.com/OnePlusOSS/android_kernel_oneplus_sm8250.git`
- `https://github.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_sm8250.git`

当前实际构建使用合并后的单源码仓库 `https://github.com/w8871227/oneplus8t-kernel`，不再由 CI 分别克隆上述两个仓库。目录布局保持兼容。

构建目录布局（Android 树风格）：

```
$ROOT/
  kernel/msm-4.19/     # 内核主仓库
  vendor/              # OnePlus modules/devicetree 仓库的 vendor/ 内容
  kernel/msm-4.19/techpack/  # 用 modules 仓库的 techpack/ 覆盖
```

内核仓库里的 `arch/arm64/boot/dts/vendor` 等 86 个 symlink 依赖这个布局；CI 中对 dangling symlink 做了统计（应为 0）。

### 1.2 工具链

- 当前 CI 使用 ZyCromerZ Clang `16.0.6-20260807`（LLVM commit `7cbf1a2591520c2491aa35339f227775f4d3adf6`），Release 附件：
  `https://github.com/ZyCromerZ/Clang/releases/download/16.0.6-20260807-release/Clang-16.0.6-20260807.tar.gz`。
- 早期构建使用 AOSP clang r399163b（clang 11.0.5）及 GitHub 镜像 `AOSP-11/prebuilts_clang_host_linux-x86_clang-r399163b`；切换 Clang 16 后使用独立 `ccache-zy16-*` 缓存命名空间。
- 使用 **clang + GNU as**，**不要设置 `LLVM_IAS=1`**（否则内联汇编会报 `instruction requires: lse`）。
- Kbuild 参数关键点：
  - `LLVM=1`
  - `CC="ccache clang"`（存在 ccache 时）
  - `CROSS_COMPILE=aarch64-linux-gnu-`
  - `CLANG_TRIPLE=aarch64-linux-gnu-`
  - `OBJDUMP=aarch64-linux-gnu-objdump`（不要用 AOSP llvm-objdump，在管道 `grep -q` 下会大量 `LLVM ERROR: IO failure ... Broken pipe`）
  - `KCFLAGS` 降级严格告警：
    ```
    -Wno-error=strict-prototypes
    -Wno-error=implicit-int
    -Wno-error=implicit-function-declaration
    -Wno-error=incompatible-pointer-types
    -Wno-error=date-time
    -Wno-error=unknown-warning-option
    ```
    不要加入 `-Wno-error=designated-init`（clang 11 不识别该告警名，会持续刷 `unknown warning option`）。
  - `scripts/config -d DEBUG_INFO` 省磁盘/内存；`-e BUILD_ARM64_DT_OVERLAY` 走 dtbo 构建路径。
- runner 安装依赖：`bc flex cpio libelf-dev libssl-dev libncurses-dev libxml2 device-tree-compiler gcc-aarch64-linux-gnu gcc-arm-linux-gnueabi lz4 xz-utils zstd python-is-python3 ccache`。
- 当前 CI 使用 Ubuntu 24.04、`actions/checkout@v7`、`actions/cache@v6` 和 `actions/upload-artifact@v7`；ccache key 包含 `run_attempt`。ZyC `ld.lld` 依赖 `libxml2.so.2`，Ubuntu 26.04 已不再提供旧 ABI 的 `libxml2` 包，因此选择 24.04 LTS，避免混装旧 libxml2/ICU。
- Clang 16 适配修复：删除 qcacld 与 vservices 的无效局部变量，统一 `populate_mdie()` 的数组声明，并仅在 qcacld 内将 `-Wunused-but-set-variable` 降为普通警告。成功 Run `51349465304` 总耗时 7 分 48 秒。
- Clang 11 / Ubuntu 26.04 历史验证：首次构建（Run `51330790988`）因缓存需要重建，总耗时 13 分 21 秒；随后热缓存构建（Run `51335381296`）总耗时 2 分 38 秒，Build kernel 约 59 秒。该轮 4228 次可缓存调用中 4224 次命中、4 次未命中，命中率约 99.9%。`build.sh` 会在构建前后输出 ccache 统计。
- ccache：`~/.ccache`，`CCACHE_COMPILERCHECK=content`，`CCACHE_MAXSIZE=2G`；`Restore ccache` 与 `Save ccache (if: always())` 保证失败也能保存。

### 1.3 已移除/注意的 workflow 细节

- 用户明确要求删除 `Free disk space` 步骤（耗时且 GitHub runner 空间够用），已删除。
- `upload-artifact@v7` 默认排除隐藏文件，所以构建后把 `out/.config` 复制为 `out/config.txt` 再上传；失败时的 `failed-logs-<N>` artifact 也上传 `config.txt`。
- 产物上传路径包括：
  - `tree/kernel/msm-4.19/out/arch/arm64/boot/Image`
  - `Image.gz`
  - `out/vmlinux`
  - `out/System.map`
  - `out/config.txt`
  - `out/dtb`（19805 合并 dtb）
  - `out/arch/arm64/boot/dts/vendor/19805/**`（dtb + dtbo）

---

## 2. 完整构建问题链条（按时间顺序）

### 2.1 初始基线构建

问题/现象：
- 最初 `baseline` 模式下 vmlinux 链接仍有未定义符号、MODVERSIONS 相关 lld CRC 报错等，最终通过全内建（`CONFIG_MODULES=n`，同时关掉 `CONFIG_MODVERSIONS` / `CONFIG_MODULE_SIG`）解决。

`CONFIG_MODULES=n` 还避开了：
```
ld.lld: error: relocation R_AARCH64_ABS32 cannot be used against symbol __crc_gsi_write_channel_scratch; recompile with -fPIC
WARNING: EXPORT symbol gsi_write_channel_scratch [vmlinux] version generation failed
```

### 2.2 clang 下载失败

- 现象：AOSP Gitiles `+archive/.../clang-r399163b.tar.gz` 下载 HTTP 错误（exit 22）。
- 修复：改用 `AOSP-11/prebuilts_clang_host_linux-x86_clang-r399163b` GitHub 镜像 shallow clone branch `11`。

### 2.3 `LLVM_IAS=1` 导致汇编错误

- 现象：`init/do_mounts.o` 内联汇编报 `instruction requires: lse`。
- 原因：错误地启用了 clang integrated assembler。
- 修复：去掉 `LLVM_IAS=1`，保留 clang + GNU as（安装 `gcc-aarch64-linux-gnu` 提供 assembler）。

### 2.4 告警被当作错误、objdump broken pipe

- 现象：
  - `-Werror,-Wstrict-prototypes` 在 `techpack/display/oplus/oplus_display_panel.c`、`drivers/soc/oplus/system/uboot_log/uboot_log.c` 等处失败。
  - AOSP `llvm-objdump` 在 `grep -q` 管道下大量 `LLVM ERROR: IO failure ... Broken pipe`。
  - 曾出现 `unknown warning option '-Werror=designated-init'` 刷屏。
- 修复：
  - `KCFLAGS` 加前述 `-Wno-error=...` 列表（不含 `designated-init`）。
  - 设置 `OBJDUMP=aarch64-linux-gnu-objdump`。

### 2.5 DT overlay / 设备树构建

- 现象：`make dtbs` 失败：
  ```
  fatal error: camera/kona-camera.dtsi file not found
  ```
  原因：公共 `vendor/qcom/proprietary/devicetree-4.19/qcom` 参考 dts 缺 `qcom/camera`；且之前未打开 `CONFIG_BUILD_ARM64_DT_OVERLAY`，走了不正确的 dtb 分支。
- 修复：
  - `scripts/config -e BUILD_ARM64_DT_OVERLAY`
  - 在 `build.sh` 中修改 `devicetree-4.19/Makefile`：
    - 注释 `subdir-y += qcom`
    - 删除 19821/19855/19811/20809/20828/20801/20813 子目录行，只保留 `19805`
  - 结果：成功产出 19805 的 `kona.dtb`、`kona-v2.dtb`、`kona-v2.1.dtb`、`kona-mtp-overlay.dtbo`。

### 2.6 OPLUS 特征变量未 export 导致未定义符号

- 现象：vmlinux 链接报大量未定义符号，例：
  - `update_user_tasklist`（`kernel/fork.o`）
  - `is_reclaim_should_cancel`（`mm/vmscan.o`）
  - `ufsf_*`、`remove_ufsplus_ctrl_proc`、`create_signal_quality_proc`、`recordUniproErr` 等（`drivers/scsi/ufs/ufshcd.o`）
- 根因：内核顶层 `Makefile` 会 `-include` `OplusKernelEnvConfig.mk` / `oplus_native_features.mk`，这些变量只为 C 宏（`-DOPLUS_FEATURE_*`）提供定义，没有传给子 make。子目录 `ifeq ($(OPLUS_FEATURE_...), yes)` / `ifneq ($(OPLUS_FEATURE_...),)` 全部为假，相关 `.o` 没被编进去，但 C 代码已经引用了这些函数。
  - `mm/Makefile` 的 `OPLUS_FEATURE_PROCESS_RECLAIM` / `OPLUS_FEATURE_MEMLEAK_DETECT` 条件
  - `drivers/scsi/ufs/Makefile` 的 `OPLUS_FEATURE_UFSPLUS` / `OPLUS_FEATURE_UFS_SHOW_LATENCY` / `OPLUS_FEATURE_PADL_STATISTICS` 条件
- 修复：`build.sh` 在执行 `make` 前解析 `$K/oplus_native_features.mk`，跳过注释和空行，把每个 `NAME=VALUE` 都 `export`（包括 `TARGET_PRODUCT=kona`、`OPLUS_FEATURE_UFSPLUS=yes`、`OPLUS_FEATURE_MEMLEAK_DETECT=yes`、`OPLUS_FEATURE_PROCESS_RECLAIM=yes`、`OPLUS_FEATURE_SMARTPA_PM=yes` 等）。

### 2.7 全内建改造（`prepare_monolithic.sh`）

核心思路：复制外部模块源码进内核树，强制 built-in，`CONFIG_MODULES=n`。

配置修改：
- `cfg -d MODULES`、`-d MODVERSIONS`、`-d MODULE_SIG`、`-d MODULE_SIG_FORCE`
- `cfg -e QCA_CLD_WLAN`
- 关闭暂时不需要的 stock 选项：`QCOM_LLCC_PERFMON MSM_RDBG DVB_MPQ DVB_MPQ_DEMUX WIL6210 MSM_11AD WIGIG_SENSING_SPI`

音频（audio techpack）：
- 复制 `vendor/qcom/opensource/audio-kernel` → `techpack/audio`（`techpack/Kbuild` 会自动发现目录）。
- 修复子 Makefile 硬编码路径：
  - `KDIR := $(TOP)/kernel/msm-4.19` → `$(srctree)`
  - `AUDIO_BLD_DIR := $(shell pwd)/kernel/msm-4.19` → `$(srctree)`
- `techpack/audio/config/konaauto.conf` 的 `=m` 全部改为 `=y`（音频顶层 Makefile 在 `CONFIG_ARCH_KONA=y` 时 include 它，并固定 `obj-y += soc/ dsp/ ipc/ asoc/`）。
- 确认 `konaautoconf.h` 有 `#define CONFIG_SND_SOC_AK4376 1`。
- 去掉音频 Kbuild/Makefile 中的 `-Werror`，并将 GCC 专用的 `-Wmaybe-uninitialized` 改为 `-Wuninitialized`。
- OPLUS codecs（从 `vendor/oplus/kernel_4.19/audio`）复制进 `techpack/audio/oplus_codecs/`：
  - `ak4376/`、`smartpa_pm/`、`tfa98xx-v6/`、`max989xx/`、`driver` → `audio_extend/`
  - 创建 `oplus_codecs/Kbuild`：`obj-y += audio_extend/ max989xx/ tfa98xx-v6/ ak4376/`
  - 递归把 `obj-m +=` 改为 `obj-y +=`
  - 在 `techpack/audio/Makefile` 追加 `obj-y += oplus_codecs/`
- 修复 `techpack/audio/dsp/q6afe.c`：`set_smartpa_pm_status_apr` / `get_smartpa_pm_result_apr` 被标记为 `static` 却又 `EXPORT_SYMBOL`，且被 `smartpa_pm.c` 调用；去掉 `static`。
  - 对应报错：`smartpa_pm` 链接时未定义 `set/get_smartpa_pm_*_apr`。

WLAN（qcacld）：
- 把 `vendor/qcom/opensource/wlan/{qcacld-3.0,qca-wifi-host-cmn,fw-api}` 复制到 `drivers/staging/` 下。
- `qcacld-3.0/Kbuild`：
  - `WLAN_PROFILE := default` → `WLAN_PROFILE := qca6390`（8T DTS 使用 `qcom,cnss-qca6390`；qca6490 在 OnePlus 源码覆盖的 33 个项目中无设备使用）
  - `-Wmaybe-uninitialized` → `-Wuninitialized`
- `drivers/staging/Kconfig` 追加 `source "drivers/staging/qcacld-3.0/Kconfig"`；`drivers/staging/Makefile` 追加 `obj-$(CONFIG_QCA_CLD_WLAN) += qcacld-3.0/`
- 修复 qca6390 profile 下的编译/链接问题（详见 2.8）。

rmnet：
- 复制 `vendor/qcom/opensource/data-kernel/drivers/rmnet/{perf,shs}` → `drivers/net/rmnet/`
- 把两个 Kbuild 的 `obj-m +=` 改为 `obj-y +=`
- 新增 `drivers/net/rmnet/Kbuild`：`obj-y += perf/`、`obj-y += shs/`
- `drivers/net/Makefile` 追加 `obj-y += rmnet/`

### 2.8 monolithic 编译/链接阶段遇到的问题与修复

1. **qcacld `dp_main.c` 未定义 `IPA_TCL_DATA_RING_IDX`**
   - qca6390 profile 关闭了 IPA offload，但 `FEATURE_RUNTIME_PM` 仍编译 `dp_runtime_suspend()`，其中无条件引用 `IPA_TCL_DATA_RING_IDX`。
   - 修复：在 `core/dp/wifi3.0/dp_main.c` 中给 `if (i == IPA_TCL_DATA_RING_IDX) continue;` 包上 `#ifdef IPA_OFFLOAD ... #endif`。

2. **qcacld 缺少 `hdd_sysfs_*` 符号**
   - qca6390 profile 打开了 `WLAN_SYSFS`，但未打开 `WLAN_POWER_DEBUG`，导致 `hdd_sysfs_create_driver_root_obj()` 声明存在但实现被编掉。
   - 修复：在 `qcacld-3.0/configs/qca6390_defconfig` 追加 `CONFIG_WLAN_POWER_DEBUG := y`。

3. **`vmlinux.lds.S` 的 `.bss.rtic` 导致 lld 重定位越界**
   - OPLUS 在 `vmlinux.lds.S` 末尾额外定义了 `.bss : { RTIC_BSS }`，lld 将其放到远离 `.text` 的位置，链接报 `R_AARCH64_ADR_PREL_PG_HI21 out of range`。
   - 修复：从 `arch/arm64/kernel/vmlinux.lds.S` 删除重复 `.bss` 块，并在 `include/asm-generic/vmlinux.lds.h` 的主 BSS 中加入 `KEEP(*(.bss.rtic))`。

4. **`-Wmaybe-uninitialized` 告警**
   - clang 不识别 GCC 的 `-Wmaybe-uninitialized`，日志会刷 `unknown warning option`。
   - 修复：音频 Kbuild、OPLUS codecs Kbuild、qcacld Kbuild 中统一替换为 `-Wuninitialized`；最终构建日志该告警为 0。

5. **设备树产物只有 3 个独立文件，无法正常刷入**
   - 之前 artifact 只包含 `kona.dtb`、`kona-v2.dtb`、`kona-v2.1.dtb`，而刷机工具 / AnyKernel3 / boot image 需要一个单文件 `dtb`。
   - 修复：`build.sh` 在 `make dtbs` 后按官方 KB2000 顺序拼接：
     ```bash
     cat out/.../19805/kona-v2.1.dtb \
         out/.../19805/kona-v2.dtb \
         out/.../19805/kona.dtb > out/dtb
     ```
     产物 `out/dtb` = 1,569,721 字节（仅 19805 的 v2.1 + v2 + v1），并上传 artifact 根目录；`kona-mtp-overlay.dtbo` 仍单独用于 dtbo 分区。

### 2.9 运行时 WiFi 打不开（最关键的运行时问题）

现象：
- 内核启动正常，CNSS2 / QCA6390 硬件与固件加载正常：
  - `b0000000.qcom,cnss-qca6390` 已绑定 `cnss2`
  - `bdwlan.elf`、`m3.bin`、`regdb.bin` 加载成功
  - `cnss: Calibration completed successfully`
- 但没有 `wlan0`，系统 WiFi 无法打开。
- `dmesg` 关键行：
  ```
  init: starting service 'exec 25 (/vendor/bin/modprobe -a -d /vendor/lib/modules/ qca_cld3_qca6390 qca_cld3_qca6490)'...
  init: Service ... exited with status 1
  ```

根因：
- `CONFIG_MODULES=n` 后，原厂用户空间通过 `modprobe` 加载 `qca_cld3_qca6390.ko` 的路径必然失败；ROM 中也没有其他脚本去触发内置驱动。
- qcacld `wlan_hdd_main.c` 中：
  - `#ifdef MODULE` 分支的 `hdd_module_init()` 会调用 `hdd_driver_load()` 真正加载驱动；
  - `#else`（built-in）分支的 `hdd_module_init()` **只调用 `wlan_init_sysfs()`** 创建 `/sys/kernel/boot_wlan/boot_wlan`，不会主动加载，需要用户空间向该 sysfs 写入一次才会调用 `hdd_driver_load()`。
- 因此内置驱动虽然编进了内核（`/sys/module/wlan/parameters` 存在），但 `hdd_driver_load()` 从未被调用。

手动验证/临时方案（当前旧内核也适用）：
```sh
su -c '
ls -l /sys/kernel/boot_wlan/
echo 1 > /sys/kernel/boot_wlan/boot_wlan
sleep 10
ip link show wlan0
dmesg | grep -iE "wlan|qcacld|cnss" | tail -40
'
# 出现 wlan0 后：
svc wifi enable
```
- 写入内容无关紧要，内核只关心写操作；sysfs 属性权限 `0220 root`。
- 若路径不存在检查 built-in initcall 是否执行；若写返回 `-EIO` 则 `hdd_driver_load()` 失败，需要抓 `dmesg | tail -150`。

永久修复（commit `78fca0b`）：
- 在 `scripts/prepare_monolithic.sh` 中 patch `qcacld-3.0/core/hdd/src/wlan_hdd_main.c` 的 `#else` 分支：
  - 新增 `hdd_auto_load_work()` 延迟工作队列，调用 `hdd_driver_load()`
  - 成功后设置 `wlan_loader->loaded_state = MODULE_INITIALIZED`
  - 失败时每 2 秒重试，最多 30 次（等待 CNSS 固件/校准就绪）
  - `hdd_module_init()` 创建 sysfs 后调度 5 秒延迟工作
  - 补充 include `<linux/workqueue.h>`、`<linux/jiffies.h>`
- 新构建：Run `51325423573`，Artifact `oneplus8t-kernel-12`。用户反馈内核已可正常使用。

---

## 2.10 zstd 1.5.7 回移植（commit `d9e7ec8`）

- 参考 `oplus-kona/android_kernel_oneplus_sm8250` 的 4.19.325 zstd 历史，截止提交 `25bf7b60e177fdafe92e5c5c63b272c10865bddb`。
- 在 `patches/zstd/` 中按顺序应用 3 个独立补丁：
  1. zstd 1.5.7 库、内核包装 API 与后续构建修复；
  2. 新增 `ZSTD_COMMON`，让压缩与解压都选择公共对象；
  3. 迁移 crypto、Btrfs、F2FS、pstore、SquashFS 到新的内核 API，同时保留本地旧版 F2FS 逻辑。
- 未加入当前源码树不存在的 boot `decompress_unzstd` 路径。
- 成功构建：Run `51371303039`，总耗时 5 分 53 秒，Artifact `oneplus8t-kernel-22`。
- 最终配置确认：`CONFIG_ZSTD_COMMON=y`、`CONFIG_ZSTD_COMPRESS=y`、`CONFIG_ZSTD_DECOMPRESS=y`、`CONFIG_CRYPTO_ZSTD=y`。
- 当前只完成编译与链接验证，未做实机验证；优先测试 ZRAM/crypto。F2FS_ZSTD、Btrfs 等未启用的路径不能视为已完成运行验证。

---

## 2.11 第一批警告清理（commits `18de204`…`2171717`）

- `patches/warnings/0001`：规范化 5 个 CRLF Kconfig 文件，删除 defconfig 重复赋值并统一 6 个 charger 类型定义。
- `0002`：qcacld 在浅克隆缺少父提交时跳过 Change-Id 查询，保持空 ID 回退行为。
- `0003`：为两个无参数函数定义补充 `void`。
- `0004`：将仅在初始化阶段调用的 manifest 函数标记为 `__init`，并将 tracepoint `interests[]` 标记为 `__refdata`。
- 成功构建：Run `51473194580`，总耗时 2 分 21 秒，Artifact `oneplus8t-kernel-25`。
- 清理效果：6 个 section mismatch 降为 0；207 次 Kconfig 字符警告、18 次类型重定义、19 次 defconfig 重复赋值、6 次 Git shallow fatal 均降为 0；strict-prototypes 从 60 降为 58。
- 剩余警告主要分类：837 次 unused-but-set-variable、58 次 strict-prototypes、10 次 implicit-int、7 次 OpenSSL deprecated、5 次 unused-function，以及少量指针转换、VLA、enum-conversion、align-mismatch。后续按文件和运行风险逐项处理，不做全局隐藏。

---

## 2.12 单源码仓库迁移（workflow commit `6fed9e3`）

- 新仓库：`w8871227/oneplus8t-kernel`，保留 `kernel/msm-4.19` 和 `vendor` 布局及全部符号链接。
- 独立提交历史：官方快照 `392913653`、全内建整合 `23dc3031f`、zstd 回移植 `6044d0fde`、警告清理 `8684bca96`、techpack 补齐 `38061f4a0`。
- 初次 `git archive` 和 `.gitignore` 导致的 techpack 缺失已通过 `38061f4a0` 修正；远程源码与 CI 布局一致。
- 工作流改为单次 `git clone --depth 1` 新仓库，不再执行两个官方仓库的拼装步骤；`SOURCE_PREINTEGRATED=1` 跳过重复补丁。
- 成功构建：Run `51479617215`，总耗时 2 分 31 秒，Artifact `oneplus8t-kernel-27`；无编译、链接或 section mismatch 错误。

---

## 3. 产物与刷机注意点

最新 artifact（`oneplus8t-kernel-27`）根目录/子目录包含：

- `Image`（约 56 MiB，未压缩 arm64 Image）
- `Image.gz`（约 23 MiB）
- `vmlinux`（约 59 MiB）
- `System.map`
- `config.txt`（实际最终 `.config`）
- `dtb`（1,569,721 B，19805 的 v2.1 + v2 + v1 合并，boot img / AnyKernel3 使用）
- `arch/arm64/boot/dts/vendor/19805/kona.dtb`
- `arch/arm64/boot/dts/vendor/19805/kona-v2.dtb`
- `arch/arm64/boot/dts/vendor/19805/kona-v2.1.dtb`
- `arch/arm64/boot/dts/vendor/19805/kona-mtp-overlay.dtbo`（dtbo 分区）

下载：
```bash
gh run download 51479617215 --repo w8871227/oneplus8t-kernel-build -n oneplus8t-kernel-27
```

注意：
- 这是**全内建**内核，`CONFIG_MODULES` 未开启，原厂 vendor 分区的 `.ko` 均不能加载；原厂开机加载的 34 个模块中，31 个音频 + WLAN + rmnet_shs/rmnet_perf 已内建。原厂 41 个 `.ko` 里还有 7 个在正常开机阶段未加载的模块，若后续需要按需加载会失效。
- 仅针对 OnePlus 8T（19805 / KB2000），DT 只编 19805；其他 OnePlus 8 系列项目未包含进 dtb。
- 内核为 `4.19.157-perf+` 基线，未升级到 4.19.325；保留官方 OOS 13.1 配置风格。
- 原厂 KB2000 13.1.0.186 的系统镜像/DTB 与当前公开的 op9r 分支存在差异，特别是触控驱动：官方 Image 中存在 Focal `ft3658u` 驱动，但当前公开的 op9r/op8 分支源码中找不到 FT3658U 驱动和 Kconfig 符号；19805 DTS 使用 `synaptics-s3908`，对应驱动已开启。如机器为 Focal 触控面板批次需留意触控是否正常。
- 刷机前建议备份原厂 `boot` 与 `dtbo` 分区。

---

## 4. 参考分析记录（非构建主线，但便于后续判断）

### 4.1 原厂 KB2000 13.1.0.186 文件分析

用户上传的 `stock.zip` 包含两个文件：

- `kernel`：44 MB 裸 ARM64 `Image`，`4.19.157-perf+`，`clang 10.0.7 for Android NDK` + `GNU ld 2.27`，`PREEMPT`，带 IKCONFIG（可提取完整配置）；官方 `MODULE_SIG_FORCE=y`、`CONFIG_MODULES=y`。
- `dtb`：11 MB，不是单个 dtb，而是 22 个 FDT 顺序拼接：19805/19811/19821/19855/20809/20828 各 3 个 blob（v2.1/v2/v1），最后 3 个通用 kona blob 和末尾 173 字节空 FDT。19805 默认 dtb 为第一个 525069 字节 blob。

官方配置与当前 CI 差异要点：
- 官方 `CONFIG_QCA_CLD_WLAN` 未开（WLAN 是独立 `.ko`），我们 `=y` 内建。
- 官方 `DEBUG_FS` 未开，我们 defconfig 保留 `DEBUG_FS=y`。
- 官方未开 `BUILD_ARM64_DT_OVERLAY`，我们开。
- 官方多出 `OPLUS_FEATURE_ABNORMAL_FLAG`、`OPLUS_FEATURE_DATA_MODULE`、`OPLUS_FEATURE_VIRTUAL_NET`、`TOUCHPANEL_ALGORITHM`、`TOUCHPANEL_FOCAL_FT3658U` 等（版本/分支差异导致）。
- 官方配置仍有旧 `CONFIG_OPPO_*` 符号，说明官方快照较当前公开分支更早。

体积差异原因（58.5 MB vs 45.1 MB）：
1. 原本 vendor 分区的模块内建（尤其 `qca_cld3_qca6390.ko` 约 12.95 MB、31 个音频 `.ko` 约 6.49 MB、rmnet 约 0.24 MB）。
2. `DEBUG_FS=y`、`BUILD_ARM64_DT_OVERLAY=y` 等额外配置。
3. clang 11 + lld vs clang 10 + GNU ld 的 codegen/布局差异。
4. 源码分支快照不同；`DEBUG_INFO` 只进 `vmlinux`，不进 `Image`，不影响 Image 大小。

### 4.2 ppajda XTD 内核参考（只分析，未编译）

仓库：`https://github.com/ppajda/android_kernel_oneplus_sm8250`，分支 `oos13.1`（4.19.325，XTD）。

- 单棵树集成 `techpack/` 与 `drivers/staging/qcacld-3.0` 等，不需要多仓库拼装。
- 当前 `xtd_defconfig`：全内建（`CONFIG_MODULES` 未开）、`QCA_CLD_WLAN=y`、`LTO_CLANG=y` + `THINLTO=y`、`LD_DEAD_CODE_DATA_ELIMINATION=y`、`DEBUG_FS` 关、只留 3 种触控、关主线 WLAN_VENDOR_* 等，约 1764 个 `=y`（比我们少约 200 项）。
- Makefile 用 clang `-O3`、ThinLTO（`-mllvm -import-instr-limit=5`）、`--gc-sections`，并用 `UNAME_OVERRIDE` 伪装 `4.19.157-perf+`。
- 最新 release `241222-bdeb4be`：Image 41.3 MB，Image.gz 15.9 MB，dtb 8.23 MB（18 个 blob，19805 在最后）。
- 有趣点：release 的 Image 内嵌配置与仓库 `op8_defconfig` 一致（`MODULES=y`、`LTO_NONE=y`、`DEBUG_FS` 未开），并非 `xtd_defconfig`；但 Image 里实际有内置 WLAN/音频符号，推测 ppajda 发布构建时在 make 命令行覆盖了部分 CONFIG，构建脚本未提交。
- 若未来要把我们 Image 从 56 MB 压到 40 MB 级别，可借鉴：精简 defconfig + ThinLTO + `--gc-sections` + 升级新 clang；但当前保持 AOSP clang 11 与官方配置风格是既定方案。

---

## 5. 后续 AI 调试手册

### 5.1 编译失败怎么查

1. 看 run 状态：
   ```bash
   gh run list --repo w8871227/oneplus8t-kernel-build --limit 5
   ```
2. 拉失败日志：
   ```bash
   gh run view <run_id> --repo w8871227/oneplus8t-kernel-build --log-failed > /tmp/run.log
   grep -nE "error:|ld.lld:|undefined symbol|fatal error|No such file|Killed|out of range" /tmp/run.log | head -100
   ```
3. 对照本文件第 2 节常见问题：
   - 编译错误：搜索官方源码分析副本，修改 `scripts/prepare_monolithic.sh` 对应 patch 或 `scripts/build.sh`。
   - 链接未定义符号：优先检查 OPLUS 特征变量是否已 export、Kbuild 条件、`obj-y` 是否生效、函数是否被 `static` 误修饰。
   - 设备树错误：检查 `devicetree-4.19/Makefile` 子目录、DT overlay 配置、19805 目录。
4. 修改后：
   ```bash
   cd /workspace/oneplus8t-kernel-build
   git add -A && git commit -m "..." && git push
   ```
   等待自动触发；或到 GitHub Actions 手动 dispatch（默认 monolithic）。
5. 下载产物验证：
   ```bash
   gh run download <run_id> --repo w8871227/oneplus8t-kernel-build -n oneplus8t-kernel-<N>
   ```
   重点检查 `Image.gz`、`dtb` 大小、`config.txt` 中 `CONFIG_MODULES` 未开、`CONFIG_QCA_CLD_WLAN=y`、`OPLUS_FEATURE_*` 相关配置。

### 5.2 运行时问题怎么查

- WiFi 诊断脚本：`/workspace/collect_wifi_diag.sh`（或复制到手机 `/data/local/tmp/` 用 root 执行，输出 `/sdcard/wifi_diag.txt`）。
- 关键排查命令（手机 root）：
  ```sh
  uname -a
  ip -d link show
  cat /proc/modules
  ls -l /sys/kernel/boot_wlan/
  dmesg | grep -iE 'wlan|qcacld|cnss|qca6390|wlfw|ipa|hdd|pld|firmware' | tail -200
  logcat -d -b all -v threadtime | grep -iE 'wifi|wlan|qca|cnss|WifiService|wificond|WifiHAL|supplicant' | tail -300
  ```
- WiFi 仍不开时，先确认：
  - `/sys/module/wlan/parameters` 是否存在（只说明 built-in 参数注册，不代表驱动已完成加载）
  - `/sys/kernel/boot_wlan/boot_wlan` 是否存在
  - `dmesg` 是否有 `wlan: Loading driver...`、`Calibration completed successfully`
  - 手动 `echo 1 > /sys/kernel/boot_wlan/boot_wlan` 结果及 `dmesg`
  - `cnss` 固件文件路径 `/vendor/firmware_mnt/image/...` 是否可读
- 其他外设问题思路：
  - 音频：`dmesg | grep -iE 'audio|asoc|codec|tfa|ak4376|max989|smartpa'`，检查 OPLUS codecs 是否 built-in（无 `.ko` 加载）。
  - 触控：查看面板型号与 I2C 驱动 probe；参考 4.1 关于 Focal FT3658U 的说明。
  - 若发现新的 vendor 依赖 `.ko`：它无法在 `CONFIG_MODULES=n` 下加载，需要把对应源码加入 `prepare_monolithic.sh` 内建，或考虑改回模块方案。

### 5.3 重要已知限制 / TODO

- `CONFIG_MODULES=n` 是硬约束；任何后续外部 `.ko` 需求都要内建。
- Clang 16 报告的 6 个 section mismatch 已全部修复；`CONFIG_DEBUG_SECTION_MISMATCH=y` 保留用于后续诊断。新工具链与 zstd 产物尚未实机验证。
- 当前未做 LTO / gc-sections，Image 偏大（约 58.5 MB）；如无功能问题不必优先优化。
- 仅验证 19805/KB2000 + OOS 13.1；未覆盖所有传感器/相机/触控批次。
- 官方分析副本保持只读；所有构建补丁必须落在本仓库 `scripts/` 中，确保 CI 可复现。
- GitHub 当前凭证对已有仓库可 push，但不能创建新仓库（403 `Resource not accessible by integration`）；仓库由用户手动创建。
- 设备端日志常含大量其它进程 `failed/error/avc`，过滤时优先限定 `cnss` / `wlan` / `qcacld` / `hdd` / `ipa` 等关键词。
