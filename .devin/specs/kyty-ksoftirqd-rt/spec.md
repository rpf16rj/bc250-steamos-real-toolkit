# Spec: kyty-ksoftirqd-rt

> Status: testing
> Created: 2026-12-07 · Owner: user ("Sim, com spec")

## Context

KytyPS5-Native runs a PS5 game's threads at real-time priority (`KYTY_THREAD_RT`,
on by default). `ksoftirqd/N` stays at normal priority and waits behind them, so
GPU page-table updates finish late. The symptoms are Kyty's "live VM flush
failed: timed out", exit 65 (the game's loading watchdog) and exit 70 (GPU page
fault). MastaG fixed this with a one-line service. This spec ports it into the
toolkit's Kyty component. Upstream source:
MastaG/linux-cachyos-bc250 `packages/bc250-fixes/bc250-ksoftirqd-rt.service`
(bc250-fixes 1-5, commit "bc250-fixes: run ksoftirqd above real-time game
threads", 2026-12-06).

## Investigation notes

- [measured] Every `ksoftirqd/N` here is `TS` (normal priority).
- [measured] The GTA VI log (`PPSA38500.log`) has 15 "live VM flush failed"
  lines. The last runs still exited with exit=0.
- [upstream-claim] On board1, with ksoftirqd at normal priority, a GPU fault
  (exit 70) came within 1.5 min. FIFO 99 fixes this. Without RT game threads
  it changes nothing noticeable.
- [inferred] The unit goes in `/etc/systemd/system`, like `bc250-cpufreq`.
  `/etc` survives SteamOS updates, so it needs no keep-list entry. After an
  A/B slot switch, re-running Kyty Install reapplies it, the same as the
  helper and GRUB parameters.

## Design

`start.sh`, Kyty component (no new menu item):
- `KYTY_SOFTIRQ_UNIT=/etc/systemd/system/bc250-ksoftirqd-rt.service`. The
  content is upstream's: oneshot,
  `for p in $(pgrep -x "ksoftirqd/[0-9]+"); do chrt -f -p 99 "$p"; done`,
  `RemainAfterExit=yes`, `WantedBy=multi-user.target`.
- `kyty_softirq_installed()`: probe = the unit file exists and is enabled.
- `kyty_softirq_apply()`: write the unit, `daemon-reload`, `enable --now`
  (applies at once, no reboot needed). Idempotent.
- `kyty_softirq_revert()`: `disable --now`, remove the unit, `daemon-reload`.
  Note: priorities return to normal at the next reboot.
- `install_kyty`: after the kyty-lodhw helper, `confirm` "ksoftirqd above
  the game's real-time threads (fewer exit 65/70)?" → `kyty_softirq_apply`.
  An existing install gets it by running Install again (the download is
  skipped, since the AppImage is already current).
- `revert_kyty`: calls `kyty_softirq_revert`.
- `run_kyty_status`: a line "ksoftirqd: FIFO 99 / normal" (from
  `ps -o cls= -C ksoftirqd/0` or `chrt -p`).
- If upstream `bc250-fixes` (CachyOS) already ships the same unit in
  `/usr/lib/systemd/system`, ours in `/etc` takes precedence with the same
  content. Not relevant on SteamOS.

### Risks

- FIFO 99 softirq threads can preempt everything, including game and
  audio threads, if softirq traffic is heavy (network, USB). Upstream
  tested this on board1 without regressions. Revert: menu → Revert Kyty,
  or `systemctl disable --now bc250-ksoftirqd-rt` plus a reboot.
- Affects the whole system, not only Kyty. For non-RT workloads the effect
  is negligible ([upstream-claim]).

## Tasks

- [x] 1. Add the unit var plus `kyty_softirq_{installed,apply,revert}`
- [x] 2. Wire into `install_kyty`, `revert_kyty` and `run_kyty_status`
- [x] 3. CHANGELOG (en + pt-br) under Unreleased

## Verification

- [x] `bash -n start.sh`
- [x] Probes run on this box (state "normal (TS -)", not installed); unit passes
      `systemd-analyze verify`; pgrep matches all 16 ksoftirqd. Root apply/revert
      left to the hardware test (sudo needs a password). Original item:
- [ ] Functions run on this box: apply twice (idempotent), status shows
      FIFO 99, revert removes the unit
- [ ] **Hardware test by user**: Kyty → Install (re-run). Then
      `ps -eo cls,rtprio,comm | grep ksoftirqd` shows `FF 99`; after a
      reboot it is still `FF 99`. Play GTA VI for 30+ min: the count of
      "live VM flush failed" in `PPSA38500.log` drops (baseline: 15), and
      there is no new stutter or audio crackle.

## Result

