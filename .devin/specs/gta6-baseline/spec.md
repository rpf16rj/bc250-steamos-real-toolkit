# Spec: gta6-baseline

> Status: draft
> Created: 2026-12-07 · Owner: user (GTA VI on Kyty optimization brief, Phase 0)

## Context

Phase 0 of the GTA VI / Kyty optimization brief: a measurement harness, a
reproducible route and a baseline, before any optimization. Targets: render
≥ 1920×1080, 30 fps locked (1% low ≥ 29, p99 ≤ 36 ms) and < 20 ms of latency
added by the emulator. The game already reaches gameplay.

## Investigation notes

**Measured on this box**
- [measured] Compatibility: GTA VI (PPSA38500 01.002.001) boots and plays in
  native mode on custom Kyty 082f4019 (upstream 24d6074 + toolkit output).
  Open failure: intermittent "gfx stall", exit 70 (upstream issue #11; 2×
  on 2026-12-07, 35 s and ~6 min).
- [measured] Existing data points, all with the **40-CU live unlock active**
  (`bc250-cu-live-manager`, 40/40 at boot) and GPU at 1600 MHz:
  - 960p render, game TAA, 40 FPS patch at 120 Hz: ~37–38 fps (user overlay).
  - 1440p render: ~30 fps.
  - 1080p render: ~27 ms GPU per frame (earlier session estimate).
  - 1850 MHz: about +1 fps, loud fans, one hard crash → not a lever.
- [measured] Game GPU work bypasses Vulkan/Mesa: PS5 PM4 and shaders run
  natively (small ISA patches); the Vulkan pipeline cache stays "initialized
  empty". So there is **no shader-compile stutter path to optimize**, and the
  RADV extensions (mesh, GPL, descriptor buffer) do not matter for the
  game's own rendering, only for presentation/HLX.
- [measured] Latency knobs already at minimum: `KYTY_NATIVE_GPU_FRAMES_AHEAD`
  defaults to 1 (range 1–8); `KYTY_FLIP_SUBMIT_DEPTH` is off.
- [measured] Tools present: mangohud 0.8.3, perf (paranoid 2), umr, evtest,
  vulkaninfo; sched_ext built in (`CONFIG_SCHED_CLASS_EXT=y`). Not present:
  radeontop, clang/BOLT on the host (available inside the `kyty-build`
  container via apt).
- [measured] RADV here exposes `VK_AMD_anti_lag`, `VK_KHR_present_wait`/`id`
  and `swapchain_maintenance1`. These are candidates for the presentation
  side (Phase 1).

**Inferred**
- [inferred] **Conflict with the brief.** The 1080p ≈ 27 ms figure is *with*
  40 CUs. At 24 CUs (60% of the shader units), a GPU-bound scene should land
  around 40–45 ms (~22–25 fps). That makes "1080p, 30 locked" unreachable
  without 40 CU unless Phase 3 game-setting patches cut ≥ 35% of the GPU
  cost. Even with 40 CU, p99 ≤ 36 ms at 1080p is borderline (27 ms
  average). The baseline must measure both CU states before anything is
  promised.
- [inferred] The Kyty log has no frame-time statistics by default.
  MangoHud's CSV log is the frame-time source (Kyty presents through Vulkan,
  so the layer sees every present).

## Design

**No system or `start.sh` change in this phase.** It only adds a repo tool
and user-config files:
- `tools/kyty-bench/kyty-bench.sh` (repo, bash):
  - `arm <label>`: appends `MANGOHUD=1` and
    `MANGOHUD_CONFIG=no_display,autostart_log=60,log_duration=120,output_folder=~/kyty-bench/<label>`
    to `env/PPSA38500`, saving the previous env file first. Logging starts
    60 s after launch and records 120 s.
  - `disarm`: restores the saved env file.
  - `report <dir>`: Python over the MangoHud CSV → avg fps, 1% low, 0.1%
    low, frame time p50/p95/p99, max, count of frames > 36 ms, GPU/CPU clock
    and temperature averages, plus the Kyty log state (upscaler, render size,
    patches, CU state from the cu-live-manager journal, governor max).
- **Route** (user picks once, same every run): load the same save, stand
  still 60 s (warm-up), then drive one fixed street loop for 120 s. Two
  scenes are recorded per config: "parado" (standing still) and "rota"
  (driving the loop).
- **Latency**, Phase 0 level:
  - (a) Pipeline estimate from the log: frames ahead, flip rate, gamescope
    composite, frame time.
  - (b) Optional measured: phone slow-motion (240 fps) filming the
    controller and the screen, counting frames from button press to the
    first change on screen.
  - A real PS5 reference is only possible if the user has one. Otherwise
    the "added latency" is reported against the game's intrinsic pipeline
    estimate, labeled as an estimate.
- Baseline matrix: 960p TAA (current) and 1080p TAA, each with 40 CU and
  with 24 CU (user disables the live manager and reboots). Four runs.
- Results go to `.kb/kyty.md`.

### Risks

- MangoHud layer inside Kyty's Vulkan presentation could crash or cost fps.
  Mitigation: `no_display`, and `disarm` restores the env file. First armed
  run compared against the user's overlay fps.
- The gfx stall (#11) can end a run early. The report discards runs < 120 s.

## Tasks

- [ ] 1. Write `kyty-bench.sh` (arm/disarm/report)
- [ ] 2. Dry-test `report` on a synthetic CSV
- [ ] 3. User runs the 4-run matrix and the route, 2 scenes each
- [ ] 4. Baseline table in `.kb/kyty.md`, prioritized bottleneck list, go/no-go
      on the 1080p@30 target

## Verification

- [ ] `bash -n tools/kyty-bench/kyty-bench.sh`
- [ ] `report` produces correct numbers on a synthetic CSV with known values
- [ ] **Hardware test by user**: armed GTA VI run produces a CSV in
      `~/kyty-bench/<label>`; overlay fps with and without MangoHud match
      within 1 fps; `disarm` leaves the env file identical to before.

## Result

