# Spec: gta6-native-opportunities

> Status: implementing (untested on hardware) · Created: 2026-12-10 · Owner: rpf16rj

## Context

GTA VI already runs on the BC-250 through KytyPS5-Native. It runs the PS5's PM4 and shaders
directly; Mesa only presents the frames. What is still missing is speed (target 1080p30; 960p
at 40 CU ~37 fps, 1080p ~27 ms/frame) and the random "gfx stall" exit 70. This spec collects
optimization levers that MastaG has not done yet, each installable by the toolkit or the fork.
Sources are public only: AMD Zen 2 / RDNA docs, the kernel's THP docs and the PS5's public
specs (8 Zen 2 cores in 2 CCX, 16 GB unified). The leaked PS5 SDK is not used.

## Investigation notes

- [measured, kyty-perf-tune run 3/4] With `bc250_huge_fault` on, only 8–16% of the GEM CPU
  faults get 2 MiB. Why they miss: outside VMA 7236, BO reserved 4472, not contiguous 4445
  (COMPACT fixed most of it), **offset not congruent 2339**.
- [inferred] "Not congruent" comes from the address `mmap(nullptr)` picks. amdgpu registers
  no `get_unmapped_area`, and its BOs have no shmem file for `drm_gem_get_unmapped_area` to
  defer to. So a BO mapped from offset 0 starts mid-2 MiB and no extent of it lines up.
- [measured] SteamOS: THP `enabled=always`, `defrag=madvise`, `shmem_enabled=advise`. The
  guest's direct memory is a memfd (shmem), so it gets 2 MiB pages only where it is madvised.
  The game's modules are anonymous memory, so their faults fall back to 4 KiB pages on
  fragmented RAM.
- [upstream-claim, MastaG 0037] In a dense scene, 2 MiB on vs off: L2 dTLB walks 27M/s →
  10M/s, frame 0.3–0.8 ms faster.
- [checked, nothing to do] CPU placement: the BC-250 has 2 CCX × 4 cores like the PS5.
  Kyty's guest-RT mode already maps the title's affinity masks 1:1 and keeps CPUs 13–15 for
  itself.

## Design (implemented)

| # | Where | What | Off switch |
|---|---|---|---|
| 1 | fork `gemBacking.h` | `MADV_HUGEPAGE` on the guest memfd's alias and on every view of it | `KYTY_GUEST_THP=0` |
| 2 | fork `runtimeLinker.cpp` | `MADV_HUGEPAGE` on each module; `MADV_COLLAPSE` on its code segments at load; the log reports `Huge pages: … code X/Y MiB collapsed` | `KYTY_GUEST_CODE_THP=0` |
| 3 | fork `gemBacking.h` | whole-BO and alias mappings at 2 MiB-aligned addresses (reserve + `MAP_FIXED`) | `KYTY_GUEST_THP=0` |
| 4 | toolkit kernel `0021-bc250-thp-aligned-bo-mmap.patch` | amdgpu `get_unmapped_area`: `thp_get_unmapped_area` congruent with the offset inside the BO, for every process (Mesa games too) | `amdgpu.bc250_thp_align=0` (runtime) |

- Fork commits `bc1e17de`, `89fec90b`, `5b0f565d` (branch `bc250-toolkit`, local).
- 0021 is in `build.sh`'s 7.2.7 list after 0017. `amdgpu_drv.c` is reset to pristine before
  each build. Verified: applies and reverses on pristine, applies on top of the pcon/vcn
  patches, and `amdgpu_drv.o` builds warning-free.

### Risks

- 1/3: more RAM used by 2 MiB shmem pages inside partly used blocks. Mitigation: the env
  switch; the game tune's `shmem_enabled=within_size` already accepts this.
- 2: `MADV_COLLAPSE` can stall the load for a moment while it compacts (once, at load).
- 4: only the mapping address changes. A process that relied on the kernel's exact choice
  without `MAP_FIXED` would be a bug in that process. Runtime switch to turn it off.

## Tasks

- [x] 1–4 implemented and committed locally.
- [ ] User: build the fork (`toolkit-release.sh all`, after merging MastaG) and the amdgpu
      module; run GTA VI with the game tune on; compare `bc250_huge_fault_why[3]` (not
      congruent) and hits against run 4; frametime A/B with `KYTY_GUEST_THP=0` /
      `KYTY_GUEST_CODE_THP=0` / `bc250_thp_align=0`.
- [ ] Candidates still open: "outside VMA" misses (block pieces whose guest address and BO
      offset differ mod 2 MiB); exit 70 gfx stall (needs a hardware repro and logs).
