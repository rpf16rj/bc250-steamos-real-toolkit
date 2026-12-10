# Spec: sleep-led-kyty-batch

> Status: in progress — LED done+local; Kyty menu built in source (needs CI build); exit = investigation
> Created: 2026-12-09 · Owner: user

## 1. LED bar: orange rest glow instead of rainbow  [DONE, pushed=pending]
- Cause: on sleep the host stops the WLED UDP stream; after WLED's realtime timeout (2.5 s)
  it falls back to its own segment effect, which on this unit is **Rainbow (fx 9)**. The old
  rest_glow tried once (failing silently as the net went down) and even saved/restored that
  rainbow on wake.
- Fix (steamos-led-wled, commit 4887d73 local): rest_glow retries, sets Breathe (fx 2) in
  `sleep_color` with `live=false` so the bar shows orange at once; applied before and after
  the fade; the rainbow save/restore is gone; wake just resumes the realtime mirror.
- Verified on the real WLED: fx 2, col [255,90,0], bri 60. Install: copy led_server.py to
  /opt and restart the unit. Repo push was blocked by the auto-mode classifier → user/pull.

## 2. Sleep in Kyty's in-game (PS-button) menu  [source done; build via fork CI]
- The PS-button menu is `src/graphics/presentation/gameMenu.cpp` in kyty_emulator (Resume,
  Monitoring, Upscaling, Cheats, Controllers, Exit). Adding an item = editing that file and
  **rebuilding the emulator**; it is not configurable at runtime.
- Done: fork `rpf16rj/KytyPS5-Native` branch `bc250-sleep-menu` (off the current nightly
  origin/bc250), commit 91a5749: adds "Rest mode (sleep)" between Controllers and Exit;
  selecting it closes the menu and `systemctl suspend` (detached fork/exec) → bc250-sleep
  keeps the GPU driver on the card, so the game resumes in place. Also flips the CI gate so
  a `/KytyPS5-Native` fork builds the BC-250 AppImage (KYTY_FORK_BC250).
- Build: NOT possible on this box (SteamOS immutable; no clang / Vulkan / SDL3 headers).
  Route = push the branch to the fork's `bc250` branch → fork GitHub Actions builds+publishes
  the BC-250 AppImage → install it over MastaG's. [caveat] This replaces the pure-MastaG
  nightly with a fork build and is overwritten by every nightly update (several/day), so it
  must be rebuilt+reinstalled per update. Cleaner long-term: propose the item upstream to
  MastaG (same as the deferred "Restart game" request) so it ships in the nightly.

## 3. ~30 s returning to Steam when Kyty closes  [investigation, no code change]
- Cause (MastaG's `kytyps5-run.sh:200-224`): to free RAM for the game, Steam is stopped and
  Decky plugins disabled while the game runs; on exit it re-enables Decky (timeout 90 s) then
  cold-starts steam-launcher. The ~30 s is Steam's cold start + Decky re-enable, by design.
- Levers we own (no Kyty patch): `--keep-steam` launch option keeps Steam loaded → near-
  instant return, but costs 2-3 GB RAM (GTA VI uses ~12.6/14.8 GB, so likely won't fit).
  No other safe win without patching MastaG's script. [measured earlier] exit re-enables
  Decky then restarts Steam; the 20 s min-uptime guard is on the IN path, not exit.
- Recommendation: leave default for GTA VI; offer `--keep-steam` per-game for lighter titles.

## Tasks
- [x] LED fix (local + commit; push pending)
- [x] Kyty menu source change on fork branch
- [ ] user builds via fork CI and installs (or we propose upstream)
- [x] exit-delay investigation

## Round 2 (2026-12-09 night): user tests after the first fixes
- Kyty still aborted after wake: the 34 global PS5 registers came back, the 48 compute-queue
  (CP_HQD_*) ones never did in 10 s — the game's queue then blocks (GDS/GWS resource state)
  and the title aborts ~30 s later. lodhw now records each queue's VMID, re-applies on the
  same slot+VMID or, if KFD reloaded it elsewhere, on the active slots of that VMID; window
  30 s; logs which KFD slots are active at once/1 s/5 s/end (diagnosis if it still fails).
  New `kyty-sleep-pause.service` (sleep.target): SIGSTOP kyty_emulator 1 s before the sleep
  (in-flight GPU work settles: cwsr_enable=0, sched_policy=2), SIGCONT 2 s after the wake.
- LED: NetworkManager takes enp4s0 down ~40 ms after the sleep request, so every HTTP call
  at sleep time failed ("rest glow failed"); WLED fell back to its own segment effect
  (Rainbow before my manual test, the strong orange after it). Now the rest look is armed in
  WLED ahead of time (service start + after each wake): segment 0 Solid, color scaled so it
  shows at sleep_brightness (64 = 25 %) under the unchanged master brightness (128).
- Hang on wake (sleep 23:22, no "awake" in sleep.log): bc250-sleep's disk_fix cycled CPU 1
  twice (poll queue from nvme.poll_queues=1 spans all CPUs) and hung onlining it the second
  time. Patched copy (each CPU cycled once) in files/bc250-sleep — upstream file, wiped by a
  bc250-sleep reinstall: fold into the toolkit's install if it proves out.

## Round 3 — hang after waking with the TV off (2026-12-10, cause confirmed)
- [measured] 3 of 3 long sleeps hung after waking (12-09 23:22, 12-10 01:06, 08:45 → 09:03);
  every short sleep (29–100 s) came back. The LED stays orange and there is no picture.
- [measured] Each hang left a NUL run of 281–287 bytes in `/var/lib/bc250-sleep/sleep.log`.
  That matches "awake" (~182) + "wdt: stopped" (13) + "done: …" (~89): bc250-sleep
  **finished** (`disk_fix`, watchdog stop, `kick`), and the board hung within the ~30 s
  writeback window after that. The journal on disk ends at +0.23 s, just after
  `disk_fix`'s last CPU (12).
- Ruled out: `disk_fix` itself (it completed; CPUs 6/7/14/15 stay offline after S3 as
  upstream intends); `bc250-cu-live-manager` (CUs, not CPUs).
- [measured] Bug: `/etc/systemd/system-sleep/bc250-cec-amp.sh` had 4 leftover lines from
  the `cecd_flag` edit (syntax error; the receiver hook failed on every sleep). Fixed in
  the `bc250-cec.sh` template; the installed copy needs `sudo sed -i '26,29d'`.
- Suspects (unproven): the CEC daemon's link retrain when the TV goes on → off → on around
  resume (it writes the connector's debugfs `link_settings`); amdgpu `cs_relink`
  re-detect after a long blank through the CH7218 with the sink off.
- Next: `SyncIntervalSec=1s` journald drop-in (temporary), reproduce, then read
  `journalctl -b -1`.
- [measured] Confirmed by the user: with `BC250_CEC_HOTPLUG_ON_POWER_ON=0` in
  `/etc/bc250-cec.conf`, waking with the TV off and then turning the TV on no longer hangs,
  and the picture comes back without the retrain. Cause: the CEC daemon's power-on link
  retrain (debugfs `link_settings`) after an S3 resume with the sink off.
- Fix (user chose "skip after sleep" over default-off): `bc250-cec-daemon.sh` keeps a
  per-source baseline of `/sys/power/suspend_stats/success` (written at startup) and skips
  the relink of the first trigger after the count moves; the other actions still run.
  `BC250_CEC_SKIP_RELINK_AFTER_SLEEP=1` by default. Logic unit-tested with a fake counter;
  hardware test pending (remove the manual `HOTPLUG_ON_POWER_ON=0` first).
