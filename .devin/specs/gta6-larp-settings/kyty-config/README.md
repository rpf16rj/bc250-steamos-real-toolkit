# GTA VI (PPSA38500) Kyty config snapshot — 2026-12-08

Copy of `~/.config/KytyPS5-Native/` as it was before restoring MastaG's defaults.
- `patches/PPSA38500.xml`: MastaG's file + the "BC-250:" entries (live settings, see
  ../spec.md and ../../gta6-live-settings/spec.md).
- `patches/PPSA38500.xml.enabled`: the patches that were on.
- `menu/PPSA38500`, `vblank/PPSA38500`: Kyty menu choices and refresh rate.

Restore: copy each file back to the same path under `~/.config/KytyPS5-Native/`
and delete `patches/.PPSA38500.xml.shipped` so the run script keeps the edited XML.
