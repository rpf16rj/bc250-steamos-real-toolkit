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

### Round 2 (research by 3 parallel agents, 2026-12-10)

Findings [measured on this board unless marked]:
- Exit 70: the Steam session's memlock hard limit is 8 MiB (`DefaultLimitMEMLOCK=8388608`).
  Kyty mlocks its userptr ranges (`gemBacking.h` RegisterExternalUnlocked), so everything past
  8 MiB stays movable. A moved userptr page stops Kyty's KFD queues until amdgpu's timeout.
  The game tune's proactive compaction and fast khugepaged moved exactly these pages.
  5 of 7 exit 70s in `PPSA38500.log` say "reset by amdgpu". [inferred chain, unproven]
- The other exit 70 is a gfx stall: an EQUAL wait one short of its value with every compute
  queue idle (MastaG #15; async compute vs gfx ordering, worse at ≥32 CU [upstream-claim]).
- The game is CPU-bound (guest code 84.6% [upstream-claim #55]). The 243 GB zstd archive is
  decompressed on the same cores; KYL4/LZ4 measured 34.2 → 29.4 ms/frame [upstream-claim].
- Clocks, caches, registers, CU count: no lever (+1 fps at 1850 MHz; 40/40 CU already on).

| # | Where | What | Off switch |
|---|---|---|---|
| 5 | game tune (install) | `DefaultLimitMEMLOCK=8M:12G` drop-ins for system and user managers (after reboot) | Remove the game tune |
| 6 | game tune (Kyty) | proactiveness 0, khugepaged at defaults while Kyty runs | `NO_MIGRATE=0` |
| 7 | game tune (Kyty) | unbound workqueues on CPUs 13–15 | `WQ_PIN=0` |
| 8 | game tune (Kyty) | C2/C3 off on CPUs 13–15 | `CSTATE=0` |
| 9 | fork title-defaults `PPSA38500.json` | `TRANSLATE_FAST=1`, `WATCH_GFX_MS=600` (stop before amdgpu's reset wedges the board) | User env file |
| 10 | kernel `0022-bc250-huge-fault-wait-reserved.patch` | 2 MiB fault waits for a reserved BO the TTM way instead of falling to 4 KiB (22% of declines) | `amdgpu.bc250_huge_wait=0` |

0022: verified on pristine `amdgpu_gem.c` + 0010/0012/0015 (forward + reverse); `amdgpu_gem.o`
builds clean. Fork commit `8b413dcc`.

User-side, not code: convert the archive with `kyl4conv` (~272 GB output, needs another disk);
keep frame gen off for GTA VI; A/B tests for exit 70 H1: `KYTY_NATIVE_GPU_ACB_AHEAD=0`, then
`KYTY_NATIVE_GPU_KFD_CU_CLAMP=1`, then one session at 24 CU.

Still open: a watchdog "rescue" mode in Kyty (release a stuck EQUAL label instead of exit 70);
profiling MapView (~0.2 ms per call, ~10% of a streaming thread).

### Round 3 — CPU latency, not CPU throughput (2026-12-10)

- [upstream-claim, superkeka#55] Job workers are on CPU only 50-60% of the time and blocked the rest
  (queue runs dry, KernelWaitEventFlag); IPC 0.30, 40% LLC miss. A real PS5 is ~25% faster with the
  same CPU, clock and GDDR6: the gap is latency on the job graph's critical path.
- [measured] cpu0 since boot: C2 1.53M entries (avg 818 us), C3 2.25M (avg 494 us), C1 avg 107 us.
  The workers' idle gaps are deep sleeps; each critical-path wake pays the CC6 exit (ACPI 350/400 us).
  Model: ~600 deep entries/s per CPU x 13 CPUs; if 10% sit on the critical path, ~1-3 ms/frame.
- [measured] The CPU has AMD PQoS: `cat_l3 cdp_l3 cqm_llc cqm_occup_llc mba`, resctrl in the kernel.
  No one in MastaG's or the community's repos uses it (searched).
- [inferred] CCX1 (CPUs 8-15, 4 MiB L3) holds 5 title workers and Kyty's helpers (13-15: zstd
  decompression at hundreds of MB/s, file reads, audio, PM4). Every streamed MB evicts title data.

| # | Where | What | Off switch |
|---|---|---|---|
| 11 | game tune (Kyty) | C2/C3 off on every CPU while Kyty runs | `CSTATE_ALL=0` |
| 12 | game tune (Kyty) | resctrl group for Kyty's threads pinned to 13-15, 4 of 16 L3 ways per CCX; title keeps all ways; `status` shows the group's LLC occupancy (CQM) | `L3_CAT=0` / `L3_HELPER_WAYS` |

Test: same route, A/B `CSTATE_ALL` and `L3_CAT` one at a time (in-game FPS counter patch, or
`KYTY_LOG_FLIPS`); watch CPU temperature with CSTATE_ALL. If L3_CAT helps, next: 2-way limit, and
a second group for gamescope/Steam on CCX0.

## Tasks

- [x] 1–4 implemented and committed locally.
- [ ] User: build the fork (`toolkit-release.sh all`, after merging MastaG) and the amdgpu
      module; run GTA VI with the game tune on; compare `bc250_huge_fault_why[3]` (not
      congruent) and hits against run 4; frametime A/B with `KYTY_GUEST_THP=0` /
      `KYTY_GUEST_CODE_THP=0` / `bc250_thp_align=0`.
- [ ] Candidates still open: "outside VMA" misses (block pieces whose guest address and BO
      offset differ mod 2 MiB); exit 70 gfx stall (needs a hardware repro and logs).
