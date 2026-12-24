# Warning cleanup patches

- `0001-normalize-kconfig-and-defconfig.patch` runs before defconfig. It
  normalizes CRLF Kconfig files, removes duplicate assignments while keeping
  their effective values, and unifies charger types with the vendor bools.
- `0002-qcacld-shallow-git-history.patch` skips qcacld Change-Id lookups when
  the parent commit is unavailable in a shallow clone, preserving empty IDs.
- `0003-add-void-prototypes.patch` adds `void` to two no-argument function
  definitions without changing their ABI.
- `0004-fix-section-mismatches.patch` marks the two manifest helpers as
  init-only and preserves the tracepoint table with `__refdata`.

The build temporarily enables `CONFIG_DEBUG_SECTION_MISMATCH` so the next
successful log identifies the actual symbols that need follow-up review.
