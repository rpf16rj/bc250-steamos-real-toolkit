# Spec: kyty-perf-tune

> Status: done (installed with the fork's KytyPS5-Native, toolkit v1.15.0)
> Created: 2026-12-08 · Owner: user ("especifique e já faça")

## Goal
Speed up KytyPS5-Native (CPU and GPU) through kernel and memory settings, with no quality
loss, no Kyty code changes and no kernel changes (stay on 7.2.7). Every change is applied
only while `kyty_emulator` runs and is restored when it exits.

## Investigation (measured on this board, 2026-12-08)
- [measured] Guest direct memory = a memfd (shmem), 13.5 GiB, touched on first use
  (`gemBacking.h`). `shmem_enabled=advise`, and Kyty never calls madvise, so it runs on
  4 KiB pages only: the CPU's TLB misses on every access across GBs of data.
- [measured] Other guest ranges (flexible memory, code, stacks) are anonymous `MAP_PRIVATE`
  memory. THP is `always`, but `defrag=madvise` means no compaction when a fault fails,
  and khugepaged only scans 4096 pages every 10 s, so huge pages arrive late or never.
- [measured] `vm.swappiness=120` (SteamOS default, tuned for zram). Here zswap sits on a
  disk swap. 120 prefers swapping anonymous/shmem pages (the game's memory) over dropping
  the page cache (8 GB buff/cache seen at idle) → I/O stalls while the game streams.
- [measured] CPU governor `schedutil`. RT tasks already go to max frequency, but Kyty's own
  CFS threads (presenter, submit, audio) ramp up.
- [measured] amdgpu IRQ 50: affinity 0-15, all interrupts on CPU 13 today, but that is luck.
  Kyty keeps CPUs 13-15 for its own threads, 0-12 for the title's RT threads.
- [measured] amdgpu `bc250_huge_fault` (MastaG, experimental, runtime-writable): maps
  resident GTT blocks to the CPU with 2 MiB entries instead of 4 KiB. It has statistics
  (`_hits/_misses/_why`) and an A/B switch (`bc250_huge_zap`). Off by default.
- [checked, rejected] Mesa/RADV: Kyty native GPU writes PM4 directly; RADV only presents
  and runs Helix → no meaningful gain there. `vm_fragment_size` and boot params:
  read-only/boot only, risky, GTT pages are not mapped with fragments → skipped.
  sched_ext (`scx_lavd`): the title's threads are SCHED_FIFO, which sched_ext does not
  schedule → no gain. 40 CUs: out of scope (user decision). GPU clock governor: user's
  OC config, not touched.

## Design
`bc250-kyty-tune` (bash, root) + `bc250-kyty-tune.service` (systemd, /etc). It watches
for `kyty_emulator` every 2 s. On start it saves the current values to /run, then applies
the levers that are on in `/etc/bc250-kyty-tune.conf`. On exit (or service stop) it
restores the saved values. Levers (1 = on):
| key | lever | default |
|---|---|---|
| SWAPPINESS | `vm.swappiness` → 10 | 1 |
| THP_SHMEM | `shmem_enabled` → within_size (memfd guest memory gets 2 MiB pages) | 1 |
| THP_DEFRAG | `defrag` → defer+madvise; khugepaged 16384 pages / 1 s | 1 |
| CPU_GOV | governor → performance | 1 |
| IRQ_PIN | amdgpu IRQ → CPUs 13-15 | 1 |
| GPU_HUGE_FAULT | `bc250_huge_fault=Y` (experimental) | 0 |
| COMPACT | `compact_memory` at game start + `compaction_proactiveness` 60 | 1 |

## Tasks
- [x] 1. Investigation
- [x] 2. Script + unit + conf in `tools/`, `install`/`remove` subcommands
- [x] 3. User runs on hardware (runs 1-4 below; in daily use since 2026-12-08)
- [x] 4. Integrated (2026-12-10, user: "precisa instalar junto com o kyty do meu fork"):
      script vendored to `external/bc250-steamos/bc250-kyty-tune/`; Install KytyPS5-Native
      installs/updates it when the source is the fork (`kyty_tune_apply` = the script's
      `install` + a restart, conf kept); Revert KytyPS5 removes unit, script and conf
      (`kyty_tune_revert`, ExecStopPost restores live values); KytyPS5 Status shows it;
      BC-250 Sleep restarts it after a wake (SLEEP_RESTART_UNITS). Files live in /etc,
      which survives SteamOS updates, so no atomic-update keep-list entry is needed.

## Verification
`bash -n`; dry run with `status`; the user measures frametimes with all levers off vs on,
and `GPU_HUGE_FAULT` alone.

## Hardware results
- 2026-12-08 (run 1), GTA VI running, all levers on except GPU_HUGE_FAULT: everything applied
  (swappiness 10, within_size, defer+madvise, performance, IRQ 13-15).
  kyty_emulator Rss 411 MiB, ShmemPmdMapped 2 MiB, AnonHugePages 190 MiB, SwapPss 173 MiB.
  [inferred] Rss is small because GPU-resident blocks leave the memfd and become GTT GEM
  buffers (VM_PFNMAP, not counted in Rss): THP_SHMEM covers almost none of the game's
  memory. The CPU side of that memory is where 2 MiB pages matter → next: GPU_HUGE_FAULT=1.
- Run 2 (GPU_HUGE_FAULT=1 in conf): not applied — `watch` sourced the conf only at service
  start (journal: same PID 52604, same lever list). Fixed: `apply` re-reads the conf.
  SwapPss went 20 MiB → 223 MiB within one session with swappiness 10 → RAM pressure.
- Run 3 (GPU_HUGE_FAULT=1 applied, no crash reported): hits 1634 (= 3.2 GiB mapped with
  2 MiB entries), misses 18596. why: outside VMA 7236, BO reserved 4472, BO state 124,
  offset not congruent 2339, pages not contiguous 4445. Outside-VMA / congruence come from
  how Kyty maps block pieces (Kyty-side, out of scope); not-contiguous is memory
  fragmentation → added lever COMPACT (compact_memory at start, proactiveness 60).
  Frametime A/B still missing.
- Run 4 (COMPACT=1). Counters are cumulative since module load, so deltas vs end of run 3:
  hits +2608, misses +14008 → hit rate 15.7% (run 3: 8.1%); "pages not contiguous"
  +636 = 4.5% of misses (run 3: 24%). COMPACT does what it targets. Frametime A/B still
  missing.
