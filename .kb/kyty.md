# KytyPS5-Native — watch / prerequisites

PS5 games running GPU-natively on gfx1013 (superkeka/KytyPS5-Native, packaged
nightly by MastaG since Oct-29). Upstream-tested on BC-250: ASTRO BOT via
Steam shortcut in Gaming Mode, HDR, DualSense motion/haptics/speaker.

## Requirements (from upstream)
- Kernel patches `0023`–`0027` — vendored in this toolkit (inert at
  defaults): `bc250_gfx_queues` (2nd gfx ring), `bc250_gfx_eop_events`
  (EOP→KFD events + private ioctl), `bc250_mtype_rw` (C_SHARED semantics).
- Cmdline: `ttm.pages_limit=3670016 amdgpu.sched_policy=2
  amdgpu.vm_update_mode=0 amdgpu.cwsr_enable=0` + 512MB VRAM (our
  RAM-split covers it).
- Root helper service `kyty-lodhw`.
- Runtime artifact — no pacman repo on SteamOS; installer TBD.

## Status
Kernel prerequisites shipped (Nov-8 sync). No SteamOS installer yet —
large feature, needs artifact packaging + service + user testing.

## Install path — Nov-12 (SUPERSEDED Dec-05 by MastaG build, see spec kyty-mastag)
Main menu 6 → Emulators → option 1. Uses dmorazasanchez beta AppImage
(`--prepare-system` on SteamOS writes only /etc+/var: modprobe.d conf,
grub.d ttm.pages_limit drop-in, kyty-lodhw service; --dry-run/--status/
--revert, never overwrites user-set values — CONFLICT marker instead).
AppImage lives at ~/Applications/kytyps5-beta/. Saves at
~/.local/share/KytyPS5-Beta (kept on revert).

## MastaG Dec-05 research (upstream state, not ported)
- MastaG now has his OWN fork: github.com/MastaG/KytyPS5-Native branch `bc250`
  (beta fork + superkeka dev merged + asset-streaming read path). Publishes
  `bc250-nightly-*` AppImage releases (`releases/latest`,
  `KytyPS5-Native-x86_64.AppImage` + `.sha256`). dmorazasanchez beta still
  alive (beta12 + v0.1.0, Dec 3) — our installer uses `releases?per_page=1`.
- MastaG AppImage CLI: `--doctor` (read-only checks), `--install-helper`
  (kyty-lodhw → /var/lib/kyty-lodhw on SteamOS, user→`render` group, zswap
  shrinker off via /etc/tmpfiles.d/kytyps5-zswap.conf), `--remove-helper`,
  `--add-shortcuts <dir> [--prune]` (Steam shortcuts + artwork + collection),
  `--setup-helix-dlss`, `--kyl4conv`. It does NOT set kernel cmdline —
  toolkit must (ttm.pages_limit=3670016, sched_policy=2 vm_update_mode=0
  cwsr_enable=0). Our ram-split sets 3145728 (12 GiB) — Kyty wants 14 GiB.
- Per-game env: ~/.config/KytyPS5-Native/env/<title id>. Steam Input OFF.
- Kernel 0032–0038 (MastaG) are Kyty streaming perf, all opt-in/auto-detected
  via sysfs markers (bc250_va_defer_tlb_flush, bc250_prt_remainder,
  bc250_vm_flush). Kyty runs without them. Dry-run vs pristine Valve
  7.3.1-valve3: 0034/0037/0039/0029/0011/0021 apply clean; 0030–0033,
  0035, 0036, 0038 FAIL — Valve already carries a different
  amdgpu_vm_update_ctx variant (53 refs), so they need a real port.
- DualSense haptics through bc250-dual-audio needs upstream v0.17
  (we track v0.15).

## Install path — Dec-05 (MastaG bc250 nightly, pending hardware test)
Menu 6 → 1 install / 2 Sync PS5 games to Steam / 3 status (--doctor) / 4 revert.
AppImage at ~/Applications/kytyps5-native/; cmdline edited in /etc/default/grub
(prev ttm saved in /var/lib/bc250/kyty-cmdline.prev); helper via upstream
--install-helper. Games in ~/Games/PS5. Running on 7.2.7.

## Kernel VM patches ported to 7.2.7 — Dec-06 (spec kyty-vm-patches)
MastaG 0032–0038 + 0040 vendored as bc250-audio-fix/0010–0017, applied in the
GFX1013 set only when BASE=7.2.7. Base for the port = pristine 7.2.7 +
toolkit 0001–0009 (0036/0038 need 0003's flush_gpu_tlb_internal). Valve's own
update_ctx: update_range(ctx, immediate, unlocked, flush_tlb, allow_override,
start, last, flags, offset, vram_base, res, pages_addr, fence); ctx has
adev/vm/exec/sync. Compile-checked; hardware test pending. GTA VI also hit a
global OOM (~12 GB GTT) — not addressed by these.
- Dec-06 hw test #1: build.sh gate was `7.2.7)` but BASE=`7.2.7-valve2` →
  ports silently skipped (fixed to `7.2.7|7.2.7-*`).
- kytyps5-run.sh re-execs via `systemd-run --user` passing only HOME/DISPLAY:
  env vars in Steam launch options (e.g. RADV_DIRECTMESH=1) are LOST. Use
  ~/.config/KytyPS5-Native/env/<title id> (NAME=VALUE lines). Extra args go
  after the game path: `--console-language=17` (PT-BR), `--keep-steam`.
- GTA VI title-defaults already set KYTY_NATIVE_GPU_VA_BATCH=1 and
  STREAM_LIVE_FLUSH=2 (need the ported kernel markers); KYTY_DIRECT_MEMORY_MB
  =12800. Kyty watchdog kills title on gfx job >1500 ms
  (KYTY_NATIVE_GPU_WATCH_GFX_MS) → exit 70. Game renders 1440p by default;
  patch XML offers "1080p"/"720p" (enable via in-game menu or
  ~/.config/KytyPS5-Native/patches/PPSA38500.xml.enabled).
- Dec-06 hw test #2 (ports loaded): GTA VI 30 min in gamescope, no stall.
- HLX (Helix FSR4/DLSS upscaler) failed: kytyps5-run.sh hlx_setup() only
  finds Proton at /usr/share/steam/compatibilitytools.d/proton-cachyos-native-
  bc250/files or ~/.../steamapps/common/Proton 11.0/files; toolkit installs it
  in ~/.local/share/Steam/compatibilitytools.d/ → no HLX, hlx_spawn status 2.
  Fix: env file KYTY_HLX_PROTON=<that>/files (absolute path, no ~). HLX
  prefix: ~/.local/share/KytyPS5-Native/hlx/wine-prefix. DLSS models need
  `AppImage --setup-helix-dlss` (downloads NVIDIA DLL; user-run).
- Dec-06 toolkit delivery (spec kyty-hlx-env, uncommitted): sync/install write
  per-game env defaults (RADV_DIRECTMESH=1, KYTY_HLX_PROTON) only when key
  absent; kyty_user_copy chmods the DLSS setup script in the user copy;
  Emulators → 9 runs the DLSS setup.
- Dec-06 local Kyty build (~/src/KytyPS5-Native, branch bc250 ff208a4 + local
  commit bf238db): KYTY_UPSCALE_OUTPUT any 720-2158 (upstream: 1440/1800 only);
  run script auto = `xwininfo -root` height of the game Xwayland (gamescope
  output; DP-1 connector says 4K, gamescope runs 1440); with HLX <4K it
  generates the GTA render-scale patch (21 bytes at RVA 0x62eadc0, cc padding)
  = output / preset ratio. Build: podman `kyty-build` (ubuntu:24.04, needs
  libstdc++-14-dev — gcc13 headers fail nativeShadow.cpp), target
  kyty_emulator, -DKYTY_NATIVE_UPSCALER=ON -DKYTY_BUILD_LAUNCHER=OFF
  -DKYTY_BUILD_ORIGIN=Fork. Install: ~/src/KytyPS5-Native/toolkit-install.sh
  [--revert]; an AppImage update overwrites it. GT7 CUSA24767 = PS4 → Kyty
  "Not implemented (!is_shared && !is_next_gen)" (not SMB).

## Output resolution chain (2026-12-06, local build 2c71c0f)
- Upstream run script forced the game Xwayland (#1) to the connector's native mode (first line of
  /sys/class/drm/*/modes = 3840x2160), ignoring gamescope's mode (2560x1440 chosen in Steam). Fixed locally:
  SCREEN = size of Steam's Xwayland :0 if the connector lists it, else native; HLX output = SCREEN height.
- GTA VI (PPSA38500) does NOT import VideoOutAllowOutputResolutionWqhdDetection (w7Ipp9Xl7hg) → the game
  only composes FHD or 4K. Its TAA never upscales (960→960); the final composite does (→ reported output).
  So TAA mode = 960 → 4K composite → display. KYTY_VIDEO_OUT_RESOLUTION=1080 would make it compose at 1080
  (untested; render-scale patch semantics vs 1080 output unknown).
- HLX: generator writes render-presets/<title>-<rh>p-from-<oh>p.json (oh=1440, quality → 960p).
- Perf levers: governor capped at 1600 MHz (toolkit profiles up to 2350); CPU/GPU are already "passthrough"
  (native x86 Zen2 guest code, PM4 via KFD queues, guest memory KFD-resident). VRAM carveout 512M, all in GTT
  (same GDDR6; hypothesis: bigger carveout = 2M GPU pages, less TLB pressure — unmeasured).
- User test 2026-12-06: display-relative output works (960p -> 1440p). TAA and HLX DLSS good (DLSS cleanest);
  HLX FSR4 heavy aliasing on GFX1013. Frame gen = net loss: log shows 22.7 real + 22.7 generated/s (real fps
  drops from ~38), framegen_pairing no_image/no_tag on every flip (no game motion data) → keep FG off on BC-250.
- GPU 1850 MHz profile: restarting the governor with it hard-crashed the box once; +~1 fps only, loud fans →
  user back on 1600 (profile 3). GPU clock is not a worthwhile lever for GTA VI here.
- Efficiency research 2026-12-06: ACBs already on KFD compute queues in primary mode (the "on the gfx ring"
  startup line is printed before ACB_RINGS default kicks in). Game GPU work bypasses Mesa (PM4) → Mesa patches
  only affect presentation/HLX. Only untried no-quality lever: amdgpu.bc250_huge_fault=1 (patch 0015, runtime,
  off by default; MastaG: 0.3-0.8 ms/frame). Upstream bc250 had only 3 non-perf commits after ff208a4.
- 2026-12-07: after update to 24d6074 (+custom) and ksoftirqd FIFO 99: 2x GTA VI exit 70 "gfx stall"
  (06:24 ~6 min, 06:32 ~35 s, 2nd needed amdgpu gfx ring reset). Signature = upstream issue #11 (ring slot 0
  waits on 0x1055c00200/0x2e0 func 3, held value off by one; fault 0x0). #11 closed by reporter without a fix
  commit; #13/#14 similar, open. Known intermittent since df38e7d (45 s–39 min). Both crashes on HLX FSR4.
  composite_route_waits (render 1706x960 vs preset 1664x936) appears only 3x/session, also in good sessions.

## GTA VI is CPU-bound, not GPU-bound (2026-12-07 research)
- superkeka/KytyPS5-Native#55 (40 CU, 8c @3.49 GHz): game HUD CPU 23-41 ms vs GPU 10-20 ms; fps follows CPU.
  perf: guest code 84.6%, job pool IPC 0.30, 40% LLC miss (GDDR6 latency); Kyty 12% (Pm4Translate 2.1%,
  Acm conv 2.1%, mp3/opus 1.5%). GPU cuts (BVH, GI, shadows, volumetrics) = noise. FRAMES_AHEAD=2 +4%.
  Matches ours: 1440p->960p (2.25x fewer px) only +23% fps.
- Our CPU: SMU OC 3500 MHz scale -22 active (perf: 3.46 GHz effective); toolkit has 3850/4000 profiles.
- Pro mode (--trinity, PSSR via libScePsml_mfsr2) only wired in the Vulkan host renderer, not native → no.
- CPU-side game patches (ViralDoom experimental, 01.002.001): "LOD Scale 50/75%", "Reduced Moving Traffic
  (75%)" (mask), HSgod "Draw distance 75/80%"; "In-game FPS counter (CPU and GPU in ms)"; "1440p Output" +
  TAA2U profiles (TAA upscaling). Kyty gamePatch supports bytes+mask. Untested on BC-250.
- Kyty CPU knobs: KYTY_ACM_ASYNC=1 (reverb on own thread like PS5 DSP), KYTY_ACM_BYPASS=1 (silent reverb).
- 2026-12-07 CPU pack installed in user's patches/PPSA38500.xml (verified vs exe via SELF map: LOD site va
  0x3f73f47 orig matches; traffic mask unique; FPS counter orig matches): "CPU: contador FPS/CPU/GPU",
  "CPU: LOD 75%/50%/80%", "CPU: Traffic 75%"; enabled contador+LOD75+Traffic75; env KYTY_ACM_ASYNC=1.
  Backup: ~/.config/KytyPS5-Native/backup-PPSA38500-cpu-pack/. Awaiting user result.
- 2026-12-07 sampler (3.5 min gameplay, 1080p render + 60 FPS patch, CPU pack on): GPU 1600 MHz most of
  the time, busy 100%, 93 W median (134 max), 61 °C; kyty process ~980% CPU spread over ~10 threads at
  55-66% each (no saturated thread); iowait 12% median, NVMe 35 MB/s; swap 2.4 GB used.
  => GPU really busy, but 1850 MHz gave +1 fps → memory-bound (GDDR6 shared CPU+GPU), not ALU-bound.
  CPU pack (LOD/traffic): no fps change, ~1 GB less RAM.
- Lead: KYTY_NATIVE_GPU_GARLIC=1 (ff208a4, experimental, off by default): GPU-only direct memory
  (types KYTY_NATIVE_GPU_GARLIC_TYPES, default 11) mapped USWC → GPU skips CPU-cache snooping.
  All logged GTA maps are type 12 (coherent C_RW_S, 4.4 GB); other types not logged. Enabled in env for test.
- Also seen: kyl4conv tool + KYL4 (.lz4.zar) archives (lz4 instead of zstd → cheaper CPU decompression).
- GARLIC=1 result: GTA does use type 11 (>4 GB went write-combined, no snoop), but the game aborted while
  loading (exit 65, guest deliberate null write at eboot+0x847c55a = its watchdog/assert) after 2 min with
  GPU idle → CPU reads of type-11 memory through WC are too slow / not GPU-only for GTA. Reverted.
- 2026-12-07 output pack (off by default): "Saida 1080p"/"Saida 1440p" (ViralDoom Output patches, va
  0x3f73db4/dc9/dd7 replace loads of [rbx+0xe10/0xe14] with fixed W/H; verified vs exe) + "Render 1080p/960p
  (saida 1440p)", "Render 1080p (saida 1080p)" (scale = rh/out_h at 0x066eadc0). Render scale is a fraction of
  the OUTPUT, so the old 1080p/960p/720p patches assume 4K output. HLX run-script generator assumes 4K output
  too → use game TAA with Saida patches. Backup: ~/.config/KytyPS5-Native/backup-PPSA38500-output-pack/.
- "Saida 1080p" (output-buffer patch) + render scale 1.0: game fatal assert (int 0x41) 7 s after start,
  stack holds 0xf00 x 0x880 (its VideoOut buffers still 4K because Kyty reports a 4K TV). Output patch is
  inconsistent with 4K VideoOut. Next: KYTY_VIDEO_OUT_RESOLUTION=1080 (game's own FHD path) + scale 1.0.
- Render scale 1.0 (with or without the output patch, with VO 1080) → same fatal assert eboot+0x1bc8194 at
  start. Scale 1.0 is the culprit (render targets at full output size). Next: VO 1080 alone (default 0.667).

### GTA VI: TV 1080p (VO1080) + render scale — dead end (2026-12-07)
- `KYTY_VIDEO_OUT_RESOLUTION=1080` alone: stable (exit 0), GPU still 100% busy at 1600 MHz, ~97 W. Render = 0.667×1080 ≈ 720p.
- VO1080 + scale 0.889 (960p) asserts the same as scale 1.0: int 0x41 at eboot+0x1bcdc34, ~8 s in.
  The code right before it is a virtual alloc call (`call [rax+0x30]`, size 0x105a000, align 0x1000) followed by the assert, so a render-target pool allocation fails.
- Inference: the game sizes its render-target pool from VideoOut × default scale (0.667). Any scale above that overflows the pool.
  At 4K VO the ceiling is 1440p, at 1080 VO it is ~720p. So VO1080 can't give a ≥960p render without patching the pool size (deep RE, not done).
- Reverted. The next test is `KYTY_NATIVE_GPU_FRAMES_AHEAD=2` with the "960p" patch (0.444 of 4K).

### GTA VI: larp settings block applies to the PS5 build (2026-12-08)
- Source: larp (Xbox Series GTA VI on PC), iceboerg00/larp-amd @ 6b5c936a56.
  - `crates/larp-game/src/settings.rs` maps the title's 0x6F8-byte settings block: about 70 graphics fields with offsets and types.
  - `hooks.rs` has the Xbox offsets: the settings manager and the alias pool (`Capacities`).
- PS5 eboot (01.002.001) has the same schema: the RAGE parser member hashes (joaat, camelCase) are at file 0xabc4e4b–0xabc747f, in larp's order and types.
- The block is the same size: `memset(obj+0x20, 0, 0x6f8)` at patch address 0x1cf5f4d.
- The community LOD patch at 0x4373f47 reads `[rbx+0xce8]` = 0x7c4 + lodScale 0x524. So the PS5 block sits at manager+0x7c4 there, with larp's field offsets.
- Kyty patch types: `bytes` (fixed address, image 0x400000) and `mask` (pattern with ??).
  Two patch styles: override a read (like LOD 50%), or an int3 code cave in apply writing many fields.
- larp's shader replacements (HLSL, D3D12) don't port: Kyty runs the PS5 GCN shaders natively.
- Plan: `.devin/specs/gta6-larp-settings/spec.md`.
- Phase 1 (2026-12-08):
  - PS5 apply = 0x4373560. The block copy is `call 0x4373070` at 0x4373ce0, and the block sits at manager+0x7c4.
  - graphics/advanced offsets match larp. The video part is -8 (frameRateLimit at 0x658, per the community 40 FPS patch at 0x4373e51).
  - The free code area 0x936a26c–0x936a39e is not used by MastaG's XML (his other caves sit in 0x9369b80–0x936a3f6).
  - Patch "BC-250: Volumetricos baixo" uses the cave at 0x936a280.
  - Reader: `.devin/specs/gta6-larp-settings/tools/read-gta6-settings.py`.

## GTA VI settings patches (2026-12-08)
18 "BC-250: *" patches in ~/.config/KytyPS5-Native/patches/PPSA38500.xml, all off: shared hook 0x4373ce0 + routine 0x936a280 + table 0x936a2c0. Details in .devin/specs/gta6-larp-settings/spec.md. XML is now edited, so MastaG updates no longer auto-copy.

## GTA VI PS5 settings defaults (2026-12-08)
See .devin/specs/gta6-live-settings/spec.md "PS5 defaults". Key: PS5 quality enums go to 4 (volumetrics, water); lodScale/grassLod/texLod 1; smallCull 1; HD vehicles 1; tex upgrades 5.

## Sleep (S3) with a game running — not viable (found 2026-12-10)
The CPU TSC restarts from 0 on every S3 on the BC-250 (TSC ~285 s vs MONOTONIC 874 s after a
wake). Kyty hands the guest the raw TSC (locked 32:1 to the GPU clock, which also resets), so
after a wake the title sees time jump back by minutes; its watchdog then self-kills (guest
writes [0] after a fatal-handler call, exit=65) ~30 s later. lodhw's resume re-apply of the
PS5 registers works but cannot help: the fix would need an offset on every guest RDTSC AND on
the shader-side s_memrealtime, which cannot be offset. The in-game Sleep menu item was dropped.

## Building Kyty (fork) — ALWAYS the `kyty-build` container (user rule, 2026-12-10)
- Every Kyty build runs in the existing podman container **`kyty-build`** (Ubuntu 24.04,
  `~/src` mounted at `/src`; clang 18, Qt 6.10.3 in `/opt/Qt`, wine64-tools for the HLX
  helper). Never create another container, and never build on GitHub.
- **Before every fork build, merge MastaG's latest `bc250` into `bc250-toolkit`** (user rule,
  2026-12-10): `toolkit-release.sh build` does it first (`sync`: fetch, merge, push the fork;
  a conflict stops the build).
- Script: `~/src/KytyPS5-Native/toolkit-release.sh` (in the fork, branch `bc250-toolkit`):
  `all` (sync + build + hlx + appimage) → `test-install` (into `~/Applications/kytyps5-native`, the
  previous AppImage is backed up) → the user tests on the board → `publish` (gh release
  `bc250-toolkit-<date>-<sha>` on rpf16rj/KytyPS5-Native with RELEASE-NOTES-toolkit.md;
  refuses -dirty builds and unpushed commits). Output: `_Build-release/`.
- The fork's `.github/workflows/build.yml` is MastaG's original: it runs nothing for
  `bc250-toolkit`, so pushing there never builds on GitHub. Do not re-add fork CI.
- The toolkit's "install from the fork" downloads that release's
  `KytyPS5-Native-x86_64.AppImage` (+ `.sha256`) from releases/latest.
