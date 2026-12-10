# Spec: bc250-sleep

> Status: testing (user) — approved A and B; B dropped after finding below
> Created: 2026-12-09 · Owner: user

## Goal
Real Sleep / USB-wake Power Off on the BC-250 through superkeka/bc250-sleep, the way
keyboardspecialist/bc250-steamos v0.41.0 integrates it, adapted to this toolkit.

## Upstream (read 2026-12-09)
- superkeka/bc250-sleep v1.2.3 (GPL-2.0). Steam's Sleep → S3 (default: <1 s down, ~5 s up,
  ~10 W) or hibernate (~1 min / ~20 s, 5-6 W). Power Off → hibernation path with a throwaway
  image so a USB gamepad (blue USB 3.0 port, not Bluetooth) powers the board on (~5 W).
- Pieces: SSDT-S3 ACPI table (in /boot/acpi_override.cpio + our master
  /var/lib/bc250-acpi-fix, which it already knows), BIOS var "CPU DC BTC" written at boot
  (P3.00 BIOS only), modules `bc250_pm` (southbridge save/restore, USB GPE 0x0b, watchdog)
  and `gfxcsb` (re-submit gfx clear state; offset read from the running amdgpu),
  `nvme.poll_queues=1` (/etc/default/grub.d) with the 8-core unlock, systemd-suspend/
  poweroff drop-ins, boot + post-update rebuild services, own atomic-update keep file.
- Its config already names our units: cyan-skillfish-governor-smu, bc250-smu-oc,
  bc250-cu-live-manager (restarted after wake), coolercontrold.
- [upstream-claim] With the 8-core unlock, S3 wakes with 6 cores (CPUs 6,7,14,15 offline
  until reboot); after that the boot only does S3. Hibernate keeps all 8. Tested only on
  SteamOS with BIOS unlock.
- keyboardspecialist: downloads the pinned commit + sha256, runs upstream install.sh /
  --uninstall, menu for mode/shutdown, status/health, removes Sleep before power mgmt, and
  makes its ACPI heal compose master + SSDT-S3 for the boot copy.

## Interactions with this toolkit
1. ACPI: `install_acpi_fix` rebuilds the master on source change and `bc250-acpi-heal`
   copies master → /boot. A rebuild drops SSDT-S3 → must re-add it (acpi-archive.py) when
   Sleep is installed.
2. Order: revert Sleep before ACPI fix; `--revert-all`, recovery `emergency_revert` must
   run its `--uninstall` (it owns a grub.d cmdline file our strip doesn't know).
3. Core unlock is runtime (SMU) here → S3 leaves 12 threads until reboot: Kyty pins title
   threads to 0-12, so S3 → slower Kyty that boot. Hibernate avoids it.
4. amdgpu is our patched module (Combined Fix / MastaG VM patches): gfxcsb's offset probe
   must find the flag in it, else upstream falls back to unloading amdgpu for sleep.
   [unverified] needs hardware test, on 7.2.7 (slot A) and 7.3 (slot B).
5. CEC already has a system-sleep hook (TV/receiver on suspend/resume) → works as is.

## Port candidates (user picks)
- A. BC-250 Sleep component (pinned v1.2.3 + sha256; install/revert/installed/status;
  mode s3|hibernate, power off wake|default; persist + reapply; items 1-2 above).
- B. Default mode `hibernate` when core unlock is installed (else upstream's s3).
- C. keyboardspecialist v0.40.4/5 AIC8800 recovery fixes (vendored aic8800 differs).
- D. v0.40.3 Rust prereqs for the audio-fix kernel build (matters only for 7.3 builds).
- Not proposed: v0.40.2 7.3 AMDGPU recovery (7.3 blocked here), self-updater ownership
  checks, Decky Loader repair (their architecture).

## Tasks
- [ ] 1. User approves candidates
- [ ] 2. Implement, bash -n, dry review
- [ ] 3. User tests on hardware (S3 + hibernate + power-off wake, Kyty after wake)

## Decision / implementation (2026-12-09)
- Approved: A, B. [measured] journal of bc250-core-unlock: every power-off resets the core
  mask to 0x77 (boots -3 and -1), so with this toolkit's software unlock a hibernation also
  comes back 6c/12t, and upstream does not offline the spare CPUs before hibernating (it saw
  a hang in that state). B dropped: S3 stays the default; install forces s3 when the core
  unlock is installed.
- Implemented in start.sh: install_bc250_sleep / revert_bc250_sleep / sleep_installed /
  sleep_present / run_sleep_menu (Extras → S), sleep_acpi_readd in install_acpi_fix,
  run_revert_acpi_fix removes Sleep first, Revert All, recovery emergency_revert. No keep-list
  entry: upstream ships /etc/atomic-update.conf.d/bc250-sleep.conf. Pinned commit sha256
  verified by download. bash -n start.sh + generated recovery script OK.
