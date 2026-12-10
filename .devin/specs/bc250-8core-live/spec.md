# Spec: bc250-8core-live (8 cores back after S3, without a reboot)

> Status: investigation — awaiting user decision on which path (if any) to try
> Created: 2026-12-09 · Owner: user ("nova busca na web e investigação para criar o live do 8 cores")

## Goal
After an S3 resume, bring CPUs 6/7/14/15 (the 2 unlocked cores) back online live, so the
board runs 8c/16t without a reboot. Today every power-off resets the core-enable mask to
0x77 (6c); the toolkit's `bc250-core-unlock` rewrites 0xFF but it only takes effect at the
next enumeration (reboot), and S3 resume does not re-enumerate.

## What is now established (web + firmware RE, 2026-12-09)
Sources: rw-r-r-0644 (bc250-core-unlock, bc250-smu-unlock, amd_smu_reverse_engineering),
RescueMei DXE/DXEv2, Hexxeh EFI, GabriWar, superkeka/bc250-sleep docs/s3-cores.md.

- The 2 cores are not fused; masked by SMN `0x0115A870` (0x77 → 0xFF). Written only through
  the SMU, via `PPSMC_MSG_SetCoreEnableMask` (queue 0 msg 0x2C; the public scripts use the
  ungated q3 msg 0x98 arbitrary-SMN-write primitive to poke the same register).
- [firmware RE] The 0x2C handler (fw addr 0x30124) only stores the mask byte to an SMU RAM
  shadow (`s32i a8,a9,0x34`) and calls a helper. It does not power a core on by itself.
- [measured upstream, s3-cores.md] CPU topology is fixed at reset. The PSP releases the x86
  cores from reset at boot. After S3 resume the firmware does NOT re-run that release:
  - writing the mask live post-resume: both read back 0xFF, but CPUs 6/7/14/15 still
    "failed to report alive" — the register shows state, does not set it;
  - every attempt that forced a reset into the S3-resume path to re-release cores hung the
    board (needs a power cut, which clears BIOS/S3). 7 approaches tried, all rejected.
- [inferred, consistent] A pure-Linux / live "8 cores after S3 without any reset" does not
  exist in anything public and the firmware evidence says the core-release step is simply
  not on the S3 resume path. Writing 0xFF live is necessary but NOT sufficient.

## Paths that could reach the user's goal (ranked)
A. **Permanent unlock at every boot via firmware (DXE) or EFI shim** → hibernation returns
   with 8 cores (it goes through a full boot = PSP release). S3 still returns 6c.
   - RescueMei DXEv2 (BIOS mod, needs SPI flash + full backup) or Hexxeh EFI shim (no flash;
     a freestanding EFI app before GRUB that writes 0xFF and warm-reboots once).
   - Risk: BIOS mod bricks without an external SPI programmer; EFI shim adds a warm reboot at
     each cold boot. Neither makes S3 live — only removes the toolkit's post-boot rewrite and
     fixes hibernation's core count.
B. **S3 → hibernate swap when the unlock is active** (no new unlock tech): keep S3 for speed
   but, when 8c matters, use hibernation, which already returns 8c on a board whose unlock is
   at boot level (path A). Pure config; safe; this is what bc250-sleep's mode switch does.
C. **Live re-release experiment (unproven, risky)**: after resume, write 0xFF via the SMU
   AND try to drive the PSP/SMU core-release the firmware skips on S3. No public primitive
   does this; would need more SMU RE (the q0 0x2C helper + PSP mailbox). High chance of a
   hang that needs a power cut (resets BIOS). NOT for a daily driver without a recovery plan
   (external SPI programmer, full flash backup).

## Recommendation
Not implement C blind. Offer A (Hexxeh EFI shim — reversible, no flashing) + B as the real
way to "have 8 cores after sleep": cold boot and hibernate come up 8c, S3 stays fast at 6c.
If the user wants to pursue C as research, do it only with a flash backup and SPI recovery.

## Open questions for the user
1. Accept that true S3-resume-live 8c is not available, and take A+B (8c on
   hibernate/boot, 6c on S3)?  2. Or fund the C research path (risky, daily driver)?
