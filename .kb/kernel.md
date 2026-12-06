<!-- tags: kernel, neptune, valve, version, amdgpu, module-params, vermagic, dkms -->
# SteamOS Kernel (Neptune)

## Current Kernel
- **Version**: 7.2.0-valve1-1-neptune-72 (as of 2026-09-01)
- **Source**: `/usr/src/linux-neptune-72` (headers only, no full source tree)
- **Build headers**: `/usr/lib/modules/$(uname -r)/build`
- **Kernel source for patching**: fetched by `fetch-sources.sh` from Valve's git

## Kernel 7.x vs 6.x
- Kernel 7.x already has HDMI 2.1 FRL/DSC patches upstream (Tomasz Pakuła series)
- VRR and ALLM patches are NOT needed on 7.x (already functional upstream)
- The toolkit's `install_combined_fix` skips VRR/ALLM patches on kernel ≥7
- Audio fix, GFX1013, telemetry, SCLK, TTM patches still needed on 7.x

## Module Parameters (amdgpu)
- `dcfeaturemask=0x402` — enables FRL only (set via modprobe.d, not GRUB)
- `force_ycbcr444=1` — force YCbCr 4:4:4 on PCON (STALE in GRUB, should be removed)
- `force_min_bpc=10` — minimum bpc floor on PCON (STALE in GRUB, should be removed)
- `freesync_pcon_allow_all=1` — allow VRR bypass for any PCON (set via GRUB)
- `hdmi_hpd_debounce_delay_ms=1500` — prevent spurious HPD on TV power cycling
- `cs_legacy_8core_metrics=1` — needed if stock BIOS (no SMU telemetry patch)
- `sched_hw_submission=4` — default
- `lockup_timeout=5000,10000,10000,5000` — default

## Why modprobe.d instead of GRUB for some params
SteamOS's `steamenv_boot` in GRUB filters unknown params from the kernel command
line. `force_ycbcr444` and `force_min_bpc` are custom module params not recognized
by steamenv_boot, so they must be set via `/etc/modprobe.d/amdgpu-ycbcr444.conf`
instead of GRUB_CMDLINE_LINUX_DEFAULT.

## GRUB Config
- **File**: `/etc/default/grub`
- **Regenerate**: `sudo update-grub` or `sudo grub-mkconfig -o /boot/grub/grub.cfg`
- **Boot chain**: EFI → steamcl.efi → GRUB → vmlinuz-linux-neptune-72
- **EFI partition**: `/esp` (nvme0n1p1), `/efi` (nvme0n1p3)
- **SteamOS bootconf**: `/esp/SteamOS/conf/A.conf` and `B.conf` (A/B partition scheme)

## mkinitcpio
- **Preset**: `/etc/mkinitcpio.d/linux-neptune-72.preset` (toolkit symlinks if missing)
- **Rebuild**: `sudo mkinitcpio -P`
- **EDID firmware**: must be in `/lib/firmware/edid/` BEFORE rebuilding initramfs
  so the firmware is included in the initramfs image
- **Read-only fs**: must `steamos-readonly disable` before writing to `/lib/firmware/`
  or `/etc/`, then `steamos-readonly enable` after

## Patches Applied on Top of Kernel 7.2
1. `bc250-dp-audio-clock-7.2.patch` — DP audio/video clock fix
2. `bc250-cyan-skillfish-telemetry-cache-7.2.patch` — telemetry cache for 7.2
3. `bc250-dp-audio-dm-ignore-ss.patch` — disable DP spread spectrum
4. `bc250-dp-hdmi-ycbcr444-deep-color.patch` — CH7218 quirk + YCbCr 4:4:4 + deep color
5. `bc250-vrr-pcon-freesync.patch` — VRR FreeSync fallback (NOT needed on 7.x, but harmless)
6. `bc250-allm-via-dp.patch` — ALLM via AVI content_type (NOT needed on 7.x, but harmless)
7. `bc250-ttm-null-page-guard.patch` — TTM NULL page guard
8. `bc250-sclk-range.patch` — SCLK range 350-2230 MHz
9. `bc250-kfd-flush-tlb-by-runlist.patch` — KFD flush TLB
10. `bc250-tunable-gfxclk-activity-cache.patch` — tunable gfxclk/activity cache
11. `bc250-pcon-frl-hotplug-preserve.patch` — preserve FRL config across hotplug
12. `0001-gfx1013-compute-*` — GFX1013 async compute patches
13. `bc250-cyan-skillfish-gfxclk.patch` — direct GFX clock query from SMU
14. `bc250-cyan-skillfish-gpu-telemetry.patch` — GPU utilization reporting

## Kernel 7.3 Port Status (SteamOS 3.10 Preview, 2026-11-18)

Dry-run against the exact running tree `7.3.1-valve3` (Evlav `7.3/integration`
@ `6fbfd992c8fe`, checked out at `external/bc250-steamos/valve-kernel-7.3` —
a git worktree of `bc250-audio-fix/valve-kernel-dot-git`).

**Valve reworked HDMI 2.1 in 7.3.1-valve2** (`[NOT-FOR-UPSTREAM] Full HDMI 2.1
VRR/FRL/ALLM Support`) and valve3 reverted an FRL-preservation change that
blanked TMDS sinks. CH7218 FreeSync allowlisting and PCON HF-VSDB VRR
fallback are already upstream there — do NOT carry MastaG 0017/0019.

Applies clean on 7.3.1: telemetry-cache-7.2 (build.sh now selects it for
`7.3.*` too — the generic variant FAILS), GFX1013 0001–0007+0009, TTM guard,
SCLK, KFD runlist flush, psp-ccp, dcn201-dsc-enable, dsc-debugfs-bpp.

Needs port (all fail on Valve's reworked HDMI context): dcn201-pcon-hdmi21,
pcon-frl-bpc-cap, ch7218-pcon-quirk, pcon-force-dsc,
cs-relink-after-long-blank (the last must also be reconciled semantically
with valve3's TMDS-blank fix — not just context-rebased).
0008-kfd-eop-events fails but MastaG's original `mastag/kernel-7.3/0024`
applies verbatim — build.sh selects it automatically on `7.3.*`.

Combined Fix hides "DSC + HDMI 2.1 PCON" on 7.3+ until the port lands.

MastaG full 7.3 series (29 patches) vendored partially at
`bc250-audio-fix/mastag/kernel-7.3/`; upstream ref:
github.com/MastaG/linux-cachyos-bc250 @ 868b3fc (patches/linux-cachyos/).
New-in-7.3 features NOT ported yet: 0011 40cu-unlock, 0016 ch7218-dsc-restore,
0021 vrm-memory-hwmon, 0029 cc-wgp-mask.

## 7.3.1-valve3 stutter investigation (2026-12-05) — NOT the toolkit amdgpu
Driveclub-recomp (shadPS4-based) stalls 5–25 s (GPU idle, fences all signaled,
no D-state game threads, journal keeps running). A/B on 7.3.1 — still stalls with:
GPU governor stopped, CPU governor inactive, RADV_DEBUG=nocompute, zswap off +
swappiness 60, and STOCK Valve amdgpu (updates/amdgpu.ko moved aside).
Not yet isolated: toolkit GRUB cmdline (systemd.zram=0, zswap, mitigations=off,
ttm.pages_limit), ACPI SSDT fix, toolkit Mesa (game won't start on stock Mesa).
Also still stalls (2026-12-06): GRUB without any toolkit params; kernel
7.3.5-valve1 + stock amdgpu; dmemcg-booster-{system,user} + plasma-foreground-
booster stopped and every dmem.low zeroed (3.10 sets 512 MB = all VRAM on ~all
cgroups — looked suspicious, ruled out).
KEY: 7.2.7 lives on the SteamOS 3.9 slot, 7.3.x on the 3.10.1 slot — the A/B is
really 3.9 vs 3.10 userspace. Whole desktop (mouse) freezes during stalls; all
tests so far in Desktop Mode (KWin 6.8) → next: Gaming Mode (gamescope).
Params log_buf_len/amd_iommu=off/lockup_timeout/ttm.pages_min/sched_hw_submission
come from SteamOS itself, not from start.sh.

### Valve patch stack 7.2.7-valve2 → 7.3.1-valve3 / 7.3.5-valve1 (2026-12-06)
Source: Evlav/linux-integration tags (release notes in the tag commit msgs).
Valve-only commits above "Linux 7.x.y": 594 (7.2.7) / 512 (7.3.1) / 534 (7.3.5).
amdgpu sparse/VM reworked for 7.3 (new AMDGPU_GEM_VA2 ioctl, batched VM
updates per update ctx). NOT carried to 7.3.1 nor 7.3.5 (by subject; may be
folded into the rework — unverified in code): "Implement explicit sync for PRT
unmaps", "Don't free timeline chain after adding it to the syncobj", "Don't
retry the VA ioctl on PT update contention", "Include CS VM handling in
drm-exec retry loop", "cgroup/dmem: fixup for race condition". dmem/TTM
eviction series went upstream in 7.3. Backlight/LUT DC patches dropped.
HDMI 2.1 FRL: dropped in 7.3.1-valve1, back in valve2, TMDS fix in valve3;
3.9 ships 7.2.15-valve1nofrl. Prime lead for emulator (sparse-heavy) stalls.

## build.sh on Rust-enabled kernels (7.3+)
Valve 7.3 has CONFIG_RUST=y; olddefconfig without rustc drops 25 Rust options
(config drift, MODVERSIONS off → undetected). build.sh now builds amdgpu as an
external module against the exact linux-neptune-73-headers package (verifies
release, .config == /proc/config.gz, Module.symvers) — port of
keyboardspecialist v0.40.2. Checks validated on 7.3.1-valve3; full build untested.
2026-12-06: path restricted to 7.3+ (7.2 also has CONFIG_RUST=y but keeps the
proven olddefconfig path — v1.13.0 Combined Fix verified on 7.2.7). Old test
used `zcat | grep -q` under pipefail → SIGPIPE made it random; now grep -c.
Kernel-module installs are blocked on 7.3 (kernel_73_guard in start.sh,
override BC250_ALLOW_KERNEL_73=1).
