<!-- tags: troubleshooting, display, sync, black-screen, audio, crash, boot, diagnostics, pipx, governor -->
# Troubleshooting

## Services / Install Issues

### "invalid or corrupted package (PGP signature)" / keyring errors on installs

- **Symptom**: package installs inside the toolkit (e.g. option 10 Mesa
  build deps) fail with `invalid or corrupted package (PGP signature)`,
  `signature is unknown trust`, `required key missing from keyring` or
  `keyring is not writable`.
- **Root cause**: the pacman GPG keyring under `/etc/pacman.d/gnupg` is
  corrupt or the installed `archlinux-keyring`/`holo-keyring` packages
  are stale — recently-added packager keys are missing, so fresh package
  signatures never verify even after a bare `pacman-key --init`.
- **Fix**: the proven sequence — wipe `gnupg`, `pacman-key --init`,
  `--populate archlinux holo`, `pacman -Sy archlinux-keyring
  holo-keyring`, then `--populate` again so the refreshed keyring
  packages' new keys get imported. `repair_pacman_keyring()` runs this
  automatically when `run_with_retry` sees a signature/keyring failure
  (once per call — a repeated signature error fails cleanly instead of
  looping), and every `pacman -S/-U/-Sw` call in the toolkit routes
  through it. Manual entry point: **Extras → Repair Pacman Keyring**,
  or by hand:
  `sudo steamos-readonly disable && sudo rm -rf /etc/pacman.d/gnupg &&
   sudo pacman-key --init && sudo pacman-key --populate archlinux holo &&
   sudo pacman -Sy archlinux-keyring holo-keyring && sudo pacman -Syu &&
   sudo steamos-readonly enable`

### "Kernel incompatible" / build fails on SteamOS 3.8 (kernel 6.18)
- **Symptom**: Combined Fix or any kernel-patch item fails during the build,
  e.g. `error: pathspec 'drivers/gpu/drm/amd/display/dc/link/protocols/link_hdmi_frl.c'
  did not match any file(s)`.
- **Root cause**: the toolkit's kernel patches target Valve's
  `linux-neptune-72` tree (kernel 7.2.x, SteamOS Beta/Preview). Stable 3.8
  ships kernel 6.18 — the patch paths don't exist in that tree.
  `MIN_KERNEL_*` was left at 6.18 when the toolkit moved to 7.2, so the
  version guard silently let 6.18 through (fixed: guard is now 7.2+ and the
  DS5-bridge path was the only unguarded patch-driver caller).
- **Fix**: update to the Beta/Preview channel — README section "Updating
  SteamOS to kernel 7.2" (`#updating-steamos-to-kernel-72`), also printed by
  `require_kernel_version` at block time. Non-kernel components (CPU/GPU
  governor, swap, mitigations) still install on 6.18.


### bc250-smu-oc.service fails 203/EXEC after a SteamOS update
- **Symptom**: `bc250-smu-oc.service` fails at boot with
  `Unable to locate executable '/root/.local/share/pipx/venvs/bc250-smu-oc/bin/python'`
  and toolkit repair reports "Failed to reinstall bc250_smu_oc via pipx".
- **Root cause**: pipx ran as root → venv under `/root/.local/share/pipx`,
  which lives on the read-only A/B rootfs. Every SteamOS update wipes it,
  and repairs used to fail with EROFS because `pipx install` ran before
  any `steamos-readonly disable`. `pipx reinstall` also can't handle
  packages installed from a local path.
- **Fix (v1.9.8+)**: the venv now lives under `/var/lib/bc250/pipx`
  (`PIPX_HOME`, bins in `/var/lib/bc250/bin`) — writable without disabling
  readonly and survives A/B updates. Repair just runs Install → CPU
  Governor once; `bc250-apply --install` rewrites the unit's ExecStart
  with the persistent interpreter automatically.
- **Note**: user-installed pacman packages (python-pipx) are also wiped by
  updates — `cpu_governor_ensure_pipx` now reinstalls pipx first when the
  binary is missing **or broken** (an update can leave `/usr/bin/pipx`
  present but dead, e.g. its site-packages removed by a Python minor bump —
  so the check is `pipx --version`, not just `command -v`).
- **pipx itself as last resort**: if pacman is unavailable, a self-contained
  pipx is built at `/var/lib/bc250/pipx-venv` (update-proof, rebuilt
  automatically when broken). `bc250_pipx` prefers the vendored shim over a
  dead system binary. The old `pip3 install pipx` fallback was removed — it
  could never work on SteamOS (writes to read-only `/usr` outside
  `steamos_writable`).
- **PyPI-free build**: `python-setuptools` is installed alongside pipx so
  `cpu_governor_pipx_install` can use `--system-site-packages` +
  `--pip-args="--no-build-isolation"` — the governor build then needs no
  network at all. Without setuptools it falls back to a normal isolated
  install (PyPI).
  - `--pip-args` MUST use the `=` form: argparse rejects a value starting
    with `--` when passed as a separate argument (v1.9.10 regression —
    every fresh install failed with `expected one argument`).
  - The PEP-517 hooks run in pipx's **shared** venv
    (`$PIPX_HOME/shared`), not the package venv — `--system-site-packages`
    alone does NOT expose setuptools there, and the build dies with
    `BackendUnavailable: Cannot import 'setuptools.build_meta'`
    (v1.9.11 user report; install still succeeded via the isolated
    fallback). `cpu_governor_seed_shared` fixes it: pre-creates the
    shared venv with `--system-site-packages`, or drops a `.pth` file
    into its site-packages pointing at the system purelib.
  - Arch disables `ensurepip` — a plain `python3 -m venv` has no
    `bin/pip`. The vendored-pipx fallback therefore uses
    `--system-site-packages` + `venv/bin/python -m pip`.
- **Stale shims**: pre-v1.9.9 installs left `/root/.local/bin/bc250-*`
  symlinks pointing at the wiped `/root/.local/share/pipx` tree (pipx
  warns "already on your PATH"). `cpu_governor_clean_stale_shims` removes
  them after a successful install.

### Non-Steam shortcuts dead in Game Mode after SteamOS/Steam update
- **Symptom**: after an update, non-Steam shortcuts (ES-DE, flatpak apps,
  scripts) do nothing on launch; Steam games still work. Journal shows
  `libcurl.so.4: version 'CURL_OPENSSL_4' not found` for the shortcut's
  binary, `/usr/bin/flatpak`, `git-remote-https`, etc.
- **Root cause**: Steam's scout runtime pins a bundled `libcurl.so.4.2.0`
  (no `CURL_OPENSSL_4` version nodes) into
  `~/.local/share/Steam/ubuntu12_32/steam-runtime/pinned_libs_{32,64}`,
  which every Steam child inherits via `LD_LIBRARY_PATH`. After an update
  rebuilds system binaries against a newer curl, those binaries die at
  symbol resolution. Steam games survive because pressure-vessel rebuilds
  `LD_LIBRARY_PATH` inside the container. The pin may also be re-created
  by the runtime's `pin_newer_runtime_libs` on later Steam updates.
- **Fix (auto on reapply)**: `steam_repair_pinned_libcurl` runs
  unconditionally inside `reapply_installed_components` — for each
  `/home/*` Steam dir it re-points a bundled `libcurl.so.4` pin at the
  host lib when the host lib carries `CURL_OPENSSL_4`.
- **Manual fix**:
  ```bash
  cd ~/.local/share/Steam/ubuntu12_32/steam-runtime
  ln -sf /usr/lib/libcurl.so.4  pinned_libs_64/libcurl.so.4
  ln -sf /usr/lib32/libcurl.so.4 pinned_libs_32/libcurl.so.4
  # restart Steam
  ```

### Moonlight/VA-API reports "hardware absent" after v0.5.1 driver upgrade
- **Symptom**: `LIBVA_DRIVER_NAME=bc250` set, driver file present at
  `/var/lib/bc250/dri/bc250_drv_video.so`, but every VA-API client (mpv,
  Moonlight, Steam Link, vainfo) sees no driver. `ldd` on the .so shows
  `libx264.so.163 => not found`.
- **Root cause**: upstream v0.5.1 links the **versioned** symbol
  `x264_encoder_open_163` — x264's SONAME is embedded in the symbol name,
  so a system libx264 with a different soname (SteamOS ships .165) can
  never satisfy it, and a symlink does not help. The missing DT_NEEDED
  fails the whole `dlopen` — decode included. The 32-bit companion driver
  has the same dependency and SteamOS ships no lib32-x264.
- **Fix (auto in installer)**: `vaapi_ensure_runtime_deps` ldd-checks both
  .so files and provisions the exact SONAME into `/var/lib/bc250/lib{,32}`
  — amd64 from the Arch Linux Archive `x264` package, i386 from the
  Debian snapshot `libx264-<N>` .deb — then writes
  `/etc/ld.so.conf.d/99-bc250-vaapi.conf` + `ldconfig`. Private lib dir
  survives A/B updates; the ld conf lives in /etc and is recreated by the
  persistence re-apply like the env files.
- **Note**: upstream's published HEVC decode numbers (323fps 1080p) are on
  JCT-VC conformance vectors carrying WPP `entry_point_offsets`. Real
  Sunshine/NVENC streams lack WPP offsets → serial decode ≈26-30fps.
  Client decode should stay on software (FFmpeg ≈500fps+ 1080p60).

## Display Issues

### Sync instability / black screen on mode switch
- **Symptom**: Display loses sync when switching resolutions/refresh rates in gamescope
- **Root cause**: PCON EDID lacks HF-VSDB → kernel doesn't know TV is HDMI 2.1 → tries TMDS for >300 MHz modes
- **Fix**: Install EDID override (`edid/samsung-q80a-hdmi21.bin`) via `drm.edid_firmware=DP-1:edid/samsung-q80a-hdmi21.bin`
- **Verify**: `edid-decode /sys/class/drm/card0-DP-1/edid | grep 'HDMI Forum'`

### VRR not working (vrr_range = 0-0)
- **Cause 1**: EDID override not installed → kernel can't detect VRR capabilities
- **Cause 2**: `amdgpu.freesync_pcon_allow_all=1` not in GRUB
- **Cause 3**: TV not on HDMI 2.1 port (Samsung Q80A: ports 3 or 4)
- **Fix**: Install EDID override + ensure freesync_pcon_allow_all=1 in GRUB
- **Verify**: `cat /sys/kernel/debug/dri/0/DP-1/vrr_range` (should show 48-120)

### ALLM not triggering
- **Cause**: `edid_caps->allm` is false because EDID lacks HF-VSDB
- **Fix**: Install EDID override (adds ALLM flag to HF-VSDB)
- **Note**: On kernel 7.x, ALLM is handled natively. On 6.x, needs bc250-allm-via-dp.patch

### DP audio at wrong speed (pitched down ~82%)
- **Cause**: Missing DP audio clock fix
- **Fix**: Install audio fix (patch-driver.sh --audio)
- **Verify**: Play audio via DP/HDMI and check pitch/speed

### FRL not negotiating (stuck on TMDS)
- **Cause 1**: `dcfeaturemask=0x402` not set (check: `cat /sys/module/amdgpu/parameters/dcfeaturemask`)
- **Cause 2**: CH7218 PCON quirk not applied (kernel module not patched)
- **Cause 3**: EDID override not installed (kernel doesn't know TV supports FRL)
- **Fix**: Install modprobe.d config + audio fix + EDID override

### HPD (Hot Plug Detect) spam when TV power cycles
- **Cause**: TV power on/off generates spurious HPD events
- **Fix**: `amdgpu.hdmi_hpd_debounce_delay_ms=1500` in GRUB

## GPU Issues

### GPU temperature reads 0
- **Cause**: Stock BIOS (no SMU telemetry patch) with kernel 7.x telemetry patch
- **Fix**: Add `amdgpu.cs_legacy_8core_metrics=1` to GRUB

### GPU clock stuck at low value
- **Cause**: SCLK range too restrictive
- **Fix**: SCLK range patch (350-2230 MHz) included in audio fix

### Async compute not working
- **Cause**: GFX1013 not spoofed / Mesa not patched
- **Fix**: Install combined fix with GFX1013 component + patched Mesa

## Kernel Module Issues

### amdgpu.ko vermagic mismatch
- **Cause**: Built module doesn't match running kernel ABI
- **Fix**: The build system refuses to install mismatched modules (safety guard)
- **Ensure**: Correct kernel headers installed, correct kernel source fetched

### mkinitcpio preset missing
- **Cause**: SteamOS may not have the expected preset file
- **Fix**: `audio_fix_ensure_mkinitcpio_preset()` symlinks to closest match

## GRUB Issues

### Stale force_ycbcr444=1 / force_min_bpc=10 in GRUB
- **Cause**: Previous toolkit versions added these to GRUB, but steamenv_boot filters them
- **Effect**: Params are NOT applied (ignored by steamenv_boot), but clutter GRUB config
- **Fix**: `grub_cleanup_stale_params()` removes them; use modprobe.d instead

### GRUB config not updating
- **Cause**: Read-only filesystem
- **Fix**: `steamos-readonly disable` before `update-grub`, then `steamos-readonly enable`

## Diagnostic Commands

```bash
# Kernel version
uname -r

# Current kernel cmdline
cat /proc/cmdline

# amdgpu module params
cat /sys/module/amdgpu/parameters/dcfeaturemask
cat /sys/module/amdgpu/parameters/force_ycbcr444
cat /sys/module/amdgpu/parameters/force_min_bpc
cat /sys/module/amdgpu/parameters/freesync_pcon_allow_all

# VRR range
sudo cat /sys/kernel/debug/dri/0/DP-1/vrr_range

# EDID
edid-decode /sys/class/drm/card0-DP-1/edid

# GRUB config
grep 'GRUB_CMDLINE_LINUX_DEFAULT' /etc/default/grub

# Check modprobe.d
cat /etc/modprobe.d/amdgpu-ycbcr444.conf

# Check EDID override installed
ls -la /lib/firmware/edid/

# dmesg for PCON/FRL
dmesg | grep -iE 'CH7218|PCON|FRL|frl_lt|dongle'
```

## Telemetry Issues

### GPU temperature / per-core metrics read 0 after install (8 cores unlocked)
- **Symptom**: after installing the Combined Fix on a modded-BIOS board, GPU
  temperature and most per-core metrics read 0 (or garbage) in amdgpu_top /
  MangoHud.
- **Root cause**: the kernel 7.x telemetry patch defaults to the SMU-patched
  8-core layout (136-byte tables). `amdgpu.cs_legacy_8core_metrics=1` selects the
  older 116-byte layout instead. Only a BIOS **without** the SMU telemetry patch
  needs the legacy layout; on the patched firmware it produces garbage.
- **Which BIOS needs what**:
  | BIOS | `cs_legacy_8core_metrics=1`? |
  |---|---|
  | Stock ASRock `P3.00` (12/09/2021) | yes |
  | Older modded BIOS (unlocks cores, no SMU patch) | yes |
  | Current community BIOS (carries SMU telemetry patch) | no |
- **Fix (test at runtime, no reboot)**: the parameter is writable.
  ```bash
  echo 0 | sudo tee /sys/module/amdgpu/parameters/cs_legacy_8core_metrics
  # then check amdgpu_top / MangoHud
  echo 1 | sudo tee /sys/module/amdgpu/parameters/cs_full_telemetry
  cat /sys/bus/pci/devices/0000:01:00.0/pp_dpm_socclk   # shows layout + per-core
  ```
  If telemetry returns, remove the param from GRUB permanently
  (`audio_fix_remove_cs_legacy_grub_param` does it; manually: sed out
  `amdgpu.cs_legacy_8core_metrics=1` from `/etc/default/grub`, `update-grub`,
  with `steamos-readonly disable/enable` on SteamOS).
- **Detect the BIOS**: `cat /sys/class/dmi/id/bios_version` (`P3.00` = stock).
- **Toolkit behaviour (v1.9.3+)**: reads the BIOS version and only offers the
  param on a stock BIOS; on a modded board it offers to remove it if present.

## CEC daemon false power-on after address re-claim (found Dec-05, not fixed)
`bc250-cec-retrain/bc250-cec-daemon.sh`: `log()` prints to stdout and is
called inside `query_power_state()`, which runs in `$(...)` — the log line
pollutes the polled state, next "on" looks like off→on, DP retrains (short
blank + audio drop). Upstream fix: MastaG linux-cachyos-bc250 b45d3cf
(log to stderr, poll loop keeps previous state for non on/off/unknown).

## Build fails: `GLIBC_2.44 not found` (python bpf_doc.py) — fixed 2026-12-06
fetch-sources.sh pulled build deps from the rolling `extra-main`/`core-main`
repos; once they moved to glibc 2.44 (SteamOS 3.10), the python in deps/
couldn't run on 3.9 (glibc 2.43). deps/ is in /home, shared by both A/B slots.
Fix: DEP_REPOS now follows `[core-<branch>]` from /etc/pacman.conf (core-3.9,
core-3.10, …), and deps/ is wiped when `.os-key` (VERSION_ID-BUILD_ID + repos)
changes — switching slots rebuilds deps automatically.
