# BC-250 window map (amdgpu) on the Valve 7.2.7 kernel

## Goal
Port MastaG/erewego's linux-cachyos-bc250 `0044-bc250-amdgpu-window-map` to the
toolkit's amdgpu.ko for 7.2.7, so KytyPS5-Native's `KYTY_AMM_WINMAP` /
`KYTY_DMEM_WINMAP` work here (PPSA38500 title defaults set `KYTY_AMM_WINMAP=1`
since MastaG 86da04ec).

## Problem
Kyty maps each guest memory piece with GEM_VA + mmap/mremap/munmap: ~153 µs of
syscalls and ~9 TLB shootdowns per map, ~21k VMAs, ~200k CPU faults / 3 min in
GTA VI (upstream numbers). 0044 adds `DRM_IOCTL_AMDGPU_BC250_WINMAP` (0x5B):
fixed windows, batches of up to 4096 MAP/UNMAP ops with one GPU TLB flush and
one CPU TLB flush per batch.

## Constraint
Upstream 0044 needs 0043 (`mm: export batched tlb flush for drm`), which
changes vmlinux (`zap_special_vma_range_batched`, `tlb_gather_mmu_alloc`,
`tlb_finish_mmu_free`). The toolkit installs only amdgpu.ko on Valve's
kernel; a full kernel is out of scope (stay on Valve 7.2.7, reversible).

## Design
- New `0023-bc250-amdgpu-window-map.patch` = 0044 rebased on our 7.2.7 series
  (0001-0022; 7.2.7 already has `amdgpu_vm_update_ctx`, 0032=our 0010,
  0035=our 0013). Hunk conflicts (amdgpu_gem.c hunk 6) resolved by hand.
- Module-only CPU side: the gather is replaced by `zap_special_vma_range()`
  (exported GPL in 7.2.7) per replaced range. Same result, one CPU TLB flush
  per op that replaces something instead of one per batch (MAP onto an empty
  range needs none). GPU side unchanged (one flush per batch).
- Zaps coalesced (`struct winmap_zap`): adjacent/overlapping ranges become one
  `zap_special_vma_range()`; a pending range is zapped before PTEs are written
  inside it and before the batch's BOs are released. `amdgpu.bc250_winmap_zaps`
  counts them.
- 0031 not needed: Valve 7.2.7 already has `ctx->explicit_sync_unmap`.
- The opt-in one-job page-table batch (`bc250_winmap_onejob`, all of 0044's
  amdgpu_vm.c / amdgpu_vm.h / amdgpu_vm_sdma.c) is left out: written for 7.3's
  update params; Kyty does not use it. amdgpu_vm.c is unchanged.
- API: `amdgpu_bo_pin(bo, NULL, domain)`, `amdgpu_vm_update_pdes(ctx, false)`,
  `vm->last_tlb_flush`.
- `amdgpu.bc250_winmap` stays 0 by default as upstream (QUERY reports
  enabled 0, Kyty keeps its old path). Game Tune `WINMAP=1` sets it while its
  service runs (Kyty QUERYs at start, before the 2 s watch would see it) and
  restores it on stop.
- build.sh: 7.2.7 list after 0022.

## Status (2026-12-13)
Implemented: 0023 applies and reverses on the 7.2.7 tree; `build.sh --gfx1013
--audio --dsc` builds and verifies amdgpu.ko with it. Not yet tested on hardware.

## Follow-up (2026-12-15)
- build.sh: 0023's files (Makefile, amdgpu_kms.c, amdgpu_gem.h) and the new
  winmap sources are reset with the GFX1013 set; a second run on the same tree
  re-applies 0023 instead of dying on it. Verified with two consecutive runs.
- Upstream fixes ported as 0024-0027 (see CHANGELOG). Upstream's 0044 OOM fix
  (e53d3bff) only touches the onejob batch, which 0023 leaves out.

## Verification
dry-run apply + reverse on a pristine 7.2.7 tree with 0001-0022; module build
in the toolkit flow; user tests on hardware: QUERY ok in Kyty log, GTA VI with
`KYTY_AMM_WINMAP=1` vs `=0` (KYTY_LOG_FLIPS fps, hitches).

## Rollback
`amdgpu.bc250_winmap=0`, `KYTY_AMM_WINMAP=0`, or the toolkit's amdgpu rollback.
