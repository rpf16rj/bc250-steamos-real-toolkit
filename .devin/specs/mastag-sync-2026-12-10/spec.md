# MastaG sync 2026-12-10 — kernel 0039/0041/0042, Mesa main, CEC, compaction

Status: implemented, awaiting user hardware test. Requested 2026-12-10 ("quero todos,
inclusive HDR10+ e atualizações do mesa e directmesh, o mais recente e não fixado").
Scope rule kept: stay on kernel 7.2.7 (MastaG's 7.3.8 rebase and 7.4-RC set not taken).

## Changes
| Item | Source (MastaG/linux-cachyos-bc250) | Toolkit |
|---|---|---|
| RGBA8888 scanout (pink frozen screen after late hotplug) | 72a8d23 0039 | `bc250-audio-fix/0018-amdgpu-dm-rgba8888.patch` — dcn50/60 hunks dropped (not in 7.2.7) |
| Per-process DWORD alignment (atomics hang) | 93a32fd 0041 | `0019-bc250-kfd-align-dword.patch` — applies as is |
| HDR10+ VSIF over DP | cedae51 + 5fc3f0c 0042 | `0020-bc250-hdr10plus-vsif.patch` — connector hunks moved to amdgpu_dm.c, commit-tail + reset hunks rewritten for 7.2.7 |
| CEC false power-on after address re-claim (random blank + HDMI audio drop) | b45d3cf | `bc250-cec-retrain/bc250-cec-daemon.sh` |
| `vm.compact_unevictable_allowed = 0` | 88c3f93 | Kyty install: `/etc/sysctl.d/90-bc250-kyty-compact.conf` (apply/revert/status) |
| Mesa main + current mesa-git series (DirectMesh, FSR4), unpinned | 82ebce5 et al. | `build-mesa.sh --mesa-git`; menu option 3 = new default; falls back to the pinned 26.2.4 set if it fails |
| MGLRU min_ttl_ms 0 | 88c3f93 | not needed: Valve kernel already 0 |

build.sh: 0018-0020 applied last on 7.2.7 (after VCN), every file they touch reset from
the parked pristine tree first (none of those files is touched by an earlier patch).

## Verification done (dev side, not hardware)
- 0018/0019/0020: apply + reverse exact on the current toolkit tree; apply on pristine 7.2.7.
- amdgpu.ko built (7.2.7-valve2-2 headers + patched uapi) with all three: 0 errors,
  0 warnings; modinfo shows bc250_hdr10plus_vsif, bc250_kfd_align_dword.
- Mesa main 040087be (2026-12-10) + MastaG HEAD mesa-git 0001-0007: apply, 64-bit build
  OK (RADV_DIRECTMESH present), 32-bit configure OK; `build-mesa.sh --mesa-git` fetch +
  patch steps run end to end.
- bash -n start.sh / build.sh / build-mesa.sh / bc250-cec-daemon.sh.

## User test
Rebuild Combined Fix (kernel + Mesa option 3), reboot: display/HDR, Vulkan games,
DirectMesh title (RADV_DIRECTMESH=1), Kyty; status line shows "Mesa: mesa-git <sha>".
Reinstall bc250-cec (or copy daemon) and watch for the random blank/audio drop.

## Revert
Mesa: rerun with option 1 (pinned). Kernel: patches are part of the Combined Fix build
(revert = Combined Fix revert). Sysctl: Kyty revert removes it. CEC: previous daemon in git.
