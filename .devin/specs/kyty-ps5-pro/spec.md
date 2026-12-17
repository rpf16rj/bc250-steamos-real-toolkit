# KytyPS5-Native: PS5 Pro shortcuts

Status: implemented, awaiting hardware test (2026-12-17)

## Goal
Run Kyty games in its experimental PS5 Pro mode from Steam, next to the normal shortcuts.

## Findings
- Kyty: `--trinity` (ConfigOptions::pro_enabled) + `--pssr-upscaler Linear|DLSS|FSR`. Pro mode is only
  taken by titles whose `sce_sys/param.json` `attribute3` has bit 22 (systemContent.cpp); others run as PS5.
- Only the Qt launcher could set it; Steam shortcuts go through `kytyps5-run.sh`, which had no way to pass it.
- Installed games: PPSA38500 (attribute3 0xa400050) and PPSA01317 (0xc44444) both have the Pro bit.

## Changes
- Fork `kytyps5-run.sh`: `--ps5-pro[=Linear|DLSS|FSR]` (or `KYTYPS5_PS5_PRO` in the env file) adds
  `--trinity --pssr-upscaler <x>`; ignored under `--launcher` (the launcher passes its own).
- Toolkit `bc250-kyty-pro/kyty-pro-shortcuts.py`: binary shortcuts.vdf editor; adds "<game> (PS5 Pro)"
  twins of Kyty shortcuts (skips games without the Pro bit, copies grid artwork), `--remove` drops them.
  Round-trip is byte-identical; add → remove restores the original file.
- `start.sh`: Emulators → P. Steam must be closed (same rule as the Lichii shortcut writer).

## Revert
Emulators → P → r removes the twins (+ their artwork); `shortcuts.vdf.bak-ps5pro` is the pre-write copy.

## Test (user, hardware)
Pro shortcut starts; the log has "PS5 Pro mode requested" and "[PS5] title Trinity support=yes"; compare fps.
