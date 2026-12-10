# Spec: gta6-larp-settings

> Status: implementing
> Created: 2026-12-08 · Owner: user ("GTA VI patches like larp, adapted to Kyty")

## Context

larp (larpcity/larp, fork iceboerg00/larp-amd @ 6b5c936a56) runs the **Xbox
Series** build of GTA VI on PC. Besides the emulation glue, it exposes the
game's own hidden graphics settings (about 70 fields: shadows, LOD, water,
volumetrics, render scale, frame cap…) and adjusts its memory pools. Goal:
bring the same thing to the **PS5** build on Kyty, using only
the eboot patches Kyty already supports (PS Patch System XML, `bytes`/`mask`),
with no change to Kyty.

## Investigation notes

**What larp does (upstream-claim, `crates/larp-game/src/`)**
- `settings.rs`: the settings block is 0x6F8 bytes. graphics starts at +0x460,
  advancedGraphics at +0x4E0, video at +0x628. Offset, type and values of each
  field. Examples:
  - taa 0x4CC, scalingMode 0x594 (render 1/1…29/30), lodScale 0x524,
    grassLod 0x518;
  - frameRateLimit 0x660, vSync 0x664, resolutionFullscreen 0x654/0x658.
  - Most fields are "untested" in larp itself.
- `hooks.rs`: offsets for one exact Xbox executable (BLAKE3). It hooks
  `frame_settings_mgr_apply`, which copies the block and applies it, and writes
  the fields there. `Capacities` raises the per-console page count of the
  "alias pool" for render targets (Series S 0x1290, X 0x2C60 pages of
  64 KiB). The title breaks when the pool doesn't fit.
- `shaders/replace/*.hlsl`: fixes for Xbox shaders translated to D3D12. They
  don't apply to Kyty, which runs the PS5's GCN shaders natively.

**What the PS5 eboot has (measured, PPSA38500 01.002.001)**
- Same schema: the RAGE parser metadata (field-name hashes, joaat) is in the
  eboot, file 0xabc4e4b–0xabc747f, in the same order and types as larp's
  list. Defaults agree (gamma 15, motionBlurLimit 16).
- Same block size: an object of 0x718 with `memset(obj+0x20, 0, 0x6f8)` at
  `0x1cf5f4d`.
- The community "LOD 50%" patch (`0x4373f47`) swaps `vmovss [rbx+0xce8]`,
  which is base 0x7c4 + lodScale 0x524, matching larp. The neighbours agree
  too: 0xc84 = particleQuality, 0xc88 = reflectionQuality, 0xd3c = field
  0x578. [inferred] The PS5 field offsets equal the Xbox ones (same POD
  struct). So larp's table is the field map.
- So the existing PS5 patches (LOD, Traffic) are already this technique:
  overriding a field's read at the point where the game applies the settings.

**How it maps to Kyty**
- Kyty `gamePatch.cpp`: `Type="bytes"` (fixed address, image at 0x400000) and
  `Type="mask"` (pattern with `??`, survives updates). That covers:
  - (a) replacing a field read with a constant (like "LOD 50%");
  - (b) an `int3` code cave plus a jump in the apply function, writing N
    fields of the block at once (larp's approach).
- Probable link to the earlier assert (scale 1.0 / VO1080): an alloc fails
  when render targets don't fit a pool sized at start. [inferred] It's the
  PS5's alias pool. The PS5 page count isn't located yet.

**Phase 1 (measured, 2026-12-08)**
- `frame_settings_mgr_apply` on PS5 = `0x4373560` (rdi manager, rsi new block, edx flag).
  The copy into the manager is `call 0x4373070` at `0x4373ce0`. Afterwards, the apply itself reads
  `[rbx+0x7c4+off]` and pushes the values into the renderer's globals.
- graphics/advancedGraphics: offsets equal to larp's. The ~60 reads in apply follow the parser's order, with the
  right types:
  - bools read as bytes at 0x4fc, 0x5a0, 0x5a9, 0x5cc;
  - quality enums compared with `cmp $3` (dirShadow, tree, localShadow);
  - lodScale 0x524 as float.
- **video is shifted by -8 on PS5**: the community "40 FPS" swaps `mov eax,[rbx+0xe1c]` (block 0x658)
  for `mov eax,40`, so frameRateLimit = 0x658 on PS5 (larp: 0x660). Don't use larp's video offsets
  without checking.
- Free padding: 0x9369b7d–0x936a400 (zeros at the end of .text, no references). MastaG's XML already uses part of it
  (No clothing, Mandy/Vicky, Ultrawide). Free gaps: 0x936a1f5–0x936a220 and **0x936a26c–0x936a39e** (306 B).
- Reader: `tools/read-gta6-settings.py` (sudo, read-only) finds the block in Kyty's memory and prints the
  91 fields (video at PS5 offsets: larp - 8). With Base (live) on it also prints the game's own value of every field
  an option changes, read from the routine's ORIG table (found in the code by the Base bytes from the patch file). Use it to learn the PS5's real values before choosing what to lower.
- Patches v0.2 (18, all off by default): a shared hook `e9` at 0x4373ce0 → a 62 B routine at 0x936a280 that
  calls the original copy and then walks a table at 0x936a2c0 (36 entries × 6 B: u16 field|0x8000=byte, u32 value;
  0 = empty) writing into `[rbx+0x7c4+field]`. Every patch carries the same hook and routine (identical bytes, so
  order doesn't matter) plus its own table slice; patches that are off leave zeros. Checked: original bytes,
  zeros in 0x936a280–0x936a398, all 18 applied in random order → 36 entries, none lost. Generator:
  `tools/gen.py <text.bin>` + `tools/disp.s`. Values: quality enums = 0 (low), bools = off. Fields with unknown
  defaults (grassLod, lodScale, ssroSampleCount, waterReflectionRes, scalingMode) left out until the reader gives
  the PS5 values.

**Console profile (larp's series-s/series-x analog), measured 2026-12-08**
- larp has no levels of its own for block fields: default = the title's value; the level comes from the console
  profile (`series-s.cmd` for 8–12 GB, `series-x.cmd` for 16 GB+, larpcity/larp docs/setup-and-quickstart.md).
- PS5 eboot: a lazy-initialised global "is Pro" byte at 0xe4e7650 (guard 0xe4e7658), set with `setne` from an
  import (PLT 0x9367550, index 0x106) at e.g. 0x4fbf1f; ~130 readers (`cmpb $1`), and it picks "PS5Pro"/"PS5"
  for the platform name at 0x7356c23.
- Kyty answers every Pro query (KernelIsTrinityMode, KernelIsTrinitySoc, KernelGetOperationMode,
  AgcGetIsTrinityMode) from `--trinity`, which is off for GTA VI (no "[PS5] title Trinity support" line in
  the log). So the game already runs its base-PS5 profile, the series-s analog. No lower console
  profile exists; going below it is what the BC-250 patches do.

## Design

Only the user's XML (`~/.config/KytyPS5-Native/patches/PPSA38500.xml`); no
change to Kyty or `start.sh` in this phase.
1. Locate in the PS5 eboot the settings apply function: the one at
   `0x4373f47`, with rbx = manager and the block at rbx+0x7c4. List every
   read `[rbx+0x7c4+off]` inside it and in the larp-named functions
   (motion_blur, sharpen_taa, display_q, render_ratio_by_mode).
2. Patch type (b): a cave that, at the start of apply, writes chosen values
   into the block. One "BC-250 graphics" patch per profile, so the game
   itself propagates them (listeners, reset).
3. First candidates (GPU-bound at 1600 MHz, memory-bound):
   - volumetricsQuality and volumetricsLightingQuality;
   - directionalShadowQuality and shadowSoftShadows;
   - reflectionQuality and waterReflectionRes;
   - ssroSampleCount;
   - grassLod;
   - scalingMode instead of the raw float.
4. Locate the PS5 alias pool (the page count in the graphics init), as a
   separate patch, to unlock a larger render without the assert.

### Risks

- A wrong field breaks the picture or makes the game assert. Every patch is
  off by default, one per test. Undo = untick it in the menu.
- Updating the game invalidates `bytes` patches. Use `mask` where it fits.
- Code cave: only `int3` padding between functions, checked as unused.

## Tasks

- [x] 1. Disassemble apply (around `0x4373f47`); table field → read in the PS5
- [x] 2. Confirm 5 fields by their reads (taa, scalingMode, frameRateLimit, volumetrics, shadows)
- [x] 3. Write the cave and the "BC-250 graphics: low volumetrics" patch (1 field)
- [x] 4a. All patches written (18, off) + "BC-250: Preset tudo baixo" (all 36 entries in the same slots, off; larp itself leaves every field at the title's value, so "larp default" = nothing on)
- [ ] 4b. User tests one by one; keep the ones that gain fps
- [ ] 5. Locate the alias pool and attempt the render-scale patch without the assert

## Verification

- [x] Patch bytes checked against the original eboot (original bytes at the address)
- [ ] Kyty log: "Game patch: … N on" and no "not found"
- [ ] **Hardware test by user**: GTA VI with each patch on, same place,
      in-game counter (fps, GPU ms) vs off; visible visual change in the
      expected effect.

## Result

