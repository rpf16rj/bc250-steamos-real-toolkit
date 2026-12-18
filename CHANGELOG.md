# Changelog

All notable changes to the BC-250 SteamOS Real Toolkit are documented here.
Versions follow [Semantic Versioning](https://semver.org/) (`MAJOR.MINOR.PATCH`)
starting at `v1.0.0`. Changes before that are kept below as dated history from
before the toolkit adopted numbered releases.

🇧🇷 Prefere português? Leia o [CHANGELOG.pt-br.md](./CHANGELOG.pt-br.md).

## v1.17.0 — 2026-12-18

**Smoother GTA VI on VRR TVs, Dolby Digital outputs for any speaker setup, and a CH7218 fix.**

### What changes for you

- **GTA VI no longer stutters or seems to jump back above 40 fps.** With a VRR TV or monitor the
  game now follows its refresh rate instead of a fixed 60 Hz, and the picture no longer shows a
  frame that is still being drawn. Update KytyPS5-Native from the toolkit's menu.
- **Two new sound outputs for HDMI Dolby Digital**: "Dolby Digital 5.1" and "Dolby 5.1 Virtual
  (For 2.1 Systems)". The second one is for two speakers and a sub: voices from the center go to
  both speakers, and sounds from behind are spread wider than the speakers, like a soundbar. Pick
  either one in Steam's or KDE's sound settings; they are always listed.
- **Sound in Game Mode stays on the TV/receiver.** A DualSense or DS5 Bridge on USB no longer
  steals the sound, and entering Game Mode no longer drops Dolby Digital back to plain stereo.
- **CH7218 adapter (DP → HDMI 2.1 with DSC):** the blocks of noise after some reboots are fixed.
- **BC-250 Sleep** updated to superkeka's v1.2.4.

To get the sound changes, re-run the **HDMI AC-3 Surround** install. For the CH7218 fix, reinstall
the **Combined Fix with DSC** and reboot.

### Technical details

- **Kyty: frames follow VRR, and GTA VI no longer jumps back** (Kyty build of 2026-12-18). The
  toolkit's Kyty was built without direct present (xcb-dri3/xcb-present were missing from the build
  container), so it never saw gamescope's VRR and kept a fixed 60 Hz cadence: between 40 and 60 fps
  frames alternated 16 and 33 ms. It now follows VRR. GTA VI (PPSA38500) also shows its frames
  through a copy again instead of the new direct imports (default since the last MastaG merge),
  which could show a frame being redrawn and made the picture seem to go back.

- **HDMI audio stays the default in Game Mode** (HDMI AC-3 Surround): a DS5 Bridge or a DualSense on
  USB brings its own USB sound card, which could become the default output in Game Mode, so Steam's
  sounds went to the controller. The AC-3 output now always wins unless you pick another output by
  hand. Re-run the AC-3 install to get it.

- **Dolby Digital 5.1 and 5.1 Virtual outputs** (HDMI AC-3 Surround): two outputs listed like
  devices in Steam's and KDE's audio settings, both on the same Dolby Digital stream: "Dolby Digital
  5.1", and "Dolby 5.1 Virtual (For 2.1 Systems)" for two speakers and a sub, which puts the center
  on both speakers and widens the surround channels past them (crosstalk cancellation, as on a
  soundbar). They never disappear: picking one while the HDMI card is on stereo PCM switches it
  back to Dolby Digital. Re-run the AC-3 install to get them.
- **HDMI AC-3 Surround stays on Dolby Digital in Game Mode**: entering Game Mode could drop the
  HDMI card to stereo PCM (the card re-picks its profile when the screen re-initializes, and
  stereo ranked higher). AC-3 now ranks first.

- **BC-250 Sleep v1.2.4** (Extras → S): pinned to superkeka's v1.2.4 (checksum-verified). The
  sleep scripts are unchanged from v1.2.3; the Decky plugin package now names its repository.

- **CH7218 DSC noise fix** (Combined Fix with DSC, kernel 7.2.7): amdgpu patch 0029 ports
  linux-cachyos-bc250 0046 (#40). After some warm reboots a CH7218 DP→HDMI 2.1 adapter shows
  blocks of noise because its DSC decoder keeps an error. 2 s after each mode change that turns
  DSC on, the driver reads the adapter's DSC status; an error is cleared and read again, and only
  one that comes back forces a re-detect (same one as the relink, with its cooldown).
  `amdgpu.cs_dsc_check_ms=0` turns it off.

## v1.16.0 — 2026-12-17

**Faster, steadier GTA VI on KytyPS5-Native, and safer overclocking.**

### What changes for you

- **GTA VI runs better.** On a BC-250, the performance presets reached ~40 fps on average with
  the new "window map", and the current Kyty build sits around 32 fps with far fewer stutters.
  To get it, reinstall the **Combined Fix** (or GFX1013 Fix) from the toolkit, install the
  **Game Tune** (Extras → T) and reboot.
- **Fewer "exit 70" crashes in Kyty.** The Game Tune now allows the memory Kyty needs to lock
  for the GPU and keeps the system from moving that memory mid-game.
- **Game Tune works for every game.** It used to be Kyty-only. Now, whenever a game starts from
  Steam, the CPU switches to performance mode and memory is tuned for gaming; everything goes
  back to normal when you close the game.
- **Safer GPU overclocking.** Applying an overclock no longer runs the new clock on the old,
  lower voltage for a moment. The same goes for the overclock that is re-applied after sleep.
- **Several video-driver stability fixes** from MastaG (rare crashes when the driver unloads,
  HDR10+ with more than one display, and more).

After updating the toolkit, reinstall the Combined Fix (it builds the driver on the spot, a few
minutes) and reboot. KytyPS5-Native updates from the toolkit's own menu.

### Technical details

- **Safer overclock commits** (Combined / GFX1013 Fix, kernel 7.2.7): amdgpu patch 0028 ports
  linux-cachyos-bc250 0010 (kalpakprod, 2026-12-16). Committing a GPU clock and voltage no longer
  runs the new clock on the old, lower voltage for a moment: the voltage goes up before the clock,
  and the clock goes down before the voltage. The overclock restored after a resume or GPU reset
  uses the same order.

- **Kernel fixes from MastaG's linux-cachyos-bc250** (Combined / GFX1013 Fix, kernel 7.2.7):
  patches 0024-0027 carry the 2026-12-12 fixes (PRs by kalpakprod) into the toolkit's ports.
  The 2 MiB CPU fault (0015) no longer keeps a bare device pointer that `bc250_huge_zap`
  could use after a driver unbind, and its bounds check cannot wrap around. Splitting a 2 MiB
  GPU window at both ends checks both before rewriting either (0017). Also fixed: an EOP log
  event cleared with its event (0008), the DWORD alignment ioctl serialized with VMID release
  (0019), and the HDR10+ property kept per device (0020). A second toolkit build on the same
  tree now resets the window-map files (0023) instead of stopping on a half-applied patch.

- **Window map for KytyPS5-Native** (Combined / GFX1013 Fix, kernel 7.2.7): amdgpu patch 0023,
  MastaG/erewego's linux-cachyos-bc250 window map (`DRM_IOCTL_AMDGPU_BC250_WINMAP`) for the
  driver module alone. Kyty (`KYTY_AMM_WINMAP`, on for GTA VI) maps its guest memory pieces in
  batches with one GPU TLB flush per batch instead of three syscalls and ~9 flushes per piece.
  Without upstream's kernel-core patch 0043 the CPU flushes are coalesced per range of adjacent
  pieces; the opt-in one-job page-table batch is left out. Off in the driver by default; Game
  Tune (`WINMAP=1`) turns it on while its service runs, and Kyty falls back to its old path when
  it is off.

- **Game Tune for every game** (Extras → T): `bc250-kyty-tune` becomes `bc250-game-tune` and
  works for anything Steam starts (Steam games and non-Steam shortcuts) plus a process list for
  games started outside Steam. While a game runs: CPU governor performance, swappiness 10,
  faster huge-page collapse and proactive memory compaction; with KytyPS5-Native also 2 MiB
  pages for its guest memory and the GPU interrupt on CPUs 13-15. Everything returns to the
  previous values when the last game exits. Installing it replaces the Kyty-only service and
  keeps its settings (`/etc/bc250-game-tune.conf`); it is part of Revert All, Verify and the
  services BC-250 Sleep restarts after a wake.

- **Game Tune vs KytyPS5-Native exit 70**: installing it also raises the memlock hard limit
  (8 MiB → 12 GiB, after a reboot) so Kyty can lock the pages the GPU reads from guest memory
  (a page the kernel moves stops Kyty's GPU queues). While Kyty runs: no proactive compaction or
  fast khugepaged, kernel workqueues on CPUs 13-15, no deep C-states on any CPU, and Kyty's own
  threads (decompression, file reads, audio) limited to 4 of the 16 L3 ways through the CPU's
  cache allocation (resctrl), so they stop evicting the game's data (`NO_MIGRATE`, `WQ_PIN`,
  `CSTATE`/`CSTATE_ALL`, `L3_CAT` in the conf).
- **amdgpu 0021/0022** (7.2.7, toolkit originals): GPU buffer CPU mappings start at 2 MiB-congruent
  addresses, and the 2 MiB CPU fault waits for a busy buffer instead of falling back to 4 KiB.
  More of a game's buffers get 2 MiB pages with `bc250_huge_fault`. `amdgpu.bc250_thp_align=0` /
  `bc250_huge_wait=0` turn them off.

## v1.15.0 — 2026-12-10

**HDR10+ in Game Mode, real S3 sleep, the LED bar on WLED, and KytyPS5-Native from the toolkit's fork:**

- **HDR10+ for Game Mode** (Extras → P, experimental): builds SteamOS's own gamescope
  version plus van-i0's dynamic-metadata patch (rootless podman container on SteamOS's
  repos; nothing on the read-only rootfs), so the Combined Fix's HDR10+ path gets real
  per-frame metadata and HDR10+ TVs show HDR10+ instead of HDR. Lives in
  `/var/lib/bc250/hdr10plus` and is picked up through `~/.config/environment.d`; after a
  SteamOS update changes gamescope it falls back to Valve's binary on its own until
  rebuilt. Revert, or just delete the environment.d file, to go back.
- **LED bar → WLED** (Extras → L): installs [steamos-led-wled](https://github.com/rpf16rj/steamos-led-wled)
  (Steam's LED bar mirrored to a WLED strip: boot/sleep/wake animations, a PS5-style orange
  rest glow while asleep, blue→white while a KytyPS5-Native game runs). Updating swaps only
  the server and keeps your WLED settings. v1.0.8 makes the rest glow reliable (armed in WLED
  before the network goes down at sleep, so the bar no longer falls back to a rainbow).
- **BC-250 Sleep** (Extras → S), from [superkeka/bc250-sleep](https://github.com/superkeka/bc250-sleep)
  v1.2.3, pinned and checksum-verified like keyboardspecialist's v0.41.0. Steam's Sleep
  becomes ACPI S3 (or hibernation) and Power Off can become a ~5 W power-off a USB gamepad
  (blue USB 3.0 port) switches on. Menu: install/update, status, sleep mode, power-off mode,
  module rebuild, revert. The ACPI Fix keeps the S3 table when it rebuilds its override;
  reverting the ACPI Fix (and Revert All, and the recovery entry) removes Sleep first.
  With the software CPU core unlock the board runs 6c/12t after any sleep until the next
  reboot (the unlock mask resets on every power-off), so S3 stays the default.
  The install also makes sure `nvme.poll_queues=1` is on the kernel command line (without
  it Sleep refused to sleep) and that the CPU overclock and GPU governor are restarted after
  every wake-up (a sleep resets the SMU).
- **BC-250 Sleep: no hang in the disk fix after waking**: with `nvme.poll_queues=1` (8 cores) the
  wake-up's disk fix took CPU 1 offline twice and the board could hang bringing it back. The
  toolkit now patches the pinned bc250-sleep v1.2.3 so each CPU is cycled once
  (`external/bc250-steamos/bc250-sleep-patches/`); reinstall BC-250 Sleep to get it.
- **CEC: no hang when the TV is turned on after a sleep**: waking the board with the TV off
  and then turning the TV on made the CEC daemon's link retrain hang the board (orange LED,
  no picture). The first relink of each trigger after a system sleep is now skipped; the
  picture comes back without it (`BC250_CEC_SKIP_RELINK_AFTER_SLEEP=0` restores the old
  behavior). Also fixes a syntax error in the receiver sleep hook from the previous change.
- **CEC receiver follow on sleep** now also works with BC-250 Sleep: the amp suspend/resume
  hook is driven by `bc250-cec-amp-sleep.service` (bound to `sleep.target`), since BC-250
  Sleep enters S3 without `systemd-sleep` and its hooks. The receiver now also obeys Steam's
  own HDMI-CEC toggles: standby on sleep only while "standby TV on suspend" is on, wake on
  resume only while "wake TV on resume" is on (cecd's merged config, the TV's own rule).
- **MastaG sync (Dec 10)** — kernel (7.2.7 ports, applied last in the Combined Fix build):
  RGBA8888 scanout fix (pink, frozen screen after a late display hotplug under KWin;
  MastaG 0039), per-process DWORD alignment mode that KytyPS5-Native turns on for its
  VMIDs (misaligned atomics no longer hang a queue; 0041), opt-in HDR10+ dynamic metadata
  over DisplayPort (0042, off unless a connector blob or `amdgpu.bc250_hdr10plus_vsif` is
  set). **Mesa main**: the mesh-mode menu gets option 3 (new default) — today's Mesa git
  plus MastaG's current `patches/mesa-git` series (DirectMesh, FSR4), unpinned and built
  from source, with an automatic fallback to the pinned 26.2.4 set when it does not build;
  the status line shows which one is installed. **CEC**: no false display power-on after
  the adapter re-claims its address (a random short blank and HDMI audio drop). **Kyty**:
  optional `vm.compact_unevictable_allowed = 0`, so compaction never migrates the game's
  locked GPU memory under its queues.
- **KytyPS5-Native from the fork**: Install KytyPS5-Native now asks for the source —
  MastaG's `bc250` nightly (default) or `rpf16rj/KytyPS5-Native` (`bc250-toolkit`: MastaG's
  latest bc250 plus the toolkit's fixes, built locally and tested on a BC-250 before each
  release). The choice is remembered for updates and shown in the Emulators menu and in
  KytyPS5 Status. With the fork, **bc250-kyty-tune** is installed too: only while a game
  runs it sets swappiness 10, 2 MiB pages for Kyty's guest memory, faster khugepaged,
  governor performance, the amdgpu interrupt on CPUs 13-15 and proactive compaction, and
  puts every value back when the game exits (levers: `/etc/bc250-kyty-tune.conf`, kept on
  updates; removed by Revert KytyPS5).
- **KytyPS5-Native: ksoftirqd above the game's real-time threads**
  (`bc250-ksoftirqd-rt.service`, from MastaG's bc250-fixes 1-5). Kyty runs a
  game's threads at real-time priority, so the kernel's softirq threads waited
  behind them and GPU page-table updates finished late ("live VM flush failed",
  exit 65/70). Offered by Kyty Install (re-run it on an existing install; the
  download is skipped), removed by Kyty Revert, shown in Kyty Status.
- **KytyPS5-Native: per-game env files stay MastaG's defaults.** Kyty Install
  and "Sync PS5 games to Steam" now write only `KYTY_HLX_PROTON` (the SteamOS
  path to `proton-cachyos-native-bc250`; Kyty looks for it only in the
  read-only `/usr/share/steam`). `RADV_DIRECTMESH=1` is no longer added: Kyty's
  native GPU path runs the game's shaders without Mesa, so it had no effect
  there. Lines already in your env files are left alone.

## v1.14.0 — 2026-12-06

**KytyPS5-Native — streaming open-world games (GTA VI) now stable:**

- **Kernel: MastaG's KytyPS5 VM patches ported to kernel 7.2.7** (his
  linux-cachyos-bc250 0032–0038 + 0040) — deferred TLB flushes, live VM flush,
  keeping split/huge-page remainders mapped. Fixes the "exit 70" / GPU-stall
  closes after a few minutes in streaming titles; GTA VI ran 30 min with no
  stall in Gaming Mode. Built with the Combined Fix (GFX1013 patches) on 7.2.7;
  Kyty turns the features on by itself, other games are unaffected.
  **Rebuild the Combined Fix to get them.**
- **Helix (HLX FSR 4 / DLSS) and frame generation now work** — Kyty looked for
  Proton only where CachyOS installs it; "Sync PS5 games to Steam" now points
  every game at the toolkit's `proton-cachyos-native-bc250`.
- **`RADV_DIRECTMESH=1` actually reaches the emulator** — env vars in Steam
  launch options are dropped by Kyty's launcher; the sync now writes them to
  each game's `~/.config/KytyPS5-Native/env/<title id>` (your own edits are
  kept).
- **New: Emulators → 9 "KytyPS5 Helix DLSS setup"** — one-time HLX DLSS build
  (this Kyty build ships its setup script without execute permission; the
  toolkit fixes that, which also re-enables Kyty's automatic first-start setup).
- **"Sync PS5 games to Steam" asks for the games folder** — Enter keeps
  `~/Games/PS5`, or type another path (SD card, second drive…). Folders can be
  synced one after another; each keeps its own shortcuts.
- Tip: PS5 system language goes after the game path in the shortcut's launch
  options, e.g. `--console-language=17` (Português do Brasil).

## v1.13.0 — 2026-12-06

> 🛑 **Do not update to SteamOS 3.10 Preview (kernel 7.3.x).** Games stall for
> 5–25 s on every 7.3 kernel tested, even with Valve's stock driver and none of
> the toolkit's tweaks. Stay on the **Beta channel (SteamOS 3.9, kernel 7.2.x)**.
> The README explains how to go back if you already updated.

**Fixes — "Combined fix build/install failed" (issues #50, #52, #57, #59, #60, #61, #63):**

- **`GLIBC_2.44 not found` while building the kernel module** — the build
  pulled its tools (Python, pahole, …) from Valve's rolling `*-main` repos,
  which moved to glibc 2.44 (SteamOS 3.10) and broke builds on 3.9. The build
  deps now come from the repos of the SteamOS release you are running
  (`core-3.9`, …), and the cache is rebuilt automatically after a SteamOS
  update or slot switch. This was the cause of most of the reports.
- **Kernel `7.2.15-valve1-nofrl`** — the matching headers package wasn't found
  (Valve names it `7.2.15.valve1nofrl`), which forced a full kernel build that
  then failed. The toolkit now finds it.
- **Kernel 7.3.x is blocked with a clear message** instead of failing deep in
  the build (Combined Fix, Audio, GFX1013, DS5 bridge). Testers can override
  with `BC250_ALLOW_KERNEL_73=1`. Answers #58, #59.

**Other fixes:**

- **Install All no longer hangs on the GPU governor**, and applying a
  performance profile no longer fails with "A dependency job … failed": the
  governor's new udev rule only activates at boot, so the config is saved and
  the governor starts after the reboot.
- **Install All no longer marks "Validating Core Unlock" as failed** before the
  reboot that brings up the extra cores.

**Emulators:**

- **KytyPS5 now uses MastaG's `KytyPS5-Native` (bc250 nightlies)** — asset
  streaming, Steam shortcuts with artwork (new "Sync PS5 games to Steam"
  option, `~/Games/PS5`), DualSense, and a "KytyPS5 Status" page with the
  upstream `--doctor`. The installer applies the kernel parameters Kyty needs
  (`ttm.pages_limit`, async-compute `amdgpu` options — restored on revert),
  installs the `kyty-lodhw` GPU helper, verifies the SHA-256, removes the old
  beta, works when the GitHub API is rate-limited, and skips the download
  when the current nightly is already installed (e.g. after a slot switch).

**Docs:** README states the supported channel precisely (Beta / SteamOS 3.9 /
kernel 7.2.x) and adds the kernel 7.3 section. Helps #56.

## v1.12.0 — 2026-11-13

**Fixes (issue batch #41–#57):**

- **CoolerControl installs again** — `coolercontrold-bin`/`coolercontrol-bin`
  were deleted from the AUR (`could not find all required packages`). The
  installer now uses upstream's **official release binaries** (daemon + GUI)
  from the CoolerControl GitLab — checksum-verified, systemd unit, clean
  revert, no AUR package and no Rust build. Fixes #55, #53.
- **GPU governor installs without a Rust toolchain** — the cargo build (the
  segfault source behind the black/green-screen reports) is replaced by the
  upstream **prebuilt tarball** with sha256 verification. The install also no
  longer runs `udevadm trigger`, which blanked displays mid-install. Stale
  builds are cleaned up on revert. Fixes #54, #49, #45.
- **CPU governor drops pipx** — installs into a dedicated venv
  (`/var/lib/bc250/smu-oc-venv`) with stable shims in
  `/var/lib/bc250/bin`; broken pipx installs auto-migrate on the next run. Removes the fragile `pip list --format=json`
  path that JSONDecodeError'd on partial upgrades. Fixes #41.
- **Menu layout adapts to terminal width** — the banner box was hardcoded to
  69 chars and wrapped/garbled on narrow or odd-font terminals; it now sizes
  itself (plain header fallback under ~44 cols) and clears the screen via
  raw escape codes instead of terminfo `clear`. Fixes #51.
- **Docs** — README states the tested kernel range (`7.2.4`–`7.2.7`,
  SteamOS 3.10) more precisely. Helps #56.

**Emulators — Lichii fixes & per-game tuning:**

- **Lichii actually launches** — upstream's wrapper defaulted to a distrobox
  container running stock Fedora Mesa 25.1.9, which can't bind gfx1013
  (no `VK_KHR_*_surface` → headless lavapipe → instant exit). The toolkit
  now forces `INSTALL_MODE="native"` so games render on the host's patched
  RADV (Mesa 26.2.4). Shortcut creation also detects `eden-cli` through its
  symlink and resolves dump folders (incl. `base/` nesting) to
  `exefs/main.npdm` automatically.
- **Per-game launcher + profile** — shortcut creation asks which tuning
  profile to use and generates a dedicated `lichii-<name>` launcher and
  `<name>.ini` instead of forcing every game through the OoT config:
  - `mkw` (Mario Kart World): safe knob set + 30 Hz pacing
    (`VSYNC_HZ=30`/`SWAP_INTERVAL=2`/`VI2_MAX_RESOLUTION_MODE=1` +
    `mkw_30fps` config — the same recipe that doubled OoT fps),
    `EDEN_NX2_MESH_ARENA_MIB=64` for MKW's heavy mesh draws, and
    `RADV_DIRECTMESH=1` so mesh shaders run on the **native** task/mesh
    pipeline instead of vertex emulation (upstream's "Windows advantage").
    `EDEN_NX2_FORCE_MESH_FALLBACK` is explicitly unset — it's a
    presence-checked var, so `=0` would still force emulation.
  - `generic`: safe knobs only — the OoT-specific 30 Hz trio is left off.
  Verified: MKW boots on native RADV at ~59 game FPS with FSR3 2×
  frame generation (~68 presented fps) — actual in-game results vary by
  scene; `EDEN_NX2_GPU_PROFILE=1` etc. available for tracing.

**New — Emulators section (main menu 6):**

- **KytyPS5-Native Beta** — dmorazasanchez's plug-and-play SteamOS AppImage
  (PS5 emulator, native gfx1013). SHA-256 verified download; upstream
  `--prepare-system` applies the amdgpu options + 14 GiB GTT + GPU helper
  (writes only `/etc`+`/var`, survives SteamOS updates, `--revert`-able).
  Prereq check warns if the toolkit's patched amdgpu isn't loaded. Revert
  keeps saves.
- **Lichii BC-250** — lethevimlet's prebuilt eden-cli tuned for GFX1013
  (Zelda: Ocarina of Time, Switch 2 native recompilation). Uses the
  upstream installer/uninstaller; expects our 512MB UMA split. The
  launcher is forced to native mode — upstream's distrobox default ships
  stock Mesa that can't bind gfx1013 (no Vulkan surfaces). Sub-option
  creates per-game shortcuts (Linux games menu + Steam non-Steam entry)
  from a .nup or dump folder — folder dumps are resolved to their
  `exefs/main.npdm` entry automatically (incl. `base/` nesting);
  upstream's vdf writer, Steam must be closed.
- **EmuDeck** — menu entry downloads the official installer to the
  Desktop for every other emulator.

**New (upstream sync, Oct 24 → Nov 8):**

- **Dual-audio v0.17 hunk** — playback streams naming another device's
  sink (DualSense 4ch haptics, USB DACs) are no longer dragged to
  HDMI/AC-3. Lua-only addition to the vendored `90-bc250-audio-mode.lua`.
- **DirectMesh v1.4** — upstream's Task+Mesh pipeline fix (Task runs as
  compute producer, Mesh via ordinary vertex pipeline — games that
  rendered a black 3D world now work) ported to our Mesa 26.2.4 pin
  (MastaG `f1f2dc6` / lonewolf `cac0bcc`; v1.4.1 skipped — withdrawn for
  hangs). Opt-out: `RADV_BC250_MESH_TASK_IDX=0`. Still `RADV_DIRECTMESH=1`
  opt-in.
- **FSR4/Proton docs + plugins synced to the Nov-10 rework** — all
  variants are now FreeFG: `freefg-all` (all 5 upscalers, in-game pick),
  `freefg-hlxfsr4` (FreeFG 1.4.0 + HLX FSR 4 / HelixSR 3.3.0 — native
  Vulkan ffx_vk, no DX12 bridge), `freefg-hlxdlss` (Model E), `freefg`
  (FSR4 RC12), `freefg-hlxdlssk` (Preset K), `freefg-hlxfsr4full`, `off`.
  New prefixes default to NO upscaling — first-launch GTK4 menu picks
  (`~/.config/bc250-fsr4/settings`, `PROTON_OPTISCALER_MENU=0/1`). Old
  names auto-alias. FG ships OFF; per-game preset DB; MFG Unlocker
  (XeFG 3×/4×). Updated start.sh hints, both Decky plugins' presets
  (incl. FrameGen/DLSSG options) and `.kb`.
- **New kernel patches vendored** — `bc250_tlb_flush_type` knob,
  KFD no-HWS static-VMID flush (sched_policy=2), KFD-VMID MMIO type-0
  flush (upstream-measured ~20 KIQ stalls → 0), plus KytyPS5-Native
  enablement (2nd gfx ring, EOP events, mtype-rw). Inert/gated at
  defaults; wired into build.sh after 0003 with pristine-reset coverage.
- **bc250_vrm sensor** (Sensors menu 4/5) — CPU/GPU rail V/I/temp/power
  via the NCT6687 SMBus master, no wiring mod; out-of-tree module build.
- **KytyPS5 prerequisites** — kernel patches vendored; `.kb/kyty.md`
  tracks remaining packaging.

**Notes:** DirectMesh v1.4.1 withdrawn same-day (hangs) — skipped, we
ship v1.4. HelixSR 3.3.0/Scaler 2.3.0 + FreeFG 1.4.0 pinned upstream
(packages auto-update). MFG Unlocker 1.7.1 out; upstream still pins
1.7.0. Upstream kernel moved to 7.3/7.4 and Mesa stable set to 26.3.0 —
we stay on Valve 7.2 + Mesa 26.2.4. KytyPS5 now has a SteamOS
plug-and-play AppImage (beta) and its own pacman repo — install path
needs its own spec (`--prepare-system` overlaps our GRUB/ram-split
machinery). ROCm now recommends `amdgpu.sched_policy=2`; runlist flush
marked unstable.

## v1.11.0 — 2026-10-24

**Removed:**

- **SteamOS update persistence removed entirely** (option P, the
  `bc250-toolkit-persist` service, `--reapply-all`, the AUR package cache
  and all `persist_state_*` tracking). The re-apply service ran on *every*
  boot — not just after updates — and in unattended mode it auto-confirmed
  the interactive "reinstall?" prompt, deleted the governor package and
  its cached archive via `aur_remove`, then failed to reinstall because
  paru's internal `sudo` has no TTY under a system service — leaving the
  GPU governor uninstalled after reboot. Removed per user decision.
  Normal reboots were never affected — systemd units and AUR packages
  persist natively; only a SteamOS update wipes `/usr`, in which case
  re-run the install option from the menu (~1 min).

## v1.10.5 — 2026-10-24

**New:**

- **BC-250 Launch Coach** (`extras/bc250-launch-coach`) — new optional
  Decky plugin. On a game's first launch it opens a checkbox dialog of
  the BC-250 Proton launch options (OptiScaler variants incl. HelixSR
  Scaler/`helixsr-ffx`, FreeFG, DirectMesh, debug, anti-cheat override);
  "Save & Restart" writes them as native Steam launch options
  (Properties → Launch Options) via `SetAppLaunchOptions` and relaunches
  the game so they take effect. Configured/dismissed games stay silent;
  the QAM panel offers Edit/Forget per game plus a "configure current
  game" shortcut. Pre-existing non-managed launch options are preserved
  on reconfigure.

**Docs (upstream sync, Oct 12–24):**

- **Proton variant docs updated for HelixSR 2.0.0** — MastaG bumped the
  pinned HelixSR 1.4.3 → 1.9.0 → 2.0.0 (DLSS upscaling *and* DLSS frame
  generation in one DLL) and changed variant semantics: `helixsr` now
  means **HelixSR Scaler 1.1.0** (OptiScaler + HelixSR, in-game Insert
  menu); the pure DLSS-Model-E path moved to **`helixsr-ffx`** (opt-in).
  New variants `freefg`/`freefg-helixsr` (XeSS frame-gen + VRR pacing)
  and `BC250_FSR4_IGNORE_ANTICHEAT=1` documented in the FSR4 hints and
  Decky plugin. Launch-option docs updated; no install-path change —
  option 13 already pulls the newest packages.
- **No kernel/Mesa ports this round** — upstream moved to Linux 7.3 and
  Mesa 26.2.5; our Valve 7.2 tree already contains what upstream's two
  new PCON/VRR patches restore, and the 26.2.5 DirectMesh padding fix is
  only needed if we bump the Mesa pin (recorded in `.kb/`). MastaG's VCN
  attempt was parked upstream after hitting the same dead-hardware wall
  documented in `.kb/vcn.md`.

## v1.10.4 — 2026-10-17

**Fixes:**

- **Post-update AUR reinstalls are now near-instant** — SteamOS atomic
  updates wipe `/usr`, deleting every AUR package (GPU governor,
  CoolerControl, xone, OpenLinkHub). The re-apply pass used to rebuild
  each from source: the GPU governor alone pulled ~370MB of Rust
  toolchain and compiled for minutes — interruptible (`Aborted by user`)
  and impossible if the AUR helper itself was wiped. Every successful
  `aur_install` now caches the built `.pkg.tar.zst` under
  `~/.bc250-toolkit/aur-packages` (persistent home storage), and
  unattended re-apply reinstalls it with `pacman -U` in seconds — no
  helper, no toolchain, no makepkg deps (`ensure_build_deps` is skipped
  when the cache satisfies the governor install). Cache misses or
  `pacman -U` failures fall back to a normal AUR build; `aur_remove`
  cleans the cache entry. Manual installs still fetch the latest AUR
  version.
- **Re-apply actually finds the persisted state as root** — the persist
  service runs as root, so `REAL_HOME` resolved to `/root` and
  `~/.bc250-toolkit/installed-components` was looked up in the wrong
  home: re-apply printed "No persisted toolkit state" and silently did
  nothing. It now scans `/home/*/.bc250-toolkit` for the state file and
  re-derives `REAL_USER`/`REAL_HOME` from it.
- **Long commands stream their output live** — `run_with_retry` captured all
  command output and only printed it after completion, so multi-minute
  AUR/Rust builds showed a frozen "[starting...]" line and users Ctrl+C'd a
  healthy compile (`Aborted by user`, rc=130 — the reported GPU governor
  install failure). Output now streams through `tee` while still being
  captured for the keyring/disk/network error detectors.
- **Persistence discoverability hint** — installing a component on
  SteamOS without the persist service now prints a one-per-run note
  pointing at menu option P, instead of letting users learn post-update
  that nothing was re-applied.

## v1.10.3 — 2026-10-12

**Upstream sync (MastaG/linux-cachyos-bc250, Oct 11):**

- **DirectMesh v1.3.1** — index-route storage moved VRAM→GTT; v1.3 could
  pin up to 128MiB of the 512MiB carveout causing framebuffer pin
  failures + GPU hang at 4K. Ported as strict opt-in
  (`RADV_DIRECTMESH=1`) — upstream's new default-on behavior is rejected
  per our contract. Dry-run apply/reverse verified on pristine 26.2.4.
- **CH7218 DSC restore now unconditional** — adapters whose firmware
  clears `DP_DSC_SUPPORT` but returns a populated DSC block now get the
  bit restored without needing `amdgpu.bc250_ch7218_quirk=1` (upstream
  0016 split). Fixes silent RGB→4:2:2 fallback after TV standby on
  healthy adapters. The identity/ceiling quirk stays opt-in.
- **CEC remote keymap** — vendored upstream `71-bc250-cec-keys.rules` +
  `bc250-cec-keymap.sh`: TV remote OK→ENTER, Back/Exit→ESC so the remote
  works in Steam's gamepad UI. `BC250_CEC_REMOTE_KEYS=0` opts out.
- **Dual-audio v0.15** — holds the automatic output across native HDMI
  hotplug (upstream 02f7319). All SteamOS adaptations preserved
  (sink name, `node.virtual=false`, ~/.config paths, timing params).
- **HelixSR doc fix** — upstream now defaults OptiScaler to HelixSR 1.4.3
  (DLSS Model E); `fsr411f` is the opt-in FSR4 bridge. Launch-option
  hints updated accordingly.

**Fixes:**

- **build-mesa.sh post-install guard no longer kills good builds** — the
  `strings | grep -q RADV_DIRECTMESH` check ran under `set -o pipefail`:
  `grep -q` exits on first match, `strings` dies on SIGPIPE, and the
  pipeline returned 141 → FATAL even though the patched driver installed
  correctly (leaving the 32-bit build uninstalled). Now drains grep
  without `-q`.
- **Prebuilt matching now fingerprints the patch set** — option 10's
  prebuilt lookup keyed only on version+flags, so publishing a new patch
  revision (e.g. DirectMesh v1.3.1, the CH7218 ungate) did NOT invalidate
  the published artifacts and users reinstalled stale builds. The kernel
  flag signature now carries `p:<sha256 of build.sh + *.patch>` and the
  Mesa manifest carries `patches=<sha256 of build-mesa.sh + series +
  patches>`; any patch-content change misses the prebuilt and falls back
  to a source build until a matching artifact is published. Manifests
  without the fingerprint never match (safe fallback).
- **UMR database moved off the tiny /var partition** —
  `bc250-cu-live-manager` extracted the full ~170MB UMR register
  database (every AMD chip, plus a stale `database.tar` left by older
  versions) into `/var/lib/umr` — on SteamOS `/var` is only ~230MB and
  backs the `/etc` overlay, so this filled the partition and blocked
  desktop mode until files were removed via TTY (also the root cause
  behind issue #40). The database now extracts to
  `/home/.steamos/offload/var/lib/umr/database` (home partition,
  survives updates); on the next root run the service migrates the DB,
  removes the legacy `/var/lib/umr` tree and rewrites the persisted
  `UMR_DATABASE_PATH` in `/etc/bc250-cu-live-manager.conf`. Non-root
  TUI sessions keep reading the existing DB — migration is root-only.

## v1.10.2 — 2026-10-06

**Fixes (from GitHub issues #34, #38, #40, #41):**

- **CPU Governor: stale pipx shared venv recreated automatically** —
  after a SteamOS Python bump (e.g. 3.13→3.14) the existing
  `/var/lib/bc250/pipx/shared` venv becomes unusable, so every `pipx
  install` died in `list_installed_packages` with a JSONDecodeError on
  empty stdout (#41). The shared venv is now validated (Python version
  match + working pip) and rebuilt when stale.
- **CPU Governor: corrupt `stress` binary detected** — a half-interrupted
  pacman run can leave `stress` unrunnable (`Exec format error` when
  bc250-detect forks it, #38). Install now sanity-checks and reinstalls
  it once; `bc250-detect` fails early with a clear message instead of an
  OSError traceback.
- **GPU Governor: stale /etc unit overrides removed before enable** —
  `enable --now` failed with 203/EXEC restart loops when old
  `/etc/systemd/system/cyan-skillfish-governor-smu.service*` artifacts
  (foreign units/drop-ins referencing deleted binaries) shadowed the
  packaged unit (#34). The setup now purges the stale `/etc` unit file,
  its `.service.d/` drop-ins and the wants symlink, reloads systemd, and
  the packaged `/usr/lib` unit takes over.
- **Combined Fix: early /var space check + honest disk-full errors** —
  `/var` is ~230MB on SteamOS and backs the `/etc` overlay + pacman
  state; when it filled (e.g. 170MB of leftover umr build tree in
  `/var/lib/umr`) pacman died midway with a misleading '/etc too full'
  and the failure message blamed vermagic guards (#40). Prerequisite
  validation now fails early under 100MB free on `/var` (lists the top
  /var/lib consumers), warns under 250MB, and `run_with_retry` reports
  disk-full output as such instead of retrying.

## v1.10.1 — 2026-10-06

**Fixes:**

- **AC-3 stereo (2/0) profile removed** — the `output:hdmi-ac3-stereo`
  profile added to let receivers run their own Dolby Surround/PLII upmix
  on stereo content is gone: the generated AC-3 2/0 bitstream was valid,
  but the a52→PipeWire delivery was fragile (continuous underruns →
  receiver never locked). Plain PCM stereo (`output:hdmi-stereo`) +
  the receiver's own upmixer achieves the same result with no encode.
  `install_ac3_surround` and revert now also delete a previously
  installed `/etc/alsa/conf.d/62-bc250-a52-stereo.conf`.
- **Mesa patch series actually applied again (+ anti-silent-fail
  hardening)** — `patches/mesa/series` shipped in v1.10.0 with only the
  comment block and no patch entries, so the build script's series loop
  iterated nothing and produced **stock Mesa builds** (installed
  `libvulkan_radeon.so` had no DirectMesh/FSR4). The 7 patch names are
  back in the series, the stale duplicated `patches/mesa/mastag/` dir
  was removed, and `build-mesa.sh` now dies if the series lists zero
  patches, verifies the last patch is applied in the source tree, and
  checks the installed `libvulkan_radeon.so` for a patch-specific
  marker (`RADV_DIRECTMESH` in mastag mode / the GFX1013 source marker
  in native mode) before finishing.
- **Prebuilt Mesa 26.2.4 (mastag) + amdgpu 7.2.7 artifacts uploaded** —
  the `prebuilt` release now carries a verified patched Mesa
  (`mesa-26.2.4-bc250.0.2.0-alpha-mastag`, lib32 included) and the
  `amdgpu-7.2.7-valve1-1-neptune-72-gc8730d37f9c6` module
  (`audio gfx1013 dsc`).
- **Pacman keyring repair hardened + wired into every package call** —
  the sequence users reported fixing "invalid or corrupted package
  (PGP signature)" failures during option 10 dependency installs is now
  the built-in repair: wipe `gnupg`, `pacman-key --init`, populate, then
  `pacman -Sy archlinux-keyring holo-keyring` and populate again so
  keys added by refreshed keyring packages are imported (a bare re-init
  on a stale image keeps failing on recently-added packager keys).
  `run_with_retry` now attempts the repair once and fails cleanly
  instead of retrying the repair in a loop, and all direct `pacman`
  install/download calls — including the Mesa build-deps restore that
  previously bypassed the repair path — route through it. Also new
  manual entry: **Extras → Repair Pacman Keyring**.

## v1.10.0 — 2026-10-05

**Changes:**

- **GFX1013 Mesa: synced to MastaG's Oct-2026 stable series** — patch
  set now matches upstream `patches/mesa/` 0001-0007 against Mesa
  **26.2.4** (was 26.2.2): compute-queue fix + **DirectMesh v1.3**
  (lonewolf0622) replacing the old GFX10.3-spoof series. DirectMesh
  adds Mesh+Task shaders, fragment barycentrics, no-op VRS,
  device-generated commands, multiview and indexed Mesh draws
  (~1.5-1.9x over v1.2 for 96+ vertex meshlets). **The opt-in env var
  changed: `RADV_DIRECTMESH=1` per game** — `RADV_GFX103` no longer
  exists.
- **Kernel telemetry: `gpu_busy_percent` now counts compute rings** —
  upstream fix for compute-only workloads (Vulkan compute, llama.cpp)
  reading 0% GPU busy; ported into the consolidated 7.2 telemetry
  patch. Sampling now also sleeps instead of busy-waiting.
- **CEC Link-Retrain Daemon (new, opt-in)** — MastaG's `bc250-cec`
  daemon vendored: retrains the DisplayPort link via debugfs
  `link_settings` when a CH7218-class DP-to-HDMI adapter's TV/AVR powers
  back on or switches input to the board — fixes 'no signal' without the
  old full hotplug replug. Systemd service, `/etc/bc250-cec.conf`
  tunables, persisted across SteamOS updates. Extras → HDMI-CEC.
- **HelixSR upscaler documented** — MastaG's Proton packages (built
  Oct-2026+) ship HelixSR (DLSS Model E via DX12 compute) as an OptiScaler
  variant: `PROTON_USE_OPTISCALER=helixsr` (D3D12 only). Re-run the
  FSR4 Proton install to pick up updated packages; the Decky
  launch-options plugin gained the `helixsr` and `RADV_DIRECTMESH=1`
  presets.

## v1.9.12 — 2026-09-26

**Fixes:**

- **CPU Governor local build actually works offline** — pip's PEP-517
  hooks run inside pipx's *shared* venv, not the package venv, so
  `--no-build-isolation` needed `setuptools.build_meta` importable there
  and failed with `BackendUnavailable` (the install still succeeded via
  the isolated fallback, but wasted a PyPI round-trip). The installer
  now seeds the shared venv — pre-created with `--system-site-packages`,
  or a `.pth` pointing at the system site-packages — so the local build
  never touches the network.
- **Vendored-pipx fallback works on Arch/SteamOS python** — `ensurepip`
  is disabled, so a plain `python3 -m venv` has no `bin/pip`; the
  fallback now creates the venv with `--system-site-packages` and calls
  `venv/bin/python -m pip`.
- **Stale `bc250-*` shims cleaned** — pre-v1.9.9 installs left
  `/root/.local/bin/bc250-apply|bc250-detect` symlinks pointing at the
  wiped `/root/.local/share/pipx` tree ("already on your PATH" warnings);
  removed after install/repair.
- **Non-Steam shortcuts dead after SteamOS/Steam update** — Steam's
  scout runtime pins a bundled `libcurl.so.4` without `CURL_OPENSSL_4`
  version nodes into `LD_LIBRARY_PATH`; post-update system binaries
  (flatpak, AppImages, git) then die at symbol resolution, killing every
  non-Steam shortcut (Steam games survive inside pressure-vessel).
  `steam_repair_pinned_libcurl` now runs on every post-update re-apply
  and re-points bundled pins at the host libcurl for all `/home/*` Steam
  dirs.

**Docs:**

- KB: PEP-517 shared-venv detail, ensurepip-disabled venv notes, stale
  shim cleanup, and the pinned-libcurl failure mode with manual fix.
- KB: VCN research update — external daveconde/bc250-vcn-enable findings
  revise the "dead" verdict to "power-gated + root-clamped, one
  isolation latch unlocated" (documented path, nothing shippable yet).

## v1.9.11 — 2026-09-26

**Fixes:**

- **CPU Governor install actually works again** — the v1.9.10 local-build
  path passed `--pip-args --no-build-isolation` as a separate argument,
  which pipx's argparse rejects. Now uses the `--pip-args=` form, and
  falls back to a standard isolated install if the local build fails for
  any reason.
- **VA-API driver v0.5.1 loads again ("hardware absent" fix)** — the new
  upstream driver links the versioned symbol `x264_encoder_open_163`,
  which SteamOS's `libx264.so.165` cannot satisfy (x264 embeds its soname
  in symbol names). The missing `DT_NEEDED` failed the whole `dlopen` —
  decode included — so Moonlight/vainfo reported no hardware. The
  installer now ldd-checks both driver .so files and provisions the exact
  `libx264.so.<N>` into `/var/lib/bc250/lib{,32}` (Arch archive for
  amd64, Debian snapshot for i386), plus `ld.so.conf.d` + `ldconfig`.
  `vaapi_driver_installed` requires deps to resolve, so broken installs
  self-heal on reinstall/re-apply. Flatpak apps also need
  `LD_LIBRARY_PATH=/var/lib/bc250/lib:/var/lib/bc250/lib32` in their
  overrides (sandboxes ignore host ld.so.conf.d) — documented in the KB.

## v1.9.10 — 2026-09-25

**Fixes:**

- **Hard kernel guard** — kernel-dependent installs (Combined Fix, GFX1013,
  audio fix, DS5 bridge, sensors, WiFi drivers) now refuse to start on
  kernels older than 7.2 instead of failing mid-build. The minimum was
  left at 6.18 when the toolkit moved to the `linux-neptune-72` tree, and
  the DS5-bridge path had no guard at all. The block message includes
  step-by-step update instructions (Game Mode + terminal) and a link to
  the new README guide "Updating SteamOS to kernel 7.2". Non-kernel
  components (governors, swap, mitigations) still install on 6.18.

- **CPU Governor install is now resilient end-to-end** — four more
  failure modes in the pipx path are closed:
  - `pipx` that survived a SteamOS update in name only (binary present,
    site-packages wiped by a Python minor bump) is now detected via
    `pipx --version` and reinstalled, instead of crashing mid-install.
  - The old `pip3 install pipx` fallback — which could never work on
    SteamOS (it writes to the read-only `/usr`) — was replaced by a
    self-contained pipx at `/var/lib/bc250/pipx-venv` that survives
    updates and rebuilds itself when broken.
  - `python-setuptools` is installed alongside pipx so the governor
    package builds **without touching PyPI** (`--system-site-packages` +
    `--no-build-isolation`); offline and flaky-network installs now work.
  - `pipx install --force` so a half-finished earlier attempt no longer
    blocks reinstall.
- PATH fixes: remaining `/home/deck` hardcodes now use the real user's
  home directory.

## v1.9.9 — 2026-09-23

**What's new:**

- **CPU Governor survives SteamOS updates** — the overclock service used
  to die after every system update (its pipx venv lived on the read-only
  root partition) and the repair flow failed with "Failed to reinstall
  bc250_smu_oc via pipx". The venv now lives under `/var/lib/bc250`
  alongside the video driver, so updates no longer wipe it — and fixing
  an already-broken install is a single run of Install → CPU Governor.
- **VCN hardware decode investigation: closed** — the BC-250's VCN block
  is electrically dead (proven at register level: the first status
  register read wedges the PCIe fabric and stalls the CPU outright).
  Hardware video decode is not achievable on this board; the recommended
  client decode path is software (FFmpeg ≈ 510 fps at 1080p60 HEVC vs
  ~30 fps on the toolkit's compute decoder). The temporary VCN test
  entries were removed from the boot menu.
- **Video driver docs** — the VA-API item is now presented as a full
  video driver (upstream v0.5.0 adds bit-exact H.264/HEVC decode incl.
  Main10 + VideoProc scaling), plus a Flatpak `flatpak override` recipe
  so sandboxed apps like Moonlight can load it, and a SteamOS
  Beta/Preview requirement note in the READMEs (the toolkit targets
  kernel `7.2.4-valve1-1-neptune-72`, not stable SteamOS 3.8).

**Technical details:**

- **Fixed:** new `bc250_pipx` wrapper — every CPU-governor pipx call now
  uses `PIPX_HOME=/var/lib/bc250/pipx` + `PIPX_BIN_DIR=/var/lib/bc250/bin`
  instead of the default `/root/.local/share/pipx` on the read-only A/B
  rootfs. The repair path no longer needs `steamos-readonly disable`,
  drops the `pipx reinstall` path (broken for local-path installs), and
  reinstalls pipx itself first when an update wiped the binary too.
  Revert cleans both the new and the legacy venv homes.
- **Removed:** VCN ungate GRUB test entries (reg-only / probe / FULL) —
  the staged `amdgpu.bc250_vcn_ungate` param stays in the `--vcn` build
  for manual diagnostics, inert at the default `=0`.
- **Changed:** `bc250-vcn-ungate.patch` is diagnostic-only — staged
  bring-up levels (1 reg-only, 2 probe/no-MMIO, 3 full), VCN ucode kept
  out of the PSP `ip_fw_load` path, and per-stage `BC250_VCN_STEP`
  breadcrumbs that also persist the step name to the EFI variable
  `BC250VcnStep` — the NVRAM breadcrumb that survived a total CPU stall
  and proved the block dead (`mmUVD_PGFSM_STATUS` read). `build.sh` now
  resets `amdgpu_psp.c` with the other VCN-touched files.
- **KB:** `.kb/vcn.md` documents the full verdict plus the capture
  techniques used along the way (journald tail loss on fabric wedge,
  display pipeline death, EFI-var breadcrumb, `fbcon=vc:4-6` hiding
  verbose console).

## v1.9.8 — 2026-09-22

**What's new:**

- **Black screen on session switch fixed** — a new display patch
  re-detects the link when the screen stays blank >3s, which fixes the
  dark screen when moving between Desktop Mode and Game Mode through a
  DP→HDMI 2.1 adapter (on by default, tunable via `amdgpu.cs_relink_ms`).
- **UGREEN/CH7218 adapter fix** — opt-in `amdgpu.bc250_ch7218_quirk=1`
  stops the adapter losing DSC after mode changes or standby (the
  "screen goes bonkers" case). Off by default; add it to your kernel
  command line only if you have that adapter.
- **Experimental `amdgpu.bc250_pcon_force_dsc=1`** — for PCON adapters
  that hide their DSC decoder entirely (e.g. Cable Matters VMM7100).
- **PSP/CCP co-processor support** — the BC-250 secure processor is now
  bound (upstream-bound patch series; groundwork for future VCN work).
- **`BC250_NO_PREBUILT=1`** — set it before `start.sh` or
  `patch-driver.sh` to force local builds of both kernel and Mesa.

**Technical details:**

- **Added:** `bc250-cs-relink-after-long-blank.patch` — when a DP→HDMI
  PCON link stays in a long blank (>3s, configurable via
  `amdgpu.cs_relink_ms`, plus `cs_relink_delay_ms`,
  `cs_relink_cooldown_ms`, `cs_relink_at_boot`, `cs_relink_debug`) the
  cached link caps are dropped and detection re-runs, recovering the
  picture after KDE↔gamescope transitions and long standbys.
- **Added:** `bc250-ch7218-pcon-quirk.patch` — forces
  `DISPLAY_DONGLE_DP_HDMI_CONVERTER` when the adapter firmware lies,
  re-asserts the 12 bpc / FRL 48 Gbps / YCbCr ceilings and restores
  `DSC_SUPPORT` when the firmware clears the bit while still
  advertising a DSC decoder. Fully gated by
  `amdgpu.bc250_ch7218_quirk` (default 0).
- **Added:** `bc250-pcon-force-dsc.patch` — experimental opt-in
  (`amdgpu.bc250_pcon_force_dsc=1`) that advertises a DSC decoder for
  PCONs which omit it from firmware.
- **Added:** `bc250-psp-ccp.patch` — binds the BC-250 PSP/CCP
  (PCI 1022:143e); always applied, no runtime gate.
- **Changed:** all three display patches ride along inside `--dsc`
  (apply order: PCON → DSC → DSC_BPP → FRL_BPC → CH7218 → FORCE_DSC →
  RELINK); the PSP/CCP patch is in the always-applied group.
- **Added:** `BC250_NO_PREBUILT=1` — honored by `patch-driver.sh`
  (same as `--no-prebuilt`) and propagated through `runuser` by
  `start.sh`; also makes `gfx1013_try_mesa_prebuilt` skip the Mesa
  prebuilt so a full local build is one env var away.
- **Note:** the published `prebuilt` kernel artifact does NOT yet
  include these patches — it will be refreshed after on-hardware
  validation (`package-prebuilt.sh --upload`).

## v1.9.7 — 2026-09-20

**What's new:**

- **Much faster installs** — the toolkit now downloads a prebuilt
  `amdgpu.ko` and patched Mesa matching your exact kernel and options
  instead of compiling (~30 min → seconds). Falls back to a local build
  automatically when nothing matches.
- **Automatic rollback if a driver install breaks boot** — before the
  display driver is replaced, the stock kernel+initramfs is snapshotted
  and a "pre-install kernel+initramfs" entry appears in the boot menu.
- **Recovery menu on by default** — the GRUB recovery entries are now
  installed automatically with any driver fix, no Extras trip needed.
- **"Revert toolkit" boot entry removed** — it could not run when the
  kernel failed to boot anyway; the snapshot entry covers that case.

**Technical details:**

- **Added:** prebuilt `amdgpu.ko` fast path in `patch-driver.sh` —
  downloads `amdgpu-<uname -r>.ko.zst` + `.sha256` + `.flags` manifest
  from the rolling `prebuilt` GitHub release; installs only on an exact
  kernel-release + flag-set match, then `install.sh` still re-verifies
  vermagic/ABI. `--no-prebuilt` forces a local build.
  `package-prebuilt.sh` packages/uploads the artifacts.
- **Added:** prebuilt Mesa — `package-mesa-prebuilt.sh` tars
  `/opt/bc250-gfx1013/<VERSION>` (64+32-bit); `install-mesa-prebuilt.sh`
  extracts, sets `VK_DRIVER_FILES` with stock-32-bit fallback;
  `start.sh` tries it before `build-mesa.sh`. Mesa/toolkit/mesh must
  match the manifest exactly; glibc is a minimum (forward-compatible).
- **Added:** `stock_boot_backup()` in `install.sh` snapshots
  `/boot/vmlinuz-<preset>` + `initramfs-<preset>.img` to
  `/boot/bc250-backup/` before touching the module; when an override is
  already installed it rebuilds a stock initramfs once so the snapshot
  always carries the stock amdgpu. The generated grub.d script emits a
  third menuentry booting that snapshot while it exists.
- **Changed:** the `bc250.revert_all=1` GRUB entry was removed (its
  oneshot unit needs a working userspace boot — useless in a kernel
  wedge); the flag still works when typed manually and the unit remains
  installed. Recovery entries are now auto-installed (`auto` mode)
  after every kernel-module-replacing install.
- **Fixed:** `--no-ss` no longer enters the prebuilt flag signature on
  kernels >= 7.2 (the patch is upstream there, so the Combined Fix
  always produced `... no-ss` and missed the published artifact).
- **Fixed:** SIGPIPE aborts under `pipefail` in the new scripts —
  `ldd | head` and `tar -tf | grep -q` exited 141; output is captured
  first / matched in bash now.

## v1.9.6 — 2026-09-20

**What's new:**

- **Hardware-accelerated video encode** — new VA-API driver option
  (menu option 14 + Install All) enables H.264/HEVC recording and
  streaming for Sunshine, Steam Link and FFmpeg, even though the
  BC-250's hardware encoder is fused off.
- **4K120 over DP→HDMI 2.1 adapters fixed** — no more black screen or
  artifacts at cold boot or when booting straight into Game Mode; the
  toolkit now automatically limits color depth to what your TV/adapter
  can actually carry.
- **DSC experiments more reliable** — the debugfs `dsc_bits_per_pixel`
  override now sticks even with the display off or mid-transition.

**Technical details:**

- **Added:** VA-API encode driver install (manual option 14 + Install All
  step). Downloads simpmix/bc250-encoding-decoding-fix `releases/latest` —
  a VA-API driver that encodes H.264/HEVC with Vulkan compute shaders + CPU
  SIMD, since the BC-250's VCN block is fused off. Driver and shaders land in
  `/var/lib/bc250` (survives SteamOS updates) with `LIBVA_DRIVER_NAME=bc250`
  set via `/etc/environment.d` — encode-only, for Sunshine/Steam Link/FFmpeg.
  The bundled DKMS audio module is intentionally not installed.
- **Added:** `bc250-dsc-debugfs-bpp-sticky.patch` — the
  `dsc_bits_per_pixel` debugfs write is now stored in `dsc_settings`
  even when no stream is active on the connector, so the override knob
  is reliable with the display off or mid-transition for DSC experiments.
- **Added:** `bc250-pcon-frl-bpc-cap.patch` — fixes cold-boot 4K120
  failure over the CH7218 PCON. The PCON decodes DSC and re-encodes
  uncompressed FRL to the TV; DC validation only checks the DP link
  budget, so 4K120 RGB at 16 bpc (the driver default when nothing sets
  `max_bpc`, e.g. booting straight into gamescope) passes validation at
  ~57 Gbps against the Q80A's 40 Gbps FRL5 and loses the picture. The
  patch clamps `requested_bpc` on DP→HDMI-converter links to what fits
  the sink's advertised FRL budget. KDE→gamescope worked because kwin
  persists `max_bpc=10` on the connector and gamescope inherits it.
- **Investigation:** gamescope 4K120 over the CH7218 PCON — captured logs
  show DSC engages correctly at 3840x2160@120 (12 bpp, link Good) in both
  the failing and working paths; the discriminating variable was output
  color depth (bpc=16 fail vs bpc=10 work), not DSC bpp. See
  `.kb/display.md`.
- **Added (experimental, hidden):** `bc250-vcn-ungate.patch` — a
  research-only patch that removes the three driver gates on VCN 2.0.3
  (discovery ip-block skip, harvest mask, ucode prefix) so `vcn_v2_0`
  can attempt a direct MMIO bring-up with `navi10_vcn` firmware. It is
  runtime-gated behind `amdgpu.bc250_vcn_ungate=1` (default off — the
  kernel boots normally) and intentionally absent from the Combined Fix
  menu: the unconditional version wedged boot. Test only via
  `patch-driver.sh --vcn`. The PSP GPCOM path was probed exhaustively
  and is closed on this platform. See `.kb/vcn.md`.

## v1.9.5 — 2026-09-19

- **Changed:** "AC-3 Surround" now installs its own tuned ACP profile set
  (`bc250-hdmi-ac3.conf`) instead of relying on the stock `hdmi-ac3.conf`.
  The profile set is the proven stock transport with the bitrate added:
  the a52 plugin takes RATE and BITRATE positionally, so
  `plug:{SLAVE="a52:%f,'hw:%f,3',48000,640"}` lifts the encoder from the
  448 kbps default — which produced audible high-frequency harshness — to
  the AC-3 maximum of 640 kbps. The slave stays the bare `hw:` device and
  no IEC61937/AES wrapper is used; the receiver locks Dolby Digital from
  the AC3 sync word. ACP profile names are unchanged
  (`output:hdmi-ac3-surround`), and the stock file is not touched.
- **Fixed:** the WirePlumber rule that sets
  `api.alsa.start-delay = 1536` (without which the a52 plugin raises EPIPE
  on every playback start) never matched: it matched on `alsa.name`, which
  the a52 plugin reports as empty. It now matches
  `node.name = "~alsa_output.*ac3.*"`, which is backend-agnostic.
- **Changed:** FSR4 help text updated to MastaG's current packages — the
  default bridge is now the BC-250 fork's RC11; RC9 and RC10 remain
  selectable per game via `PROTON_USE_OPTISCALER=fsr411rc9` /
  `fsr411rc10`. The Proton packages already ship this payload; only the
  documentation still said the default was RC10. The "BC-250 FSR4 Launch
  Options" Decky plugin was updated to match — it now lists the fsr411f
  RC11 default, `signed`, `fsr411b`, `fsr411rc9` and `fsr411rc10`.
- **Fixed:** `build.sh`'s pristine-reset list now covers every file the
  patch stack touches — `amdgpu.h`, `amdgpu_drv.c`, `dc.h`, `link_dpms.c`,
  `link_dp_training.c`, `link_hdmi_frl.c` and `smu_types.h` were missing,
  so a partially patched tree could leave the next build in a mixed state.

## v1.9.4 — 2026-09-17

- **Added:** GRUB recovery boot entries (Extras → "GRUB Recovery Entries").
  Installed as the first step of Install All, and managed at any time from
  Extras → "GRUB Recovery Entries". Two extra entries appear in the GRUB menu,
  emitted by a `/etc/grub.d/42_bc250-recovery` script so grub-mkconfig
  regenerates them on every `update-grub` — including the ones a SteamOS
  update triggers — and they always track the current kernel: *"HDMI21-DSC
  patch OFF"* boots with `amdgpu.bc250_hdmi21=0` for displays that stay dark
  with the Combined Fix DSC/PCON patch; *"REVERT TOOLKIT"* boots with
  `bc250.revert_all=1`, runs a full unattended toolkit revert (GRUB params,
  services, patched amdgpu.ko override — falls back to a self-contained
  emergency revert if the toolkit folder is gone) and reboots into stock
  config. The same script emits `set timeout`/`timeout_style` so the menu is
  shown for 1 s at boot by default — SteamOS hides the menu (`00_header`
  hardcodes `timeout=0` and its `steamenv_init` ignores `GRUB_TIMEOUT`, so on
  hardware without the Deck's "..." button the menu never appears). Menu
  visibility and timeout are user prefs stored in
  `~/.bc250-toolkit/recovery-menu.conf`, parsed by the grub.d script at
  grub-mkconfig time; the Extras submenu toggles the menu on/off and changes
  the timeout (1–30 s). (SteamOS uses GRUB, not BLS — `/boot/loader/entries`
  does not exist and the module set ships no `blscfg` — so the entries are
  plain menuentries, not BLS `.conf` files.)
- **Fixed:** `GRUB_CFG` was hardcoded to `/boot/grub/grub.cfg`, which does not
  exist on SteamOS (its `update-grub` writes `/efi/EFI/steamos/grub.cfg`). The
  missing-module prune and the boot-hang repair read and patched the wrong file
  and were silent no-ops. The path is now detected.
- **Added:** `start.sh --revert-all` non-interactive flag (used by the recovery
  entry; `AUTO=1`, errexit disabled so one failed component can't abort).
- **Fixed:** `print_warning` was called in several places but never defined.

- **Fixed:** GRUB boot hang on SteamOS 3.9.x — `error: file
  '/boot/grub/x86_64-efi/efi_uga.mod' not found` followed by `Press any key to
  continue...`, which on a keyboard-less console hangs boot forever. Newer GRUB
  builds emit `insmod efi_uga` unconditionally for EFI, but Valve's pruned
  module set doesn't ship `efi_uga.mod`. The toolkit now writes
  `GRUB_VIDEO_BACKEND=efi_gop` to `/etc/default/grub` (persisted across SteamOS
  updates) so every future `grub-mkconfig` only loads `efi_gop`, and comments
  out any `insmod` line in `grub.cfg` that references a module missing from
  `/boot/grub/*-efi` — repairs existing configs and covers modules
  `GRUB_VIDEO_BACKEND` doesn't control. Applied automatically on Install All
  and on the post-update re-apply pass; also available manually under
  Extras → "Fix GRUB Boot Hang".

## v1.9.3 — 2026-09-15

- **Changed:** Display DSC + HDMI 2.1 PCON patches replaced with the upstream
  (TeleBooth) versions, now gated behind a single kernel parameter
  `amdgpu.bc250_hdmi21` (on by default; `amdgpu.bc250_hdmi21=0` restores an
  unpatched kernel path-for-path). The two patches are applied as one unit by
  the Combined Fix — the previous separate "DSC Enable" and "DSC PCON HDMI 2.1"
  checklist entries are now a single option. Needs a DP→HDMI 2.1 adapter; a
  native DisplayPort monitor is unaffected. If the display stays dark after
  installing, boot with `amdgpu.bc250_hdmi21=0` — no rebuild needed.
- **Changed:** Both patches adapted to Valve's SteamOS kernel
  (7.2.4-valve1-1-neptune-72) and verified to apply with zero fuzz, in order
  (PCON first, then DSC, which depends on the config field the PCON patch adds).
- **Changed:** FSR4 default bridge is now the BC-250 fork's RC10 (4.1.1r10),
  which trims cold shader compilation setup time (no FPS change). The toolkit
  pulls it through the MastaG Proton packages; help text updated to RC10.
- **Fixed:** `amdgpu.cs_legacy_8core_metrics=1` is no longer offered blindly on
  kernel 7.x. The toolkit now reads `/sys/class/dmi/id/bios_version` and decides:
  a stock BIOS (`P3.00`) needs the legacy 8-core telemetry layout, while a modded
  BIOS (the current community BIOS carries the SMU telemetry patch) does not — and
  if the parameter is already in GRUB on a modded board, the toolkit offers to
  remove it. On the patched firmware the legacy decode makes most per-core
  temperatures read 0, which is what several community users hit after install.
- **Docs:** added `docs/dsc-hdmi21-pcon.md`; the deprecated YCbCr 4:4:4 FRL doc
  now points at it.

## v1.9.2 — 2026-09-15

- **Fixed:** Dual-output audio (option 12) upgraded to MastaG v0.14. E-AC-3
  removed entirely (helper binary, systemd service, and all WirePlumber arbiter
  code paths), matching upstream. AC-3 is now the only encoded mode.
- **Fixed:** Intermittent audio sync loss and clipping during AC-3 playback —
  restored upstream timing parameters (`switch-delay-ms` 500→1000,
  `api-alsa-start-delay` 1024→1536, `startup-settle-ms` 1000→1500) that were
  too aggressive in v0.13 and could cause EBUSY races on `hw:Generic,3`.
- **Fixed:** Combined Fix (option 10) exiting silently when build tools
  (`make`/`gcc`/`patch`) were missing — now auto-installs `base-devel` and
  shows the diagnostic log + support instructions on failure instead of a
  silent exit.
- **Changed:** AC-3 bitrate references updated from 448 to 640 kbps (the ALSA
  config already used 640). Installer no longer requires `ffmpeg`/`aplay`/`dd`
  (only needed for the removed E-AC-3 path).

## v1.9.1 — 2026-09-13

- **Added:** `proton-cachyos-slr-bc250` Proton variant (CachyOS in Steam Linux
  Runtime) for anti-cheat games (EAC/BattlEye) — option 3 in the FSR4 Proton
  menu.
- **Added:** Decky plugin "BC-250 FSR4 Launch Options" — Quick Access Menu
  panel with one-tap copy of FSR4/OptiScaler launch options. Option 4 in
  the FSR4 Proton menu (menu 13).
- **Added:** `PROTON_OPTISCALER_NAME` and `BC250_OPTISCALER_EXTRA` launch
  options documented in the post-install prompt (DLSS/Reflex spoof via
  `Spoofing.Dxgi=true`).
- **Fixed:** AIC8800 WiFi driver compilation on kernel 7.2 — updated 9
  cfg80211_ops signatures (`net_device*` → `wireless_dev*`), fixed
  `ieee80211_mgmt` anonymous union access in TDLS, replaced `strncpy` with
  `memcpy`, fixed `-Wrestrict` warnings in platform/compat files.
- **Changed:** Default FSR4 upscaler is now `fsr411f` RC9 (no explicit
  `PROTON_USE_OPTISCALER` needed); `signed` option uses AMD's signed FSR4
  build.
- **Changed:** Audio-fix patches reorganized — removed obsolete YCbCr 4:4:4,
  VRR, ALLM, FRL hot-plug, and DP audio clock patches (no longer needed
  since DSC + PCON HDMI 2.1 patches supersede them). Added
  `bc250-dcn201-dsc-enable` and `bc250-dcn201-pcon-hdmi21` patches based on
  the DCN/DSC register investigation by [alex-reid](https://gist.github.com/alex-reid/b55328c246ade7baef8566fb2cadea9b).

## v1.9.0 — 2026-09-12

- **Added:** FSR4 Proton install/revert (menu 13/13R) — downloads MastaG's
  pre-built Proton to the home partition (avoids SteamOS root space
  limits), three variants: GE, Native, and SLR (Steam Linux Runtime for
  EAC/BattlEye anti-cheat compatibility).
- **Added:** OpenLinkHub as an optional Extras menu item — Corsair iCUE
  LINK Hub control (RGB, fans, AIO) via web UI, with persistence after
  SteamOS updates.
- **Added:** VRR VTEM on TMDS kernel patch for HDMI 2.1 VRR support.
- **Added:** FSR4 V3+ Mesa patches (0006-0009) to both mesa and
  mesa-native-mesh series.
- **Added:** SteamOS 3.9 / kernel 7.x minimum version check — warns users
  on older SteamOS builds to update to beta preview or use toolkit v1.7.3.
- **Changed:** Dual-audio simplified to AC3-only (MastaG v0.13) — E-AC3
  (Dolby Digital Plus) removed for stability.
- **Changed:** AC-3 bitrate bumped from 448 kbps to 640 kbps (ATSC A/52 max).
- **Changed:** VRR and ALLM now visible in the combined fix checklist on
  all kernel versions (previously gated to kernel < 7).
- **Changed:** Combined fix patch menu reorganized with grouped descriptions;
  PCON FRL Hotplug and YCbCr 444 marked as experimental.
- **Changed:** DP spread spectrum patch auto-skipped for kernel >= 7.2
  (upstreamed).
- **Fixed:** CPU core unlock now accepts non-standard CPU masks (e.g.
  0xB7) instead of aborting — the SMU write sets all 8 bits regardless.
  Core unlock is also non-fatal in Install All, so GPU CU unlock and other
  steps proceed even if it fails.
- **Fixed:** YCbCr 4:4:4 patch hunk misapplying inside
  `dm_validate_stream_and_context` — added missing `do {` context line.
- **Fixed:** Dual-audio revert now restores stock WirePlumber and
  alsa-card-profiles (was breaking AC-3 Surround option 11 after
  uninstalling dual audio).
- **Fixed:** Combined revert now cleans all GRUB params and modprobe
  configs added by install (freesync_pcon, hpd_debounce,
  cs_legacy_8core_metrics, ycbcr444, legacy EDID).
- **Fixed:** ALLM DP-connector patch now guarded with `WITH_ALLM` — was
  unconditionally applied (bug).
- **Fixed:** Missing `audio_fix_remove_hpd_debounce_grub_param` function
  added (was referenced but never defined).

## v1.8.5 — 2026-09-06

- **Added:** E-AC3 (Dolby Digital Plus / DD+) support in dual-output audio,
  updated to MastaG v0.12 — requires BIOS audio mode set to HDA.
- **Fixed:** E-AC3 stereo sources playing only from the center channel —
  channel order now matches FFmpeg native 5.1 layout (FL FR FC LFE RL RR)
  and the pan filter is removed.
- **Fixed:** ~1 second audio delay in E-AC3 mode — ALSA playback buffer
  reduced from default (~300-500 ms) to 60 ms via `--buffer-time=60000`.
- **Changed:** Dual-audio configs adapted for SteamOS persistent `~/.config/`
  paths and gamescope-friendly sink names (`dolby_digital_ac3`,
  `dolby_digital_plus`).

## v1.8.4 — 2026-09-05

- **Added:** BC-250 Dual-Output Audio (MastaG v0.8) — WirePlumber-native AC3
  (Dolby Digital 5.1 @ 448 kbps) + HDMI with hotplug guard. Requires
  WirePlumber 0.5.17 (bundled in the toolkit). Selectable as a manual install
  option alongside the existing AC-3 Surround Encoding.
- **Added:** Boot 1440p120 option in the combined install checklist — sets
  `video=DP-1:2560x1440@120` in GRUB so the display boots at 1440p@120.
- **Added:** Individual patch selection via `--no-*` flags for the combined
  kernel build (e.g. skip VRR, ALLM, or YCbCr 444 independently).
- **Added:** EDID override for HDMI 2.1 PCON (Samsung Q80A) — injects
  HF-VSDB with FRL 48 Gbps, VRR 48-120, ALLM when the PCON dongle doesn't
  pass it through.
- **Added:** Gamescope session profile + `allm_mode` GRUB parameter for
  BC-250.
- **Changed:** Mesa build overhauled — 32-bit support fixed, gallium
  drivers restored, video codecs disabled, Mesa 26.2.2 with MastaG's
  rebased patch series. FSR4 V3 patch updated to hardware bissection result.
- **Changed:** YCbCr 4:4:4 checklist item renamed to "YCbCr 444" (colons
  broke `pick_items`). Force params now activated via modprobe.d when the
  patch is selected.
- **Fixed:** AC3 sink now visible in Steam Game Mode audio settings
  (`node.virtual=false`, `device.class=sound`).
- **Fixed:** ALLM properties now attached to DP connectors for BC-250 PCON.
- **Fixed:** Boot mode revert added to revert paths (10R + Revert All).
- **Fixed:** Old AC-3 surround-profile.conf and hdmi-ac3.conf leftovers
  cleaned up during dual-audio install.
- **Fixed:** Dual-audio persistence after reboot — `dual_audio` now included
  in `reapply_installed_components` so the toolkit re-installs it if the
  rootfs loses the files.
- **Removed:** E-AC3 (Dolby Digital Plus) support from dual-audio — only
  AC3 (Dolby Digital) is retained for stability.

## v1.8.3 — 2026-09-01

- **Fixed:** Duplicate `DC_NO_DP_LINK_BANDWIDTH` case label in the YCbCr 4:4:4
  patch caused a fatal compile error (`duplicate case value`). This affected
  all users building from the v1.8.2 release.
- **Fixed:** `force_ycbcr444=1` no longer forces 4:4:4 unconditionally — it now
  only applies when FRL is negotiated for the mode. This fixes sync instability
  in gamescope at resolutions other than 1440p120 (e.g. 4K60, 1080p).
- **Changed:** Default modprobe config now only enables `dcfeaturemask=0x402`
  (FRL). `force_ycbcr444=1` and `force_min_bpc=10` are no longer set by
  default — the driver auto-negotiates pixel encoding and color depth per
  mode. This fixes gamescope color range changes (auto → full) causing sync
  loss, and oversaturated colors from conflicting with gamescope's BT2020_RGB
  colorimetry. The module params remain available for advanced manual use.

## v1.8.2 — 2026-08-31

- **Added:** AIC8800DC/DW `legacy-mcu1` WiFi profile for older adapters reporting
  `chip_id=7, chip_mcu_id=1` (e.g. Tenda W311MI WiFi 6 USB). Uses pinned pre-SDK-V5/V3
  driver and firmware validated upstream. Opt-in via Extras → AIC8800 → L.
- **Added:** Automatic `a69c:5721` virtual-disk ejection for Tenda AIC8800DC adapters
  that re-enumerate as WiFi device `2604:0013`.
- **Fixed:** SteamOS update persistence now records the selected AIC8800 profile,
  preventing the D80 profile from overwriting a working legacy-MCU1 installation.
- **Fixed:** CPU Governor install no longer fails on SteamOS Main branch when
  `python-pipx` is unavailable via pacman — now falls back to `pip3 install pipx`.
- **Fixed:** Telemetry prompt (`cs_legacy_8core_metrics=1`) now appears during
  manual Combined Fix install on kernel 7.x. Previously it was skipped because
  `nproc` returned only enabled cores (Core Unlock may not be applied yet).
- **Fixed:** YCbCr 4:4:4 deep color patch is now skipped on kernels < 7.x
  (it was written for 7.2 only and caused a fatal build error on 6.18).
- **Fixed:** Three compile errors in the YCbCr 4:4:4 patch (malformed hunk
  headers, `DC_LOG_DC` used in a file without `DC_LOGGER`, unmatched brace,
  duplicated `do {`).

## v1.8.1 — 2026-08-30

- **Added:** **DP-HDMI YCbCr 4:4:4 deep color + HDMI 2.1 FRL** support for
  PCON dongles (e.g. Ugreen CH7218). The patched amdgpu.ko now includes:
  - `amdgpu.force_ycbcr444=1` — forces YCbCr 4:4:4 pixel encoding on DP-HDMI
    PCON outputs (stock driver only sends RGB over DP).
  - `amdgpu.force_min_bpc=10` — floors color depth at 10-bit minimum,
    preventing silent 8-bit fallback during bandwidth validation.
  - `amdgpu.dcfeaturemask=0x402` — enables DC_FRL_MASK (HDMI 2.1 FRL) which
    is disabled by default in kernel 7.2.
  - CH7218 PCON quirk — restores FRL 48 Gbps capability when the dongle
    reports a malformed downstream port topology.
  - `dp_hdmi21_pcon_support=true` on DCN201 (Van Gogh) — was missing in the
    stock kernel, preventing FRL capability parsing.
  - Deep color from HDMI CTA EDID flags (`edid_hdmi_ycbcr444_dc_modes` /
    `edid_hdmi_rgb444_dc_modes`) instead of generic `display_info.bpc`.
- **Added:** Toolkit prompt for YCbCr 4:4:4 + FRL at the end of the Combined
  Fix installation (creates `/etc/modprobe.d/amdgpu-ycbcr444.conf` and
  rebuilds initramfs automatically).
- **Added:** Documentation at `docs/dp-hdmi-ycbcr444-frl.md` with bandwidth
  tables and troubleshooting guide.
- **Result:** With a CH7218 PCON dongle and a deep-color-capable TV,
  **1440p@120 12-bit YCbCr 4:4:4** and **4K@60 12-bit YCbCr 4:4:4** are now
  possible. 4K@120 4:4:4 is limited by DP 1.4 bandwidth (25.14 Gbps).
- **Fixed:** `compgen -G` crash in `audio_fix_ensure_mkinitcpio_preset` on
  kernel 7.x — no `linux-neptune-6*.preset` exists, causing non-zero exit
  under `set -euo pipefail` and aborting the Combined Fix installation.
- **Fixed:** Three additional `pipefail`-prone pipe patterns hardened with
  `|| true` (grep|head in AUR cache cleanup, pacman|head in headers
  detection, ls|head in BE200 firmware extraction).
- **Changed:** Rewritten READMEs with categorized features, new components
  (BE200, DS5 Chord Config, HPD debounce, CU/WGP Live Manager), full
  Troubleshooting section, and professional Support section.

## v1.8.0 — 2026-08-29

- **Added:** Support for **SteamOS 3.10 with kernel 7.2** (Valve Neptune).
  The combined fix now detects the kernel version and selects the correct
  patch variants automatically. To update to SteamOS 3.10 / kernel 7.2,
  enable Developer Mode in Settings → System → Developer Mode, then enable
  Advanced Update Channels and switch the update channel to **Main**.
- **Added:** New telemetry-cache patch for kernel 7.2 (from MastaG's
  linux-cachyos-bc250) with 8-core telemetry support and tunable
  gfxclk/activity cache parameters.
- **Added:** On kernel 7.x with 8 cores unlocked, the toolkit now prompts
  to add `amdgpu.cs_legacy_8core_metrics=1` to GRUB if running a stock BIOS
  (no SMU telemetry patch), preventing GPU temperature from reading as 0.
- **Changed:** VRR and ALLM patches are automatically skipped on kernel 7.x
  — the 7.2 kernel already has functional VRR upstream, so these patches
  are no longer needed.
- **Fixed:** `bfd.h` and other stripped headers are now restored by
  `ensure-build-prereqs.sh` using `pacman --overwrite '*'`, fixing objtool
  build failures on kernel 7.2.
- **Fixed:** `blake2b_generic` module name in the steam-deck mkinitcpio
  hook is patched to `blake2b` on kernel 7.x (renamed upstream), fixing
  initramfs rebuild errors.
- **Fixed:** NCT6686/87 hardware detection no longer depends on `outb`/
  `inb` (not available on SteamOS) — uses sysfs, ACPI, modprobe probe, and
  dmesg fallbacks instead.
- **Removed:** Legacy EDID cleanup option from the combined fix menu (no
  longer relevant for current installs).

## v1.7.4 — 2026-08-27

- **Added:** VRR (Variable Refresh Rate) and ALLM (Auto Low Latency Mode)
  support for DP-to-HDMI PCON adapters — enables **4K120 VRR over HDMI**
  on displays like Samsung QN80A and LG C3 OLED when using a DP-to-HDMI
  cable with a PCON chip (e.g. CH7218). The patched `amdgpu.ko` now
  includes:
  - **Software AMD VSDB parsing fallback** (`parse_amd_vsdb_cea_direct`):
    parses the AMD Vendor Specific Data Block directly from the CEA
    extension block without relying on DMUB firmware, so FreeSync
    capabilities are detected even when the DMUB parser fails (common
    with PCON HDMI connections).
  - **LFC-aware VRR range extending** (`extend_range_from_vsdb`):
    replaces the old `compare_ranges` logic. Always extends the upper
    refresh rate limit, but only extends the lower limit when the
    current minimum disables LFC (Low Framerate Compensation), avoiding
    blanking on displays where the manufacturer adjusted VRR min after
    release.
  - **ALLM via DP** (`bc250-allm-via-dp.patch`): forces
    `content_type=GAME` on the display stream when the sink reports
    ALLM support in its EDID, letting the PCON generate HF-VSIF
    autonomously to trigger the TV's Game Mode.
- **Added:** Toolkit now prompts to add `amdgpu.freesync_pcon_allow_all=1`
  to the GRUB command line after installing the audio fix (or combined
  fix), and offers to remove it on revert. This kernel parameter is
  required for VRR to work over PCON adapters.
- **Removed:** Legacy EDID patching system (`patch_edid_vrr.py`) and all
  related manual EDID firmware injection. The toolkit now cleans up any
  existing EDID firmware binaries (`/lib/firmware/edid/*.bin`) and
  `drm.edid_firmware=` GRUB entries at the start of the audio fix
  install, ensuring the display's **native EDID** is used. This works
  for any TV brand (Samsung, LG, Sony, etc.).
- **Note:** Users who previously had VRR issues with DP-to-HDMI PCON
  cables (see [bazzite#4532](https://github.com/ublue-os/bazzite/issues/4532))
  should update their PCON adapter firmware and reinstall the audio fix.
  The VRR range is now read correctly from the native EDID (e.g.
  VRRmin 40 Hz – VRRmax 120 Hz on LG C3).

## v1.7.3 — 2026-08-24

- **Fixed:** Pacman keyring auto-repair now works in **all locales** (Spanish,
  Portuguese, Ukrainian, etc.) — all pacman/AUR commands are forced to
  `LC_ALL=C` so error detection matches English strings regardless of the
  user's system language. Previously, localized error messages (e.g.
  `depósito de claves` in Spanish) were never matched, causing Install All
  to fail without attempting the automatic keyring repair.

## v1.7.2 — 2026-08-24

- **Fixed:** Pacman keyring errors in non-English locales (Ukrainian/Russian)
  are now detected and auto-repaired — Install All no longer fails when the
  system locale produces error messages like `в'язка ключів недоступна`.
- **Fixed:** Verify My Setup no longer hangs after the CPU Core Unlock line —
  the `bc250memcfg` binary call now has a 5-second timeout.

## v1.7.1 — 2026-08-23

- **Fixed:** Mesa 26.2.0-rc3 tarball is now vendored in the repo — the
  build no longer fails when `archive.mesa3d.org` is unreachable.
- **Changed:** Menu reorganized — removed standalone DP Audio (old 7) and
  GFX1013 (old 11) options since both are already included in the Combined
  Audio+GFX1013 install. Install All now includes AC-3 Surround as the
  final step.

## v1.7.0 — 2026-08-22

- **Improved:** GPU activity telemetry now uses `amdgpu_fence_count_emitted`
  (32 samples) instead of `GRBM_STATUS` polling — GRBM_STATUS reads all-ones
  on Cyan Skillfish, so `gpu_busy_percent` was unreliable. Fence count is the
  same signal that backs fdinfo `drm-engine-gfx` accounting.
- **New:** `cs_metrics_cache_ms` module parameter (25 ms default) for bulk SMU
  metrics refresh caching, matching MastaG's implementation.
- **Changed:** Cache defaults (`cs_gfxclk_cache_ms`, `cs_activity_cache_ms`)
  reduced from 100 ms to 25 ms for more responsive telemetry.
- **Changed:** Telemetry and tunable-cache patches consolidated into a single
  patch file (`bc250-cyan-skillfish-telemetry-cache.patch`) — simplifies the
  build and ensures correct patch ordering.
- **Internal:** Mesa FSR4 V3 patch (0005) updated with upstream commit header;
  no code changes, no Mesa rebuild required.

## v1.6.0 — 2026-08-22

- **New:** Intel BE200 Wi-Fi 7 firmware installer added to the Extras
  menu — downloads and installs the BE200 firmware so the card is
  recognized without a full kernel rebuild.
- **New:** ALLM-via-DP patch added to the audio-fix build — sends AVI
  infoframe with `content_type=Game` over DP SDP to DP-to-HDMI PCONs
  (e.g. CH7218) in Source Control Mode, enabling the PCON to autonomously
  generate HDMI Forum VSIF with ALLM. Also enables PCON Source Control
  Mode and HDMI Link via DPCD. Note: ALLM activation depends on PCON
  firmware support; the CH7218 with firmware Dp6.0.30 does not appear to
  generate HF-VSIF autonomously yet.
- **Fix:** amdgpu build now retries with `-j1` if GCC 15.x hits an
  internal compiler error (ICE) during parallel build.

## v1.5.0 — 2026-08-21

- **New:** DS5 Bridge PS Button fix — patched `hid-playstation.ko`
  that exposes `BTN_MODE` for the DS5-Linux-Bridge, enabling Steam/Gamescope
  chord combos (PS+Cross=QAM, PS+Triangle=Steam overlay) with a custom
  Steam chord VDF config.
- **New:** Mesa/RADV patches updated from MastaG's latest (Aug 2026) —
  compute queue fix, mesh/task shaders, taskmesh queries, and opt-in
  `RADV_GFX103=1` GFX10.3 promotion all refreshed.
- **New:** FSR4 V3 deferred SDot hybrid (from dmorazasanchez/bc250-fsr4)
  replaces the old V2 selective sdot — adds `iadd(0,SDot)` fusion, MAD24
  chains, and a dense SDot pre-pass for better INT8 throughput.
- **New:** Native mesh shader option (from lonewolf0622) — MESH-only
  shaders on GFX10 without GFX10.3 spoofing. Selectable at install time
  alongside the existing MastaG mesh/task approach.
- **New:** VRR EDID patch for FreeSync over DP→HDMI PCON — zeros HDMI
  VTEM to prevent flickering, adds AMD VSDB v1 for FreeSync SPD.
- **Fixed:** EDID detection on sysfs — `[[ -s ]]` reports size 0 for
  sysfs files; switched to `wc -c` so the VRR EDID patch works.

## v1.4.0 — 2026-08-19

- **New:** SMU SCLK range widened to 350–2230 MHz (from MastaG's kernel
  patch set), allowing userspace governors to drive the full clock range.
- **New:** FSR4 dp4a reassociation optimization now uses a selective
  approach — avoids catastrophic register spilling in pathological
  shaders while keeping the performance win on most kernels.
- **New:** HDMI AC-3 encoding implementation guide for other operating
  systems (documents the ALSA a52 plugin + PipeWire approach).
- **Fixed:** Xbox adapter (xone-dkms) install now detects and installs
  the correct kernel headers package before building the DKMS module.
- **Removed:** GFX clock gating (`--cg`/`--cg-unvalidated`) flags and
  patches removed from the combined fix — the feature was experimental
  and unvalidated on BC-250 hardware.

## v1.3.1 — 2026-08-17

- **Fixed:** AC-3 Surround install/revert now works correctly when the
  toolkit is run via `sudo`. PipeWire and WirePlumber commands are
  executed in a separate user-session script (`ac3-user-setup.sh`) as
  the real user, fixing card detection failures and hangs that occurred
  when `pactl`/`systemctl --user` were called as root.
- **Fixed:** WirePlumber config corrected to use `api.acp.disable-pro-audio`
  instead of `api.alsa.use-acp`, matching Valve's working valve-fremont
  hardware profile. The previous setting prevented the `hdmi-ac3.conf`
  profile set from loading, leaving only generic `on`/`off` profiles.
- **New:** AC-3 Surround status now shown in "Verify My Setup" (option V)
  with a dedicated Audio section showing whether AC-3 is installed and
  whether the profile is currently active.
- **Changed:** Toolkit logs (trace, run, error, diagnostic) now saved in
  `<toolkit-dir>/logs/` instead of `~/.bc250-toolkit/logs/`. Error logs
  are still copied to the Desktop on failure.

## v1.3.0 — 2026-08-17

- **New:** HDMI AC-3 Surround Encoding — enables real-time Dolby Digital
  5.1 encoding over HDMI/DisplayPort via eARC. Previously impossible on
  SteamOS with the BC-250 because the hardware profile that loads the
  AC-3 audio profiles was never triggered (the BC-250's DMI identifies
  as "AMD BC-250" instead of Valve's "OEM F7F"). This installs a udev
  rule and WirePlumber config that activates the built-in `hdmi-ac3.conf`
  profile set, giving a 5.1 sink that encodes all audio to AC-3 via the
  native ALSA `a52` plugin. Works with any active DisplayPort-to-HDMI
  adapter (not brand-specific). Zero added latency, ~1-2% CPU overhead.
  Stereo content is automatically upmixed to 5.1. The sink stays active
  for 1 hour after the last sound to prevent the receiver from falling
  back to PCM. After installing, select "HD-Audio Generic Digital Surround
  5.1 (HDMI/AC3)" in the KDE audio device settings (Desktop Mode) to
  activate Dolby Digital output. Available as menu option 13/13R.

## v1.2.2 — 2026-08-16

- **Fixed:** Mesa build failure on some SteamOS systems — missing build
  dependencies (`zstd`, `glslang`, `python-yaml`) are now installed
  automatically, and the `--needed` flag was removed so pacman
  force-reinstalls packages whose `.pc` files and headers were stripped
  from the SteamOS image.
- **Fixed:** Post-install verification now checks that critical pkgconfig
  files are actually present before attempting the Mesa build.

## v1.2.1 — 2026-08-16

- **Fixed:** Audio stuttering under high load — GRBM polling reduced from
  32 to 16 samples and cache window increased from 25ms to 100ms, cutting
  CPU overhead 8x (from ~6.2% to ~0.78%).
- **Fixed:** Patch application failure on SteamOS 3.8.16 — added `--fuzz=3`
  to all patch commands for greater tolerance of line number offsets.
- **Fixed:** AUR package installation failure in Portuguese locales —
  validity-check errors are now detected as retryable network errors,
  with automatic cache cleanup before retry.
- **Fixed:** Corrected MastaG repository URL in credits.

## v1.2.0 — 2026-08-15

- **New:** Combined Audio + GFX1013 install option — builds both fixes in a
  single kernel module, saving time and avoiding duplicate reboots.
- **New:** Updated GPU telemetry with 100ms cache and 16-sample GRBM polling
  for responsive frequency and activity reporting without audio stuttering
  under high load. Includes full telemetry mode (opt-in via `pp_dpm_socclk`)
  and 8-core hybrid metrics support.
  Based on [MastaG's BC-250 telemetry patch](https://github.com/MastaG/linux-cachyos-bc250).
- **New:** Defensive TTM NULL-page guard — prevents kernel panic on partial
  GPU memory allocation cleanup. Always applied, no configuration needed.
  Based on [MastaG's amdgpu TTM patch](https://github.com/MastaG/linux-cachyos-bc250).
- **New:** Optional KFD runlist flush workaround for ROCm/compute users
  (opt-in via `amdgpu.bc250_flush_by_runlist=1`).
  Based on [MastaG's KFD flush patch](https://github.com/MastaG/linux-cachyos-bc250).
- **Improved:** +20-25% GPU compute performance in async compute workloads
  (e.g. Cyberpunk 2077) thanks to the GFX1013 compute queue fix.
- **Improved:** FSR 4 shader performance — the INT8 dot-product optimization
  (`imul24_relaxed`) is included in Mesa 26.2.0-rc3, giving ~42% fewer
  instructions and ~61% less latency in FSR 4 shaders. Just enable FSR 4 in
  your games — the driver is already optimized.
  Based on [dmorazasanchez/bc250-fsr4](https://github.com/dmorazasanchez/bc250-fsr4).
- **Fixed:** Mesa build compatibility across all glibc versions — the ETIME
  check now detects whether `_GNU_SOURCE` is needed and patches Mesa
  accordingly, preventing build failures on both older and newer glibc.
- **Fixed:** Patch application failure when upgrading from a previous version
  — the kernel header file is now properly reset before applying new patches.

### Credits

This release integrates patches from the BC-250 community:
- **MastaG** ([@MastaG](https://github.com/MastaG)) — GPU telemetry,
  TTM NULL-page guard, and KFD runlist flush patches.
- **dmorazasanchez** ([@dmorazasanchez](https://github.com/dmorazasanchez)) —
  FSR 4 INT8 dot-product optimization research for BC-250.
- **keyboardspecialist** ([@keyboardspecialist](https://github.com/keyboardspecialist)) —
  original BC-250 SteamOS fixes (ACPI, DP audio, WiFi).

## v1.1.5 — 2026-08-14

- **Fixed:** Mesa build still failed with `Could not get define 'ETIME'` on
  glibc 2.43 even after the v1.1.4 fix. The root cause: `cc.has_define()`
  calls `cc.get_define()` internally, so it throws the same error. The build
  script now patches the `get_define` prefix in `meson.build` to include
  `#define _GNU_SOURCE` — glibc 2.43 hides `ETIME` behind `_GNU_SOURCE`, and
  Meson's `get_define` only uses the prefix string (not the project's
  `pre_args`). This makes `get_define` find `ETIME=62` directly, avoiding
  both the error and any redefinition conflict.

## v1.1.4 — 2026-08-13

- **Fixed:** Mesa build still failed with `Could not get define 'ETIME'` on
  systems with GCC 15.x + glibc 2.43 (e.g. SteamOS 3.8.16). The root cause is
  that Meson 1.8.2's `cc.get_define()` errors out instead of returning an
  empty string when a define is missing, breaking Mesa's own ETIME fallback.
  The build script now patches Mesa's `meson.build` to use `cc.has_define()`
  (which returns a boolean) instead, so the fallback works as intended.

## v1.1.3 — 2026-08-12

- **Fixed:** Mesa build still failed with `Could not get define 'ETIME'` even
  with the v1.1.2 fix, because `-Dc_args` doesn't affect Meson's compiler
  checks. The fallback define is now exported via `CFLAGS` instead, which
  Meson's `cc.get_define()` actually respects.

## v1.1.2 — 2026-08-11

- **Fixed:** Mesa build step of the GFX1013 fix could fail during `meson setup`
  with `Could not get define 'ETIME'` on some glibc/GCC combinations (notably
  GCC 15.x). The build script now detects the missing define and injects a
  fallback (`-DETIME=ETIMEDOUT`) so configuration completes successfully.

## v1.1.1 — 2026-08-11

- **Fixed:** the GFX1013 fix (and the plain audio fix, which shares the same
  build step) could fail to install on some systems with a compiler error
  deep in an unrelated kernel build tool, unblocking the affected step in
  the build.

## v1.1.0 — 2026-08-09

- **New:** GFX1013 Compute Fix (menu option 11) — improves GPU compute
  performance and fixes games that wouldn't launch or ran incorrectly on the
  BC-250's GPU.
- Added a status line for the new fix on the main menu.
- The fix can be installed and reverted at any time from the menu.

## v1.0.5 — 2026-08-03

- **Fixed:** v1.0.4's full revert of `build.sh` to the 2026-08-01 state
  dropped the pristine-tree-reset step ahead of the patch stack, exactly as
  warned about at the time. This reintroduced the "tree has drifted" bug it
  had fixed: `fetch-sources.sh` reuses the vendored kernel tree across runs
  once it's at the right commit, so a file left in a state from a previous
  patch attempt could fail to either apply or reverse cleanly against the
  current patch text, aborting the build entirely. Hit in practice:
  `apply Cyan Skillfish GPU telemetry patch` failed with exactly that error
  on a real build attempt after the v1.0.4 revert. Manually reset the
  affected tree (`cyan_skillfish_ppt.c`) back to pristine to unblock the
  in-progress install, and reintroduced the reset step in `build.sh` —
  scoped only to the files the current two-patch stack touches
  (`cyan_skillfish_ppt.c`, `dcn201_clk_mgr.c`, `clk_mgr.c`), with no
  8-core-metrics patch application alongside it.

## v1.0.4 — 2026-08-03

- **Reverted:** `external/bc250-steamos/bc250-audio-fix/` (build system and
  patch set for the DisplayPort audio/video + GPU metrics fix) is reverted
  back to its exact 2026-08-01 state (commit `1e3b9f0`, the day the
  `bc250-detect` menu option was added), on top of v1.0.2's already-reverted
  `gfxclk.patch`. `bc250-cyan-skillfish-8core-metrics.patch` — added
  2026-08-02, entirely new that day — is removed; `build.sh` no longer
  applies it nor resets the vendored tree to a pristine checkout before the
  patch stack (also added 2026-08-02). `README.md` reverted to match. The
  net effect: only the DP audio/video clock patch, GC-activity telemetry,
  and the plain direct-SMU-query `gfxclk` patch remain, matching the last
  known state before the Robin 3.00 8-core metrics work and its follow-up
  regressions/fixes (v1.0.0 through v1.0.3) began. Verified the resulting
  two-patch stack applies cleanly against a fresh pristine checkout.

## v1.0.3 — 2026-08-02

- **Fixed:** `install_audio_fix()`'s `audio_fix_resolve_fullsha()` helper ran
  `git ls-remote https://github.com/Evlav/linux-integration.git` with no
  timeout to pre-resolve the running kernel's full 40-char commit SHA. On at
  least one occasion this call sent its HTTP/2 `git-upload-pack` request and
  then never received a response (confirmed reproducible: a plain HTTPS GET
  to the same URL returned instantly, but `git ls-remote` itself hung past
  30s), freezing the whole "Install All" resume flow indefinitely right
  after "Running patch-driver.sh...". The caller already tolerated a failed
  lookup gracefully (`|| true`, falling back to letting `fetch-sources.sh`
  resolve the commit itself via the GitHub REST API), but that fallback
  never got a chance to run because the blocking call itself never returned.
  Wrapped it in `timeout 15`.

## v1.0.2 — 2026-08-02

- **Reverted:** `bc250-cyan-skillfish-gfxclk.patch`'s range-validation
  wrapper (added in v1.0.0, partially patched in v1.0.1) is fully reverted
  back to the plain, unconditional direct SMU `GetGfxclkFrequency` query —
  the version confirmed working before v1.0.0. Field testing of v1.0.1
  showed GPU activity% recovering (as expected — that fix removed the
  whole-struct abort) but GFX clock MHz still stuck at 0 and GPU
  temperature still frozen: the fallback value used on a rejected/invalid
  clock reading, `metrics.Current.GfxclkFrequency` from the firmware's
  `SmuMetrics_t` table, is itself always stale/zero on this hardware — that
  unreliability is exactly why the direct SMU message query was introduced
  in the first place, so falling back to it was not a usable fix. Root
  cause of the temperature freeze together with the MHz-stuck-at-0 report
  needs further field investigation with this reverted baseline before any
  further attempt at gfxclk range validation.

## v1.0.1 — 2026-08-02

- **Fixed:** `bc250-cyan-skillfish-gfxclk.patch` (introduced in v1.0.0) made
  `cyan_skillfish_get_gpu_metrics()` return early — discarding the *entire*
  `gpu_metrics` readout (GPU temperature, GPU activity %, and all per-core
  CPU metrics, not just the clock) — whenever its own range-validated direct
  SMU GFX-clock query came back outside `CYAN_SKILLFISH_SCLK_MIN`/`MAX` or
  otherwise failed. In practice this made GPU load/temperature reporting go
  stale or show 0% at idle and only "catch up" once load pushed the clock
  back into range, which in turn kept the managed fan curve from ramping up
  in time and could let the board overheat under sustained load. The clock
  query failure now only falls back to the raw (unvalidated)
  `metrics.Current.GfxclkFrequency` for that one field; every other sensor
  in `gpu_metrics` keeps updating on every poll regardless.

## v1.0.0 — 2026-08-02

First numbered release. Adopts semantic versioning and GitHub Releases
(downloadable zip) instead of date-stamped versions and a `curl | bash`
one-liner.

- **Changed:** Distribution moved from a `curl`-piped `start.sh` one-liner /
  self-updating git clone to versioned GitHub Releases. Download the latest
  release zip, extract it, and run `start.sh` — see the Quick Start section
  in the README.
- **Removed:** Auto-update-on-every-launch (`git fetch origin main` +
  `reset --hard` at the top of `start.sh`). It silently discarded any local
  uncommitted changes on launch, which could wipe in-progress work. Updating
  the toolkit now means downloading the latest release zip. The standalone
  bootstrap (fetching the full repo when `start.sh` is run with no vendored
  `external/` assets present) is unaffected.
- **Added:** `bc250-cyan-skillfish-8core-metrics.patch` to
  `external/bc250-steamos/bc250-audio-fix`, vendored from
  [keyboardspecialist/bc250-steamos](https://github.com/keyboardspecialist/bc250-steamos)'s
  newer combined patch set. On Robin 3.00 BIOS + a fully unlocked
  8-core/16-thread topology (`CPU Core Unlock`), reads real per-core
  power/temperature/frequency for all 8 cores from the SMU's `PMSTATUSLOG`
  table via direct PCIe register access, instead of the firmware's stock
  `SmuMetrics_t` layout, which only ever carries 6 core entries — the
  previous audio-fix patch set silently duplicated/truncated per-core data
  on unlocked 8-core systems. Falls back to the stock 6-core `SmuMetrics_t`
  reporting (`-ENODEV`) on any other topology, so it's safe on unmodified
  6c/12t systems too. Note: the upstream patch file as published was
  truncated (missing closing braces) — hand-completed and verified to apply
  cleanly and produce syntactically valid C against this toolkit's vendored
  kernel tree before vendoring.
- **Changed:** `bc250-cyan-skillfish-gfxclk.patch` updated to upstream's
  newer version, which wraps the direct SMU GFX-clock query in range
  validation (discards readings outside `CYAN_SKILLFISH_SCLK_MIN`/`MAX`
  instead of propagating garbage values to `gpu_metrics`/hwmon).
- **Fixed:** `build.sh` reused a stale, already-patched kernel source tree
  across separate runs (`fetch-sources.sh` skips re-checkout once the tree
  is already at the running kernel's commit, by design, for speed). If a
  vendored patch's *content* changed between runs — as with the
  `gfxclk.patch` update above — the leftover file from a previous build
  could end up in a state that neither applied nor reversed cleanly against
  the new patch text, aborting with "tree has drifted". `build.sh` now
  resets the exact files its patch stack touches
  (`cyan_skillfish_ppt.c`, `dcn201_clk_mgr.c`, `clk_mgr.c`) to their
  pristine git-checked-out state before applying patches, on every run.

## Pre-1.0 history (dated releases)

### 2026-08-01

- **Added:** `RAM/VRAM Split` in `Install Manual` (`10`/`10R`) and `Install All`/`Revert All`. Vendors [fanoush/bc250_memcfg](https://github.com/fanoush/bc250_memcfg) (compiled locally at install time) to drop `UMA_SIZE` from the stock permanent 8192MB (8GB/8GB) split down to the documented 512MB minimum in the BC-250's battery-backed CMOS, freeing almost all 16GB of RAM at idle, and raises the kernel's dynamic VRAM ceiling via `ttm.pages_limit` in GRUB (~12GB) so 8GB+ VRAM games don't crash on the lower split. No modded BIOS needed; status now reports the live `UMA_SIZE`. Fixed two follow-up bugs: the build step now force-reinstalls `glibc`/`base-devel` when `gcc` can't actually compile a plain C program (headers can go missing/stripped on the SteamOS overlay even with `gcc` present), and the post-write CMOS readback comparison now strips `bc250memcfg`'s zero-padded output (`0512`) before comparing.
- **Added:** Optional auto-reboot for `CPU Core Unlock`. After a cold power-off, AGESA only re-reads the rewritten core presence mask on the *following* boot (not the one where the boot service re-applies it), so bringing the extra 2 cores back always costs one more reboot. Install now asks whether to trigger that mandatory second reboot automatically, storing the choice in `/etc/bc250-core-unlock.conf`; the boot service only ever auto-reboots right after a fresh mask write with cores still inactive, never on an already-unlocked boot, so a genuine enumeration failure can't turn into a reboot loop.
- **Added:** `Run bc250-detect` (`D`) in the Performance Profile Menu, to manually re-tune the CPU undervolt with custom frequency/voltage/temperature targets — useful after toggling `CPU Core Unlock`, since 6c/12t vs 8c/16t changes the CPU's power/thermal profile enough that a previously-tuned `scale` may no longer be optimal.
- **Fixed:** Status for `CPU Core Unlock` used to hardcode "6c/12t, SteamOS default" whenever the boot-time service wasn't installed, even though reverting only removes that service — the core presence mask itself (and therefore the live 8c/16t state) persists until an actual cold power-off. Status now checks the live core count in that case too.

### 2026-07-30

- **Added:** `CPU Core Unlock` in `Install Manual` (`9`/`9R`) and `Install All`/`Revert All`. Vendors [rw-r-r-0644/bc250-core-unlock](https://github.com/rw-r-r-0644/bc250-core-unlock), which writes the BC-250's core presence mask via an SMU mailbox message to enable its 2 disabled CPU cores (6c/12t → 8c/16t). No SteamOS-specific adaptation was needed — the upstream script only touches PCI config space and the existing GPU governor service. Since the write is volatile across a cold power-off, install adds a boot-time systemd service (`bc250-core-unlock.service`) that re-applies it on every start; status now reports the current core/thread count. ⚠ Experimental — see `external/bc250-core-unlock/README.md` for caveats (possible silicon binning, GPU clock reporting bug).
- **Changed:** `Install ACPI Fix` now fetches [mendesrr/bc250-acpi-fix-updated-8c](https://github.com/mendesrr/bc250-acpi-fix-updated-8c)'s SSDT-CST/SSDT-PST tables instead of bc250-collective's, since the community reported the original 6c-only tables misbehave once the extra 2 cores are unlocked. Existing installs auto-upgrade the next time the ACPI fix runs. `CPU Core Unlock` now installs/updates this ACPI fix transparently in the same run, with no extra confirmation, so both fixes are always applied together.
- **Changed:** Re-vendored `external/bc250-steamos/bc250-audio-fix` from upstream [keyboardspecialist/bc250-steamos](https://github.com/keyboardspecialist/bc250-steamos), which now also patches `cyan_skillfish_ppt.c` to query GFX clock directly from the SMU and add GPU utilization reporting (`bc250-cyan-skillfish-gfxclk.patch`, `bc250-cyan-skillfish-gpu-telemetry.patch`) — the community-reported fix for GPU clock/load metrics becoming inaccurate once the 2 extra cores are unlocked. `Install DP Audio/Video Fix` (Install Manual `7`) applies it together with the existing DisplayPort clock correction; not chained automatically into `CPU Core Unlock` since it rebuilds a kernel module, but `Install All` already runs it before the core unlock step. Also vendored the upstream `fetch-steamos-package.sh` helper (multi-channel SteamOS package discovery) and fixed a false-failure in this toolkit's own SIGPIPE workaround now that upstream fixed that bug independently.
- **Added:** `RAM/VRAM Split` in `Install Manual` (`10`/`10R`) and `Install All`/`Revert All`. Vendors [fanoush/bc250_memcfg](https://github.com/fanoush/bc250_memcfg) (compiled locally from source at install time) to write `UMA_SIZE=512` to the BC-250's battery-backed CMOS — the stock BIOS reserves a fixed 8192MB (8GB/8GB split) permanently for VRAM, and 512MB is the documented minimum floor, freeing nearly all 16GB of RAM at idle. Also raises the kernel's dynamic VRAM ceiling via `ttm.pages_limit` in GRUB (~12GB), since the default ceiling with a 512MB floor can be too low for games wanting 8GB+ VRAM. No modded BIOS needed; status now reports the live `UMA_SIZE`. Revert restores the stock 8192MB split and removes the GRUB override.
- **Fixed:** `nano` lost arrow-key navigation when editing the CPU/GPU config (Performance menu `F`/`E`) — the toolkit's `exec > >(tee ...) 2>&1` run-log redirection left `nano`'s stdout as a pipe instead of a real TTY, breaking ncurses keypad/cursor addressing. Both editors now talk to `/dev/tty` directly.

### 2026-07-26

- **Fixed:** One-click standalone bootstrap now repairs ownership of `~/.bc250-toolkit` before cloning as the desktop user, preventing `could not create work tree dir: Permission denied` after earlier root-owned runs.
- **Fixed:** Git self-updates run as the desktop user and repair checkout ownership first, preventing `dubious ownership`, `.git/FETCH_HEAD: Permission denied`, and IDE save prompts caused by root-owned repository files.
- **Fixed:** ZSWAP runtime enablement now persists across reboot through a systemd-tmpfiles rule on SteamOS kernels that ignore `zswap.enabled=1`; status also distinguishes configured-but-inactive ZSWAP.

### 2026-07-23

- **Added:** `Extras` option `Z` installs the prebuilt Toolkit SteamOS Control Decky plugin. It installs Decky Loader stable automatically when needed, copies the bundled plugin artifact, and restarts the loader without Node.js, pnpm, or a local build.
- **Added:** Pump Fan automatic, manual, and managed four-point curve controls for the BC-250 NCT sensor/PWM channel, plus optional LED bar effect controls when `steamos-led.service` is present.
- **Added:** SteamOS update persistence for the Toolkit SteamOS Control fan configuration and managed-fan service.
- **Improved:** The Decky interface separates Cooler and LED bar views, preserves unsaved slider changes during status polling, and disables Pump Fan controls when the required sensor/PWM channel is unavailable.

### 2026-07-20

- **Added:** `start.sh` now self-updates on every launch. When run from a git clone it fetches `origin/main` and hard-resets to the latest commit, re-executing if anything changed. When run as a standalone script it bootstraps the full repository into `~/.bc250-toolkit/bc250-steamos-real-toolkit` as before.
- **Removed:** The manual `Update Script` (`U`) menu option and `run_update_script()` function are no longer needed because updates happen automatically at startup.

  *(Both of these were reverted in v1.0.0 above — auto-update on launch turned out to be destructive to in-progress local changes.)*

### 2026-07-19

- **Added:** `start.sh` now self-bootstraps when downloaded standalone (e.g. the one-liner `curl` install). If the vendored `external/` assets are missing, it fetches the full toolkit repository into `${REAL_HOME}/.bc250-toolkit/bc250-steamos-real-toolkit` via `git` (with a `curl`+`tar` fallback) and re-executes from there.
- **Fixed:** `cpu_governor_setup()` now recreates the `bc250-smu-oc.service` from an existing `/etc/bc250-smu-oc.conf` when the vendored `bc250_smu_oc` repository is not present, preventing the `Unit bc250-smu-oc.service does not exist` failure.

### 2026-07-18

- **Changed:** AIC8800D80 USB WiFi/BT Driver moved from "Install All" / "Install Manual" to the `Extras` menu and now uses `A` (install) and `R` (revert). The driver no longer uses the vendor `steamdeck-setup.sh`; it builds and installs the AIC8800 modules, firmware, udev rule and usb_modeswitch data directly, WiFi-only.
- **Changed:** Community fixes repositories (`bc250_smu_oc`, `nct6687d`) and the main fixes repo are now vendored/cloned into `$SCRIPT_DIR/external/` instead of `~/.local/share/`, keeping assets local and cached. `.gitignore` now excludes generated kernel build artifacts inside `external/`.
- **Changed:** `Extras` menu option letters reordered alphabetically (`A`, `F`, `H`, `K`, `P`, `R`, `X`, `0`).
- **Added:** SteamOS update persistence. Toolkit tracks installed components in `${REAL_HOME}/.bc250-toolkit/installed-components`; enabling persistence in `Extras` (`P`) installs `bc250-toolkit-persist.service` and an `atomic-update` keep list. After a SteamOS update the toolkit re-installs lost components and restores saved configs.
- **Added:** Config snapshots for CPU/GPU overclock (`/etc/bc250-smu-oc.conf`, `/etc/cyan-skillfish-governor-smu/config.toml`) and CoolerControl (`/etc/coolercontrol`) that are restored automatically after re-apply.
- **Improved:** Runtime command visibility with concise `[context] starting...` / `[context] completed.` progress messages in `run_with_retry()` and `steamos_writable()` without cluttering output.
- **Improved:** Diagnostic error logs now include a full `set -x` trace and recent captured output.
- **Improved:** Network/download failures now prompt to `[R]etry` or `[A]bort`; prompts are skipped in unattended re-apply (`AUTO=1`) mode.
- **Improved:** `Install All` tracks completed steps and offers to resume from the last unfinished step on the next run.
- **Fixed:** Persistence install no longer starts `bc250-toolkit-persist.service` immediately (`enable` only), preventing a recursive re-apply hang.
- **Fixed:** AIC8800 WiFi/BT install failed with `Update persistence helper missing: /home/deck/tools/bc250/bc250-update-persistence.sh`. The toolkit now links the helper from the fixes repository into the expected location before running `steamdeck-setup.sh`.
- **Changed:** AIC8800 WiFi/BT Driver install and revert options in `Extras` are now grouped into a dedicated submenu.
- **Changed:** SteamOS Update Persistence enable and view options on the main menu are now grouped into a submenu (`E` / `V`).
- **Fixed:** Persistence list now auto-detects and records already-installed toolkit components so nothing is lost when enabling persistence after the fact.

### 2026-07-17

- **Fixed:** ZSWAP status menu showed "ZRAM off / ZSWAP on" even when `/sys/module/zswap/parameters/enabled` was `N` after reboot. The toolkit now enables ZSWAP at runtime immediately and only reports it ON when the runtime parameter is `Y`.
- **Changed:** Default swapfile size raised to 32G and default swappiness to 120 for both manual "Configure Swap" and the "Install All" flow.
- **Changed:** Main menu option 1 now reads "Install all necessary optimizations" in its description.
- **Improved:** Selecting `0` to exit now waits for Enter before closing, keeping the Konsole window visible.

### 2026-07-15

- **Fixed:** DisplayPort Audio/Video Clock Fix failing when the SteamOS kernel release contains only a short commit SHA. The toolkit now resolves the full commit through `git ls-remote` and passes it as `FULLSHA` to the community driver patch script, avoiding the GitHub API HTTP 422 error.
- **Fixed:** DisplayPort Audio/Video Clock Fix stopping during dependency extraction because the upstream `tar | sed | awk` pipeline exited early under `pipefail`. The toolkit now patches that compatibility issue before running the build.
- **Added:** A SteamOS update warning is shown on every launch and documented in both READMEs. Users are instructed to check toolkit status after every update and be prepared to reinstall components, especially on the Beta channel.
- **Improved:** Desktop-launched sessions now use `konsole --hold`, unhandled errors generate diagnostic logs, and error logs are copied to the Desktop when available.
- **Improved:** `sudo` is authenticated once at startup and its timestamp is refreshed during the session, so nested installers should not repeatedly ask for the password.

### 2026-07-14

- **Renamed** main script from `bc250-tollkit-steam-os-real.sh` (typo) to `start.sh`. Updated `TOOLKIT_RAW_URL` (self-updater) and install commands in both READMEs accordingly.
- **Fixed:** `[ERR] failed to read cyan_skillfish.gfx1013.mmSPI_PG_ENABLE_STATIC_WGP_MASK with umr` reported by users. `select_asic()` now tries to auto-detect the correct ASIC selector via `umr -lb` before giving up, covering boards where the default `cyan_skillfish.gfx1013` selector doesn't match.
- **Fixed:** `bc250-detect: command not found` when user already had CPU governor installed and chose not to reinstall (answered `n`). The script went straight to `cpu_governor_setup()` without adding the pipx bin dir to `PATH`. Fixed by always prepending `/root/.local/bin` and `/home/deck/.local/bin` at the top of `cpu_governor_setup()`.

### 2026-07-12

- **Fixed:** Menu 2 → option 9 (CU Unlock Live) was closing the entire toolkit when the user pressed `q` to quit the CU manager. Root cause: `bc250-cu-live-manager.sh` calls `exit 0` on quit, which propagated to the parent script. Fixed by running the sub-script in a subshell: `( bash "$CU_LIVE_MANAGER" )`.

### 2026-07-11 (2)

- **`game-save-sync`** has been extracted into its own standalone repository: [nonsteam-save-sync](https://github.com/rpf16rj/nonsteam-save-sync). It is no longer part of this toolkit. See that repo for installation and usage instructions.

### 2026-07-11

- Added an Xbox Wireless Adapter driver installer to **Extras**: installs `dkms`, `xone-dkms`, and `xone-dongle-firmware` via the AUR helper, blacklists conflicting drivers (`xpad`, `mt76x2u`), and loads `xone` automatically.
- Fixed the Community Fixes repo update aborting when a previous build left local artifacts (e.g. `amdgpu.ko.zst`) in the checkout.

### 2026-07-09

- Simplified and reorganized the whole menu: **Install All**, **Install Manual**, **Performance Profiles**, **Revert/Uninstall All**, and **Extras** (sensors, CoolerControl, HDMI-CEC), plus quick access to **Verify My Setup**, **Changelog**, **Update Script**, and **Help**.
- Added a built-in updater, a desktop shortcut created automatically on first run, and CPU mitigations + CU Unlock Live are now part of the one-click install/uninstall flow.
- Added Swap/ZRAM→ZSWAP tuning and HDMI-CEC / TV control.
- Fixed a bug that prevented the GPU governor's remote-control interface from working correctly.

### 2026-07-08

- Added sensor & fan monitoring for the BC-250's onboard chip, with optional full PWM fan control.
- Added CoolerControl integration for custom fan curves.
- Added the Community Fixes menu (ACPI power states, DisplayPort audio/video fix, AIC8800 WiFi/BT driver).
- Various installation reliability fixes validated on real hardware.

### 2026-07-06

- First public release: one-click Install All / Uninstall All, CU Unlock Live, performance profiles, automatic error logging, and automatic pacman keyring repair.
