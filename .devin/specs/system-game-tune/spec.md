# Spec: system-game-tune

> Status: testing (user)
> Created: 2026-12-10 · Owner: user ("Sobre o tune, quero que ele funcione em todo o sistema")

## Context

`bc250-kyty-tune` (spec `kyty-perf-tune`, toolkit v1.15.0) applies kernel/memory/CPU settings
only while `kyty_emulator` runs, and is installed only with the fork's KytyPS5-Native. The user
saw GTA VI load faster with it and wants the same for every game on the system.

## Investigation notes

- [measured, kyty-perf-tune runs 1-4] Every lever applied and restored cleanly on this board;
  which lever made GTA VI load faster was never isolated (no A/B).
- Levers and who they apply to [inferred from what each touches]:
  | lever | what | applies to |
  |---|---|---|
  | CPU_GOV | governor `performance` (boot default: `schedutil`, `bc250-cpufreq.service`) | any game |
  | SWAPPINESS | `vm.swappiness` 10: page cache goes before the game's memory | any game |
  | THP_DEFRAG | THP `defrag` defer+madvise, khugepaged 16384 pages / 1 s | any game |
  | COMPACT | `compact_memory` at game start + `compaction_proactiveness` 60 | any game |
  | THP_SHMEM | `shmem_enabled` within_size: 2 MiB pages for memfd/shmem | mainly Kyty (its guest memory is a memfd); harmless elsewhere |
  | IRQ_PIN | amdgpu IRQ on CPUs 13-15 | Kyty only: those are the CPUs Kyty keeps for itself; other games use all CPUs |
  | GPU_HUGE_FAULT | amdgpu `bc250_huge_fault` | Kyty only (experimental) |
- Game detection: Steam starts every game, including non-Steam shortcuts (Kyty, MKW recomp,
  emulators), under `reaper SteamLaunch AppId=<id>`; that process lives exactly as long as the
  game. [measured] seen today for the MKW shortcut (AppId=4062294824). Games started outside
  Steam (desktop) are covered by an optional process-name list in the conf.

## Design

Generalize the existing script instead of adding a second one (one service, one conf):

- `bc250-kyty-tune` → `bc250-game-tune` (`external/bc250-steamos/bc250-game-tune/`), unit
  `bc250-game-tune.service`, conf `/etc/bc250-game-tune.conf`.
- `watch` (every 2 s): "a game runs" = a `reaper SteamLaunch` process exists, or any name in
  `GAMES=` (default `kyty_emulator`) runs. On start: the generic levers. If `kyty_emulator` is
  also running: the Kyty-only levers on top (IRQ_PIN, THP_SHMEM, GPU_HUGE_FAULT), as today.
  When the last game exits: everything restored (same save/restore file in /run).
- Kyty-only levers are applied/restored on their own as `kyty_emulator` starts/stops inside a
  game session, so a Kyty game started from a running session still gets them.
- Toolkit: own component in **Extras** (`install_game_tune` / `revert_game_tune` /
  `game_tune_installed`, status line, Revert All, Verify). Files live in /etc (survives SteamOS
  updates; no keep-list entry). BC-250 Sleep's restart list: rename the unit.
- Migration: installing it removes `bc250-kyty-tune` (unit + script) and carries its conf
  values over (the user's `GPU_HUGE_FAULT=1` included). Install KytyPS5-Native (fork) then
  installs/updates `bc250-game-tune` instead of the Kyty-only one.

### Risks

- Governor `performance` for every game → more heat/power while playing (restored at exit;
  `CPU_GOV=0` turns it off). Desktop idle is unaffected.
- Steam leaves `reaper` running if a game hangs on exit → settings stay until it ends.
- swappiness 10 with a 16 GB UMA board under heavy RAM use: more page-cache eviction, never
  the game's memory — the intended direction.
- Revert: Extras → uninstall, or Revert All; ExecStopPost restores every saved value.

## Tasks

- [x] 1. Script: generic/Kyty lever split, reaper + `GAMES=` detection, migration of the old conf
- [x] 2. start.sh: component (install/revert/installed/status), Extras entry, Revert All, Verify,
      Kyty fork install switches to it, SLEEP_RESTART_UNITS rename
- [x] 3. CHANGELOG (en + pt-BR), .kb note

## Verification

- [x] `bash -n` on the script and start.sh; `status` as a user (read-only)
- [x] Sandbox run (fake /proc and /sys in the scratchpad): game → generic levers; Kyty → its
      levers added; Kyty exits → only its levers back; last game exits → all values back
      (sysfs choices restored as the active word); old conf carried over (GPU_HUGE_FAULT=1 kept)
- [ ] **Hardware test by user**: `bc250-game-tune status` while a Steam game (not Kyty) runs →
      governor performance, swappiness 10; after exit → schedutil, original values. Kyty game →
      plus IRQ on 13-15. GTA VI load time unchanged or better.

## Result

<pending>
