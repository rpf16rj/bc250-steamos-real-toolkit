# Spec: gta6-live-settings

> Status: testing (user)
> Created: 2026-12-08 · Owner: user ("toggle the BC-250 patches live, restart without closing, port more larp options: memory, textures, view distance")

## Context

The 17 "BC-250:" settings patches (spec `gta6-larp-settings`) only take effect after restarting the game. The user tested
them: all useful except "Iluminacao global baixo" (artefacts; removed 2026-12-08). Goals: (1) turn them on and off with
the game running, (2) apply without closing Kyty, (3) add larp's distance/texture/memory options. Constraint: stay on
pure MastaG Kyty, so everything is done in the patch XML.

## Investigation notes

**Kyty (MastaG bc250 26ca69be)** [measured in source]
- Live toggle exists (`gamePatch.cpp` `PublishCheats`/`ToggleCheat`): only for a patch with **one Line that changes
  exactly one byte**. It flips that byte atomically and saves `.enabled`. Anything else: "Restart the game".
- XML lines must be inside the module (no extra pages for XML). The game's code segment is mapped **host RWX**
  (`SetProgramMemoryProtection` → ExecuteReadWrite), so a code cave can also hold mutable state.
- No "restart game" in the menu: only "Exit game". Kyty has an execvpe relaunch path (`loadExec.cpp`, for the
  game's own LoadExec), but using it for a menu entry would be a Kyty change.

**PS5 settings manager** [measured in eboot 01.002.001]
- apply = 0x4373560 (current block at mgr+0x7c4).
- `set` path (0x7377280…): compares with the current block (`0x7371e00`, the restart list).
  - Restart field changed: copies to mgr+0x1548, sets mgr+0x22f3 = 1 and the global 0xe7bdd40 = 1 (request the
    game's frame reset). 0x7377930 then applies it at the reset.
  - Otherwise: copies to the pending block mgr+0xea8 and sets mgr+0x22f0 = 1. The per-frame update commits it
    through apply.
- So the game itself can apply new settings while running, including "Reset" fields (shadows, reflections, SSS…),
  through its own frame reset. That is larp's live route. No process restart needed.

**More larp options** (larp `settings.rs`, all block fields, same table mechanism):
- view distance: lodScale 0x524, grassLod 0x518, vehicleLodBias 0x5d4, smallCullThreshold 0x55c, imposterQuality,
  vehicleHdCount 0x5dc;
- texture distance: texLodScale global 0x528, materials 0x52c–0x534, buildings 0x538, objects 0x53c, HD 0x540–0x544,
  distant 0x548–0x558;
- texture memory: textureStreamingQuality 0x564, maxTexUpgradesPerFrame 0x560, texture caps
  (ped 0x57c/0x580, vehicle 0x5d8, weapon 0x610), decorationResolutionShift 0x504, hairGpuMemoryBudget 0x51c.
- Not block fields (globals, need locating on PS5): larp `stream_budget` = `g_mem_stream_pool_budget` and
  `xmem_set_stream_budgets` category budgets; `TextureDetail` = mip drop in the streamer request
  (`tex_mip_request_eligible_q`). Default values on PS5 unknown → read them with `read-gta6-settings.py` first.

## Design

All in `~/.config/KytyPS5-Native/patches/PPSA38500.xml` + generator `gta6-larp-settings/tools/gen.py`.

1. **"BC-250: Base (live)"**, multi-line, turned on once and restarted once:
   - Hook in apply (as now). When it runs, it saves the manager pointer, and the original value of each field from
     the incoming block, into a cave state area. Then it writes the overrides whose flag is on.
   - A second hook in a per-frame spot (the manager's update): compares the flag bytes with the last applied
     snapshot. If they changed, it builds a block = current + originals for flags turned off + overrides for flags
     turned on, then calls the game's own `set`. The game decides between pending (now) and frame reset (Reset
     fields).
2. **Each option = 1 Line, 1 byte** (its flag in a flags array in the cave), so Kyty's menu toggles it live.
   - Multi-value options become one patch per choice (e.g. "LOD distancia 0.5", "LOD distancia 0.75"); the last one on
     wins.
   - The preset = one byte that turns all "low" flags on.
3. Table entries carry their values (f32/i32/byte), so distance and texture choices fit. Cave: the free gaps
   0x936a1f5–0x936a220 and 0x936a26c–0x936a39e are too small. Look for a larger unused zero/int3 run in .text, or
   reuse the area of an unused MastaG patch only if it's free.
4. Memory budget (stream pool) and texture-drop: phase 2. First locate the globals in the PS5 eboot (larp's names);
   then same flag mechanism.
5. "Restart without closing":
   - Covered by (1): the game's own frame reset applies Reset fields live.
   - A real Kyty "Restart game" menu entry would be a small upstream request to MastaG (reusing the LoadExec execvpe
     path). It won't be patched locally: pure MastaG.

### Risks

- Calling `set` from the wrong thread or point: crash or hang. Mitigation: call it from inside the manager's own
  update (the same thread the game uses), and only when the flags changed.
- Wrong original restore: a field stays low after turning it off. Mitigation: save originals only from apply calls
  that were not triggered by us (a reentry flag).
- Settings saved to the game's save file with our values (unknown if PS5 GTA VI persists graphics). Mitigation: check
  after the test, then turn all off and restart.
- Undo: untick "BC-250: Base (live)" + restart; or `cp` MastaG's XML back.

## Tasks

- [x] 1. PS5: set = 0x73771c0(mgr, obj), update = 0x1b519b0, needs_update = 0x7376b90 (per frame; `mov ecx,[rdi+0x800]`);
      settings object = mgr+0x808 (= block+0x44), size 0x6a0; pending 0xea8/0x22f0, restart-pending 0x1548/0x22f3
- [x] 2. Cave: 0x936a600–0x936b101 (v0.4), zero padding after the code segment's file end (0x936a5b8), inside its RWX mapping
      (memsz aligned to 0x4000 → 0x936c000); not used by MastaG's XML nor Kyty
- [x] 3. `gta6-larp-settings/tools/live.s` + `gen.py` (v0.3): Base (live) + preset + 17 options (GI removed), each option 1 Line
      / 1 byte at FLAGS 0x936aec0+n. Native harness `tools/live-harness.c` (code at the real addresses, stubs for
      copy/set): boot apply, no-change, off → original restored, preset on/off incl. bool fields, pending skip — all OK
- [x] 4. 17 distance/texture/memory choices added (not in the preset): LOD 0.75/0.5, grass 0.5/0.25, small cull 1/2,
      HD vehicles 2/1, texture distance 0.75/0.5, streaming low, tex upgrades 20/5, model texture caps low, decoration
      shift 1/2, hair memory low. Values from larp's choice lists; PS5 defaults still unread.
      Routine v0.4: data moved (TABLE 0x936aa00, FLAGS 0x936b0c0) for code room; originals kept only when the incoming
      value matches no choice of that field (`isov`); live build in two passes (restore all originals, then write the
      options that are on). This fixed a bug found in the harness: an off choice restored the original over an on choice.
      The harness covers choice switch, all-off restore and both-on (the lower one in the list wins).
- [x] 5. Phase 2 (2026-12-08): larp's `stream_budget` and "Texture detail" are larp-layer features (larp-gpu
      `cardmem.rs`/`pager.rs`: the PC card's VRAM budget and coarser mips asked by larp's own D3D12 path), not title
      logic. larp itself notes that stepping the title's stream budget down while the world runs made it retry refused
      loads tens of thousands of times a frame. On Kyty the PS5 game's memory is its fixed console pools, so no budget
      patch. The title-side equivalent added instead: manualMipBias (0x620, PS5 0) +0.5 / +1 as live options. The
      texture memory options already in place (streaming quality, model caps, decoration shift, hair budget, upgrades)
      cover the rest.
- [ ] 6. Optional: open a feature request with MastaG for a "Restart game" menu entry

## Verification

- [x] Original bytes checked (hooks e88bf3ffff / 8b8f00080000, cave zero); no overlap with MastaG lines; rest of XML = MastaG
- [ ] Kyty menu shows the options as live (no "restart" message)
- [ ] **Hardware test by user**: in the world, toggle "Volumetricos baixo" and "Sombras locais baixo" in Kyty's menu →
      fog/shadows change within a second or so, fps/GPU ms change; toggle off → back to the original; no crash

## Result


## PS5 defaults (measured 2026-12-08, reader + Base ORIG table, base PS5 profile, 40 FPS / 1080p patches)

- quality: volumetrics 4, volumetricsLighting 1, water 4 (PS5 enums go to 4, larp lists 0–3), dirShadow 2, localShadow 2,
  softShadows 2, alphaShadow 1, grassShadows 1, particleShadows 1, mirror 2, waterLighting 2, waterSim 2, waveSim 2,
  lighting 1, particle 1, SSS 1, tree 1, imposter 1, tessellation 2, POM 1, decal 2, fur 1, hairSim 2, texture 2,
  rtDynamicShadows 1, bvh 2, GI 1, alphaTransmission 2, deepsurface 2, ssro 2, timecycle 1, taa 2, sharpen 1
- distance/texture: lodScale 1, grassLod 1, texLodScale global 1 (mat high 0.25, med 0.5, low/buildings/objects/HD 1,
  lod 2, slod 4/8/16/32), smallCull 1, vehicleHdCount 1, maxTexUpgrades 5, textureStreaming 1, texture caps
  ped 3 / prop 3 / vehicle 3 / weapon 1, decorationShift 0, hairGpuBudget 2, waterReflection 512x256
- video (PS5 offsets): 3840x2160 at 0x64c/0x650, frameRateLimit 30 (0x658), syncInterval 2 (0x65c): inferred offsets
  confirmed by plausible values.
- Manager blocks confirmed: current = manager+0x7c4, pending +0xe64, restart-pending +0x1504 (0x6a0 apart).
- v0.5 options: choices that matched or raised the PS5 value were replaced: small cull 2/4, HD vehicles 0, tex upgrades
  2/1. Added: water reflection 256x128, AO samples 1, alpha transmission low, deepsurface low.
