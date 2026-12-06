# Spec — KytyPS5-Native: switch to MastaG bc250 nightly (Dec 5, 2026)

## Goal
Menu 6 installs MastaG/KytyPS5-Native (`bc250` branch, `releases/latest`,
`KytyPS5-Native-x86_64.AppImage` + `.sha256`) instead of the dmorazasanchez beta.
Target kernel: 7.2.7 (user stays off 7.3 for now).

## Design
- AppImage → `~/Applications/kytyps5-native/` (SHA-256 verified, tag in `RELEASE`).
- Kernel cmdline via toolkit GRUB mechanism (`GRUB_CMDLINE_LINUX_DEFAULT`, like
  RAM/VRAM Split): `ttm.pages_limit=3670016` + `amdgpu.sched_policy=2
  vm_update_mode=0 cwsr_enable=0`. Previous ttm value saved to
  `/var/lib/bc250/kyty-cmdline.prev`; revert restores it. Separate confirm.
- GPU helper: upstream `--install-helper` run as root with SUDO_USER=$REAL_USER
  (kyty-lodhw in /var/lib/kyty-lodhw, user → render, zswap shrinker off).
  Revert: `--remove-helper`.
- Menu: 1 install, 2 Sync PS5 games to Steam (`--add-shortcuts ~/Games/PS5
  --prune`), 3 status (`--doctor`), 4 revert. Lichii/EmuDeck shift to 5–8.
- Old beta (kytyps5-beta dir, /var/lib/kyty-beta-system) cleaned on install/revert.

## Out of scope
Kernel 0030–0038 (Kyty streaming perf, opt-in; need real port), 40CU (user has own
script), dual-audio (not used on SteamOS), kernel 7.3.

## Verify
bash -n; GRUB apply/reapply/revert simulated on a copy (OK); release parse OK.
User hardware test: install → reboot → doctor → sync → play.
