# Spec: gta6-framegen-xefg-fsr4

> Status: testing (user chose A)
> Created: 2026-12-08 · Owner: user ("frame gen with XeSS-FG or FSR 4.1, not FSR 3")

## Context

The user wants frame generation for GTA VI on Kyty using XeSS-FG or FSR 4.1 FG instead of Kyty's FSR 3.
Constraint: stay on pure MastaG Kyty.

## Investigation notes

**Kyty today** [measured in source, MastaG bc250 26ca69be]
- Kyty's FG is native: AMD FidelityFX FSR 3.1 frame interpolation + optical flow (SDK 1.1.4, Vulkan backend). It runs on the
  presenter's own queue (`src/graphics/presentation/window/frameGen.{h,cpp}`). Depth and motion come from the game's
  FSR3 boundary.
- HLX (HelixSR) is an upscaler only. It runs as `helper/hlx_server.exe.so` under Proton (vkd3d, D3D12), and Kyty shares
  textures with it through fds. Backends: 0 FSR 4 (FidelityFX), 1 DLSS Model E. It has no FG and no swapchain.
- README (MastaG): for GTA VI 01.002.001 the best preset on BC-250 is "Helix Performance + FSR 3 frame generation",
  about 30 rendered / 60 displayed FPS (FIFO + VRR, CachyOS). The FG fix captures depth/motion during the game's TAA
  pass. Our 2026-12-06 test (net loss, `framegen_pairing no_image/no_tag`) predates that fix.

**XeSS-FG** [upstream-claim]
- D3D12 only. Intel's matrix: Vulkan = XeSS-SR only; XeSS 3 FG still D3D12 only. The SDK 2.1+ runs on non-Intel GPUs
  with SM 6.4. The toolkit's OptiScaler route already uses XeFG on BC-250 in Proton D3D12 games.
- XeFG is bound to a DXGI swapchain (it presents the frames itself). Kyty presents through its own Vulkan swapchain on
  Linux. Using XeFG would mean moving Kyty's presentation into a Proton/D3D12 process, which is a large Kyty rewrite
  of MastaG's presenter and helper.

**FSR 4.x FG** [upstream-claim]
- FSR SDK 2.4 added Vulkan FG. The ML frame generation (FSR 4 FG) is RDNA 4 only. Older GPUs (RDNA 2/3/3.5 and older)
  get the "analytical" FG fallback, which is the FSR 3.1-class interpolation Kyty already runs.
- FSR 4.1.2 upscaling has an INT8 model for RDNA 2/3. BC-250 (GFX1013, RDNA 1-class) is below that: HLX FSR 4 already
  runs an emulated path there (5.5 ms in Ghost of Yōtei, heavy aliasing in our GTA test).
- So on BC-250, "FSR 4.1 FG" = the same analytical interpolation as today's FSR 3.1 FG, through a newer SDK.

## Design (options; none started)

A. **Recommended: test MastaG's own GTA VI FG profile first.** Helix Performance + FSR 3 FG on the current nightly
   (bc250-nightly-20261208). Toolkit: nothing to build; at most a toolkit preset/env note.
B. **FSR SDK 2.4 Vulkan FG in Kyty** (analytical on BC-250): replace FidelityFX 1.1.4 in `frameGen.cpp`. Gain on BC-250:
   none expected (same algorithm class). It is a Kyty change, so it must go upstream to MastaG.
C. **XeFG**: move presentation into the HLX Proton helper with a D3D12 swapchain + XeFG + XeLL. Very large; Kyty and
   helper rewrite; not pure MastaG; latency and pacing under gamescope unknown. Not recommended.

### Risks

- B/C touch MastaG's code (against the "100% MastaG" rule) and would only ship as an upstream proposal.
- C: XeFG on GFX1013 through vkd3d is proven only for PC D3D12 games (OptiScaler), not for an image-sharing helper.

## Tasks

- [x] 1. User chose A (2026-12-08)
- [ ] 2. (A) Set up 2026-12-08 as MastaG's tested profile: menu KYTY_UPSCALER=hlx_fsr4 + KYTY_FRAMEGEN=fsr3, preset
      performance (title default → render preset patch 1920x1080), vblank 60, XML '40 FPS' and '1080p' off (the latter
      writes the same address as the render preset patch). Backup: ~/.config/KytyPS5-Native/backup-before-fg-test/.
      User tests Helix Performance + FG in GTA VI with the BC-250 live settings; compare rendered/displayed FPS
- [ ] 3. (B/C) Only if chosen: separate spec with the upstream plan for MastaG

## Verification

- [ ] **Hardware test by user** (A): Kyty menu → Upscaler Helix, preset Performance, frame generation on; in the
      world, rendered vs displayed FPS and frame pacing; log has no `framegen_pairing no_image`.

## Result

