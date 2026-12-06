# Spec: kyty-hlx-env

> Status: done
> Created: 2026-12-06 · Owner: user ("já prepara para o toolkit entregar")

## Context

Kyty's Helix (HLX FSR4 / DLSS upscaler) and FSR3 frame gen never start on a
toolkit install, and `RADV_DIRECTMESH=1` set in Steam launch options never
reaches the emulator. Fix both from the toolkit (MastaG bc250 nightly).

## Investigation notes

- [measured] `kytyps5-run.sh` re-execs via `systemd-run --user` passing only
  HOME/DISPLAY → launch-option env vars are dropped. It reads
  `~/.config/KytyPS5-Native/env/<title id>` (NAME=VALUE) after that.
- [measured] `hlx_setup()` and `kytyps5-setup-helix-dlss.sh` look for Proton
  only at `/usr/share/steam/compatibilitytools.d/proton-cachyos-native-bc250/files`
  or Steam "Proton 11.0"; the toolkit installs it in `$STEAM_COMPAT_DIR`.
  `KYTY_HLX_PROTON` overrides. With it set, HLX prefix builds fine.
- [measured] `kytyps5-setup-helix-dlss.sh` ships mode 0644 in
  bc250-nightly-20261205 → manual `--setup-helix-dlss` fails (Permission
  denied) and the run script's first-start auto setup silently skips.
- [measured] GTA VI: with ported kernel patches + env file, 30 min no stall.

## Design

`start.sh`, Emulators section:
- `kyty_user_copy()` — run `AppImage --emulator --help` once as the user so
  upstream syncs its program copy to `~/.local/share/KytyPS5-Native/appimage`,
  then `chmod +x` the DLSS setup script there (re-done on every sync/install,
  since an AppImage update recopies it).
- Sync asks for the games folder (Enter = ~/Games/PS5; --prune is per folder).
- `kyty_game_env_defaults()` — for every game (folder or `.zar`) in
  `~/Games/PS5`: title id from `sce_sys/param.json` (`--emulator --zar-cat`
  for .zar, as upstream), then append to `env/<title id>` only the keys that
  are absent: `KYTY_HLX_PROTON=<toolkit proton>/files` (only if installed) and
  `RADV_DIRECTMESH=1`. User edits are never overwritten.
- Called at the end of `install_kyty` and `kyty_sync_shortcuts`.
- New menu item 9 "KytyPS5 Helix DLSS setup" → `kyty_setup_helix_dlss`: runs
  the upstream setup interactively as the user with `KYTY_HLX_PROTON`.
- Revert: env files are user settings under ~/.config (kept, like saves).

### Risks

- `RADV_DIRECTMESH=1` for every Kyty game: Kyty itself warns games may
  crash without barycentrics; per-game opt-out = edit the env file
  (`RADV_DIRECTMESH=0`) — key exists so it is never re-added.

## Verification

- [ ] `bash -n start.sh`
- [ ] Functions run against the real ~/Games/PS5 (idempotent: 2nd run adds nothing)
- [ ] **Hardware test by user**: Sync → GTA VI env file has both keys; HLX FSR4
      selectable in the PS-button menu; option 9 builds DLSS.
