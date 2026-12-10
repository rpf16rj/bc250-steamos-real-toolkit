# Spec: hdr10plus-gamescope

> Status: done (hardware-tested 2026-12-10)
> Created: 2026-12-10 · Owner: rpf16rj

## Context

The Combined Fix now carries MastaG's HDR10+ VSIF kernel patch
(`bc250-audio-fix/0020-bc250-hdr10plus-vsif.patch`, from linux-cachyos-bc250 0042,
cedae51 + 5fc3f0c). The kernel only **carries** the per-frame HDR10+ packet. Something
has to compute it from the picture and write it to the connector property
`BC250_HDR10PLUS_VSIF`. Stock gamescope does not do that, so in Game Mode the TV stays on
plain HDR10.

The contributor of the kernel patch (van-i0, MastaG PR #25) published a companion
gamescope patch:
https://gist.github.com/van-i0/8bad4c9024ca6a77bb5a27de20ed5b72
(`gamescope-0001-hdr10plus-dynamic.patch`, written against gamescope 3.17.0). This spec
adds it to the toolkit as an optional, fully reversible component: "HDR10+ for Game Mode".

## Investigation notes

### The gamescope patch [upstream-claim]
- **What it does:** builds a brightness histogram of the final frame on the GPU (new
  compute shader `cs_hdr_stats.comp`, about 100 µs of CPU per measurement). From it, it
  derives the average and nine percentiles, then writes the 27-byte HDR10+ packet to
  `BC250_HDR10PLUS_VSIF`.
- **Rate-limited:** about one update per second in the author's DOOM: The Dark Ages
  session.
- **When it is active:** only with `GAMESCOPE_HDR10PLUS_DYNAMIC=1`, and only when the
  connector has the property, i.e. our kernel patch is loaded.
- **Files it touches:** `src/Backends/DRMBackend.cpp`, `src/rendervulkan.{cpp,hpp}`,
  `src/meson.build`, and the new `src/shaders/cs_hdr_stats.comp`.
- **What was tested:** one BC-250, CH7218 adapter, Hisense U8N. The percentile layout was
  checked against one reference packet only, not against the HDR10+ specification.
  Valve discussion: ValveSoftware/gamescope#2608.

### This board [measured]
- **TV:** Samsung Q80A (from the ELD). Samsung sets support HDR10+.
- **Adapter:** CH7218-based, the same chip as the author's test.
- **SteamOS gamescope:** 3.16.30.1 (`pacman -Q gamescope` → 3.16.30.1-2). The
  matching upstream tag `3.16.30.1` is d93118d.
- **Patch on 3.16.30.1:** `git apply --check` rejects it (context drift in `meson.build`
  and `rendervulkan.cpp`). `patch -p1 --dry-run` applies every hunk, two of them with
  fuzz 1 and the rest with small offsets. Not built yet.
- **How the session starts gamescope:** `/usr/lib/steamos/gamescope-session` (a systemd
  user service) runs `exec gamescope …`, resolved through the user manager's `PATH`
  (`/usr/local/sbin:/usr/local/bin:/usr/bin…`).
- **Correction during implementation [measured]:** `/usr/local` here is a plain
  directory on the A/B btrfs rootfs, **not** `/var/usrlocal` (`findmnt -T /usr/local/bin`
  → `/`; `/var/usrlocal/bin` is not in `PATH`). A binary there would be wiped by OS
  updates, so the override instead uses `~/.config/environment.d` (`PATH=<dir>:$PATH`) to
  point at a directory under `/var/lib/bc250`.
- **Capabilities:** Valve's `/usr/bin/gamescope` has `cap_sys_nice=eip`; the copy gets
  the same capability.
- **Build host [measured]:** SteamOS strips `/usr/include` and the `.pc` files (about 25
  gamescope dependencies are missing), and restoring them needs root plus rootfs
  writes. Instead the build runs in rootless podman: an Arch base with pacman pointed at
  SteamOS's own repos and keyring, synced with `-Syuu`, so the library versions equal
  the host's.

## Design

**Patch:** `external/bc250-steamos/bc250-hdr10plus/patches/0001-hdr10plus-dynamic.patch`.
This is the gist rebased onto 3.16.30.1. It applies with `git apply` (no fuzz) and
reverses cleanly.

**Build:** `bc250-hdr10plus/build-gamescope.sh`, run as the user through `runuser`.
1. Reads the version from `pacman -Q gamescope` and clones that tag with submodules into
   `~/.cache/bc250-hdr10plus/src-<ver>`.
2. Applies the patch: exact apply first, otherwise `patch -F2` with a warning, otherwise
   it fails.
3. Builds the image `localhost/bc250-gamescope-build:<BUILD_ID>` once per SteamOS build:
   SteamOS `pacman.conf`, mirrorlist and pubring, `-Syuu`, then the dependencies.
   Images for older builds are removed.
4. Runs meson (release, the same `force_fallback_for` as Arch's packaging) and
   `ninja src/gamescope`.
5. Guards: the binary contains `BC250_HDR10PLUS_VSIF`, `ldd` reports nothing missing,
   and `--version` runs on the host.

**Install:** `install_hdr10plus_gamescope`, as root.
- `/var/lib/bc250/hdr10plus/gamescope`: the binary with `cap_sys_nice=eip`, plus
  `BUILT_FOR`.
- `/var/lib/bc250/hdr10plus/bin/gamescope`: the selector wrapper. It execs the patched
  binary with `GAMESCOPE_HDR10PLUS_DYNAMIC=1` only while `BUILT_FOR` equals
  `pacman -Q gamescope` **and** the kernel parameter exists; otherwise it execs
  `/usr/bin/gamescope`. This is the version guard, checked at every launch, so no
  service is needed. It also re-enables itself if the OS rolls back.
- `~/.config/environment.d/90-bc250-hdr10plus.conf`: `PATH=/var/lib/bc250/hdr10plus/bin:$PATH`.
- Prerequisite: `/sys/module/amdgpu/parameters/bc250_hdr10plus_vsif`.

**Contract:**
- `install_hdr10plus_gamescope`, `revert_hdr10plus_gamescope`, `hdr10plus_installed`,
  `hdr10plus_status_label` and `run_hdr10plus_menu`.
- The toolkit's old persist/reapply feature has been removed. Everything here lives in
  `/var` and `/home`, so it survives updates, and the wrapper handles version drift.
- No rootfs writes.

**Menu:** Extras → `P` "HDR10+ for Game Mode", which also shows the status. There is a
status line in Verify when installed, and it is part of Revert All.

**Revert:** remove the env file and `/var/lib/bc250/hdr10plus`. Removing only the env
file is the manual escape and needs no root.

### Risks
- **Game Mode does not start** (bad build or ABI mismatch).
  - Mitigation: the guards before install, and the version check in the wrapper.
  - Manual escape from Desktop Mode or SSH, no root needed:
    `rm ~/.config/environment.d/90-bc250-hdr10plus.conf`, then log out or reboot.
  - The toolkit prints this escape at install time.
- **Gamescope bug or feature regression versus Valve's binary.** Mitigation: same tag as
  the OS package, so the only delta is the patch. Revert is one menu option.
- **Wrong or odd tone mapping on the TV**, because the percentile layout was checked
  against only one reference packet. Mitigation: the Revert option, or delete the env
  file.
- **HDMI link drops on payload updates.** The author saw none with rate-limited updates,
  but that was on 7.3.x, not our 7.2.7 port. Watch during the hardware test.
- **CPU and GPU cost:** about 100 µs of CPU per measurement plus one small compute
  dispatch. Measure with MangoHud.

## Tasks

- [x] 1. Vendor the gist patch, rebased onto gamescope 3.16.30.1 with no fuzz; record the
  source URL and the date it was fetched.
- [x] 2. `build-gamescope.sh` (podman build env using SteamOS repos) + a full build on
  this board.
- [x] 3. `start.sh`: install, revert, installed, status, menu (Extras → P), revert-all,
  and the Verify line.
- [x] 4. Version guard: the selector wrapper (replaces the boot service).
- [x] 5. CHANGELOG (en + pt-BR), `.kb` note.

## Verification

- [x] `bash -n start.sh` and `build-gamescope.sh`.
- [x] The patch applies to 3.16.30.1 with no fuzz and reverses cleanly.
- [x] The build succeeds; the binary contains `BC250_HDR10PLUS_VSIF`; `ldd` is clean.
- [x] Wrapper test: with matching `BUILT_FOR` it execs the patched binary; with a
  mismatch, or with the kernel parameter missing, it execs `/usr/bin/gamescope`.
- [ ] **Hardware test by user**:
  1. Extras → P → 1 (install), then switch to Desktop and back to Game Mode.
  2. `cat /proc/$(pgrep -x gamescope-wl)/environ | tr '\0' '\n' | grep HDR10PLUS`
     should show `GAMESCOPE_HDR10PLUS_DYNAMIC=1`.
  3. Turn HDR on in Steam and start an HDR game.
  4. Expected: the Q80A shows HDR10+ (the info banner or the picture menu says HDR10+,
     not HDR).
  5. Optional: `echo 0x2 | sudo tee /sys/module/drm/parameters/debug`, then
     `dmesg | grep "HDR10+ VSIF"` shows `set: 8b8490…` about once per second.
     Afterwards run `echo 0 | sudo tee /sys/module/drm/parameters/debug`.
  6. No link drops or audio drops during 30 min of play.
  7. Revert (Extras → P → 2), and Game Mode is back on Valve's gamescope.

## Result

[measured] Hardware test by the user, 2026-12-10: HDR10+ works in Game Mode on the Q80A
(CH7218), gamescope 3.16.30.1-2 + vendored patch, kernel 7.2.7 with 0020. Not committed yet.
