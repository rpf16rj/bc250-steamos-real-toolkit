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
