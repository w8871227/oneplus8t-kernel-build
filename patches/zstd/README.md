# Zstandard 1.5.7 backport

These patches are applied in numeric order by `prepare_monolithic.sh`.

Reference: `oplus-kona/android_kernel_oneplus_sm8250` through commit
`25bf7b60e177fdafe92e5c5c63b272c10865bddb` (Linux 4.19.325).

- `0001-import-zstd-1.5.7-library.patch`: upstream zstd 1.5.7 library,
  kernel wrappers, and follow-up build fixes.
- `0002-add-zstd-common-kconfig.patch`: add the shared zstd common object
  dependency required by the new library Makefile.
- `0003-migrate-zstd-users-to-new-api.patch`: migrate crypto, Btrfs, F2FS,
  pstore, and SquashFS callers while preserving the older local F2FS logic.

The boot-time `decompress_unzstd` path is intentionally not included because
it is absent from this kernel tree. The final `zstd_lib.h` identifies the
library as version 1.5.7.
