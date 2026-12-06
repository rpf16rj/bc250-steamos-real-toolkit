# Spec: kyty-vm-patches

> Status: done
> Created: 2026-12-06 · Owner: user ("O mastag consegue com cashyOs, porte os patches dele")

## Context

GTA VI under KytyPS5-Native on 7.2.7 dies with GPU hangs / exit 70 (and,
with `RADV_DIRECTMESH=1`, later a global OOM). MastaG runs it on CachyOS
with linux-cachyos-bc250 patches 0032–0038 + 0040 (Kyty streaming / sparse
VM path). Port them to Valve linux-neptune-72 7.2.7.

## Investigation notes

- [measured] Valve 7.2.7 already carries an `amdgpu_vm_update_ctx` +
  `AMDGPU_VM_EXPLICIT_SYNC` series (different version from MastaG 0030/0031)
  → 0030/0031 skipped; ports use `ctx->adev` / `ctx->vm` / `ctx->sync`.
- [measured] Ports must sit on toolkit 0001–0009 (0003/0005 add
  `gmc_v10_0_flush_gpu_tlb_internal`, which 0036/0038 use).
- [upstream-claim] 0040 fixes "exit 70 within ~1.5 min" in streaming titles.
- [inferred] OOM (~12 GB GTT, 16 GB box) is not addressed by these patches.

## Design

Vendored as `bc250-audio-fix/0010`–`0017` (upstream 0032–0038, 0040), added
to `GFX1013_PATCHES` in `build.sh` only when `BASE` = 7.2.7; their 7 files
added to the GFX1013 pristine-reset list; non-gfx1013 leftover reversal now
walks the list in reverse. Hand-ported hunks: 0032 update_range defer,
0032 settle ctx, 0035 clear_freed run, 0036 sdma `bc250_last_pt`, 0040
`update_range` calls. All new behaviour is opt-in by Kyty (sysfs markers
`bc250_va_defer_tlb_flush`, `bc250_vm_flush`, `bc250_prt_remainder_huge`…)
or default-inert; `bc250_huge_fault` stays default 0.

### Risks

- amdgpu_vm.c core path changes (0033/0035/0040 are not opt-in) → affect
  every VM unmap. Revert: rebuild Combined Fix without `--gfx1013`, or drop
  the 7.2.7 case in build.sh.

## Tasks

- [x] Port 0032–0038, 0040 onto pristine 7.2.7 + 0001–0009
- [x] Compile check (objects + full amdgpu module)
- [x] Apply/reverse verification against base tree
- [x] Wire into build.sh
- [ ] Hardware test

## Verification

- [x] `bash -n build.sh`
- [x] Sequential `patch --fuzz=3` apply reproduces ported files exactly;
      reverse restores base exactly
- [ ] **Hardware test by user** (#1 invalid: ports skipped by BASE gate bug, fixed): rebuild Combined Fix, reboot, check
      `/sys/module/amdgpu/parameters/bc250_vm_flush` and
      `bc250_va_defer_tlb_flush` exist; desktop/gamescope/Steam games normal;
      GTA VI (Kyty) with `RADV_DIRECTMESH=1 %command%` — no exit 70 / gfx
      ring timeout.

## Result

Shipped v1.14.0 — GTA VI 30 min no stall (Kyty, gamescope).
