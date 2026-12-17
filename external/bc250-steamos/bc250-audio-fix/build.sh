#!/bin/bash
# Build the patched amdgpu.ko against the RUNNING kernel — README runbook
# ("Rebuilding after a SteamOS update") steps 3-8 as code, with every step's
# postcondition asserted. Steps 1-2 stay manual (fetch Valve's source for the
# running kernel, extract the dep packages into deps/); this script verifies
# their results and refuses to continue on any mismatch.
#
#   ./build.sh [--prepare-only]
#              [--allow-missing-symvers] [kernel-tree]
#
# --prepare-only stops after producing an exact external-module Kbuild tree;
# AIC8800 uses this when Valve omitted the matching headers package.
# --allow-missing-symvers is the AIC8800-only fast path. It requires
# --prepare-only and is safe only when CONFIG_MODVERSIONS is disabled.
#
# --gfx1013 applies the GFX1013 compute queue fix patches (3 patches from
# bc250-gfx1013-fix): repairs compute queue lifecycle on BC-250 for async
# compute support on BC-250. When --gfx1013 is used alone, audio fix
# patches are NOT applied. Use --gfx1013 --audio to apply both sets of patches.
#
# Run on the BC-250 itself, as the normal user: the running kernel's
# /proc/config.gz and `uname -r` are the ground truth everything is checked
# against. On success amdgpu.ko.zst here is replaced — but only after the
# fresh module passes the same guards install.sh runs (check-module.sh).
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
REL=$(uname -r)

die()  { echo "FATAL: $*" >&2; exit 1; }
step() { echo; echo "==> $*"; }

# modules_prepare builds host-side tools (notably tools/bpf/resolve_btfids,
# needed when CONFIG_DEBUG_INFO_BTF_MODULES is set) against tools/lib/bpf/,
# whose Makefile hardcodes -Werror with no WERROR=0 escape hatch (unlike its
# sibling tools/lib/{subcmd,api}/Makefile, which already guard it). libbpf.c's
# kallsyms/path-resolution helpers trip -Wdiscarded-qualifiers on some
# gcc/glibc combinations (varies with the exact kernel commit fetched for the
# running release, and the host toolchain snapshot), turning a harmless
# warning in a build-only helper binary into a fatal error that aborts the
# whole module build before amdgpu is even touched. Relax -Werror for this
# host tool only; it has no bearing on the compiled amdgpu.ko.
relax_libbpf_host_tool_werror() {
    local mk="tools/lib/bpf/Makefile"
    [ -f "$mk" ] || return 0
    grep -q '^override CFLAGS += -Werror -Wall$' "$mk" || return 0
    sed -i 's/^override CFLAGS += -Werror -Wall$/override CFLAGS += -Wall/' "$mk"
    echo "relaxed -Werror in tools/lib/bpf/Makefile (host-tool build only, does not affect amdgpu.ko)"
}

WITH_GFX1013=0
WITH_AUDIO=0
# DSC and PCON HDMI 2.1 are one feature: the DSC patch depends on
# dc->config.bc250_hdmi21, which the PCON patch adds, and both are gated at
# runtime by amdgpu.bc250_hdmi21. Either flag enables the pair.
WITH_DSC_HDMI21=0
NO_SS=0
NO_TELEMETRY=0
NO_TTM=0
NO_SCLK=0
NO_KFD=0
WITH_VCN=0
PREPARE_ONLY=0
ALLOW_MISSING_SYMVERS=0
ARGS=()
for a in "$@"; do
    case "$a" in
        --gfx1013)        WITH_GFX1013=1 ;;
        --audio)          WITH_AUDIO=1 ;;
        --dsc)            WITH_DSC_HDMI21=1 ;;
        --dsc-pcon)       WITH_DSC_HDMI21=1 ;;
        --no-ss)          NO_SS=1 ;;
        --no-telemetry)   NO_TELEMETRY=1 ;;
        --no-ttm)         NO_TTM=1 ;;
        --no-sclk)        NO_SCLK=1 ;;
        --no-kfd)         NO_KFD=1 ;;
        --vcn)            WITH_VCN=1 ;;
        --prepare-only)   PREPARE_ONLY=1 ;;
        --allow-missing-symvers) ALLOW_MISSING_SYMVERS=1 ;;
        *)                ARGS+=("$a") ;;
    esac
done

# Default: apply audio fix patches unless --gfx1013 is used alone
if [ "$WITH_GFX1013" = 1 ] && [ "$WITH_AUDIO" = 0 ]; then
    WITH_AUDIO=0
else
    WITH_AUDIO=1
fi
[ "${#ARGS[@]}" -le 1 ] || die "usage: $0 [--prepare-only] [--allow-missing-symvers] [kernel-tree]"
[ "$ALLOW_MISSING_SYMVERS" = 0 ] || [ "$PREPARE_ONLY" = 1 ] \
    || die "--allow-missing-symvers requires --prepare-only"
TREE_ARG=${ARGS[0]:-$HERE/valve-kernel}
TREE=$(cd "$TREE_ARG" 2>/dev/null && pwd) || die "kernel tree not found: $TREE_ARG"

step "preflight"
[ -r /proc/config.gz ] || die "no /proc/config.gz — run this on the BC-250, not a dev machine"
[ "$(id -u)" != 0 ] || die "build as the normal user; privileged prerequisite and install steps use sudo"
"$HERE/ensure-build-prereqs.sh"
grep -q '^VERSION' "$TREE/Makefile" 2>/dev/null || die "$TREE is not a kernel tree"

# sha embedded in the running release, e.g. ...-g57ac0765fe0d
case "$REL" in
    *-g*) SHA=${REL##*-g} ;;
    *)    die "cannot find -g<sha> suffix in '$REL'" ;;
esac

# The tree's .git may be live or parked (README step 5b). Find it to verify
# the checked-out commit matches the running kernel — the benign-looking
# mismatch here is what turns into a vermagic reject at boot.
PARKED=$TREE-dot-git
[ -d "$TREE/.git" ] && [ -d "$PARKED" ] && die "both $TREE/.git and $PARKED exist — resolve by hand first"
if   [ -d "$TREE/.git" ]; then GITDIR=$TREE/.git
elif [ -d "$PARKED" ];    then GITDIR=$PARKED
else die "no .git for $TREE (live or parked at $PARKED) — need it to verify the checked-out commit"
fi
FULLSHA=$(git --git-dir="$GITDIR" rev-parse HEAD)
[[ "$FULLSHA" == "$SHA"* ]] || die "tree is at $FULLSHA but running kernel is -g$SHA — fetch and check out the matching source (runbook step 1)"
echo "tree commit matches running kernel: $SHA"

step "build environment (runbook step 3)"
# build-env.sh fails loudly if pahole/bc are missing — pahole invisible to
# Kconfig means BTF and with it CONFIG_SCHED_CLASS_EXT get dropped SILENTLY.
# shellcheck source=bc250-audio-fix/build-env.sh
source "$HERE/build-env.sh"
# Ambient cross-build or output-directory settings would silently prepare a
# tree that differs from the native running kernel.
unset LOCALVERSION KERNELRELEASE KBUILD_OUTPUT ARCH SRCARCH CROSS_COMPILE LLVM LLVM_IAS KCONFIG_CONFIG

step "park .git so setlocalversion can't append -dirty (runbook step 5b)"
if [ -d "$TREE/.git" ]; then
    mv "$TREE/.git" "$PARKED"
    echo "parked $TREE/.git -> $PARKED"
else
    echo "already parked: $PARKED"
fi
echo "-g$SHA" > "$TREE/localversion.30-scm"

FULL_BUILD_REQUIRED=$TREE/.bc250-full-build-required
FULL_BUILD_STAMP=$TREE/.bc250-full-build-stamp
FULL_BUILD_PROGRESS=$TREE/.bc250-full-build-in-progress
if [ -f "$FULL_BUILD_REQUIRED" ]; then
    if ! git --git-dir="$GITDIR" --work-tree="$TREE" diff --quiet HEAD -- . \
        && [ "$TREE" != "$HERE/valve-kernel" ] \
        && [ ! -f "$TREE/.bc250-managed-tree" ]; then
        die "$TREE has tracked changes and is not a toolkit-managed tree; refusing to discard them for the full build"
    fi
    git --git-dir="$GITDIR" --work-tree="$TREE" checkout -qf "$FULLSHA"
fi

cd "$TREE"
BASE=$(make -s kernelversion)
[[ "$REL" == "$BASE"* ]] || die "running kernel '$REL' does not start with tree version '$BASE' — wrong source tree"

# Valve's 7.3 kernels enable Rust (CONFIG_RUST=y). Without the exact rustc,
# `make olddefconfig` silently DROPS every Rust option, so the module would be
# built against a configuration that differs from the running kernel
# (CONFIG_MODVERSIONS is off there, so nothing would catch it at load time).
# Build against Valve's prepared Kbuild headers instead — the same approach
# keyboardspecialist/bc250-steamos took in v0.40.2. The patched amdgpu source
# from $TREE is compiled as an external module (M=) inside that headers tree.
HDR_DIR=
KBUILD_TREE=$TREE
# 7.2 kernels keep the proven olddefconfig path below; only 7.3+ uses the
# headers path. (grep -c, not -q: under pipefail an early grep exit SIGPIPEs
# zcat and the test would fail at random.)
if [[ "$REL" =~ ^7\.([0-9]+)\. ]] && (( BASH_REMATCH[1] >= 3 )) \
    && [ "$(zcat /proc/config.gz | grep -cx 'CONFIG_RUST=y')" = 1 ] \
    && [ "$PREPARE_ONLY" = 0 ] && [ ! -f "$FULL_BUILD_REQUIRED" ]; then
    step "prepare exact Valve Kbuild headers (Rust-enabled kernel — no olddefconfig)"
    [[ "$REL" =~ ^(.+)-([^-]+)-neptune-([0-9]+)-g[0-9a-f]+$ ]] \
        || die "cannot derive the headers package name from $REL"
    PKGVER=${BASH_REMATCH[1]//-/.}
    HDRPKG=linux-neptune-${BASH_REMATCH[3]}-headers-$PKGVER-${BASH_REMATCH[2]}-x86_64.pkg.tar.zst
    MEMBER=usr/lib/modules/$REL/build
    if [ ! -f "$HERE/$HDRPKG" ]; then   # 7.2.15-valve1-nofrl -> 7.2.15.valve1nofrl
        PKGVER=${BASH_REMATCH[1]/-/.}; PKGVER=${PKGVER//-/}
        HDRPKG=linux-neptune-${BASH_REMATCH[3]}-headers-$PKGVER-${BASH_REMATCH[2]}-x86_64.pkg.tar.zst
    fi
    [ -f "$HERE/$HDRPKG" ] || die "missing $HDRPKG — run fetch-sources.sh first"
    HDR_DIR=$(mktemp -d)
    trap 'rm -rf "$HDR_DIR"' EXIT
    tar --zstd -xf "$HERE/$HDRPKG" -C "$HDR_DIR" "$MEMBER" \
        || die "could not extract the Kbuild headers from $HDRPKG"
    KBUILD_TREE=$HDR_DIR/$MEMBER
    [ "$(cat "$KBUILD_TREE/include/config/kernel.release")" = "$REL" ] \
        || die "headers target a different kernel release"
    zcat /proc/config.gz > "$HDR_DIR/running.config"
    cmp -s "$HDR_DIR/running.config" "$KBUILD_TREE/.config" \
        || die "headers .config differs from the running kernel"
    cmp -s Module.symvers "$KBUILD_TREE/Module.symvers" \
        || die "headers Module.symvers differs from the fetched symbol table"
    grep -q '^#define CONFIG_SCHED_CLASS_EXT 1' "$KBUILD_TREE/include/generated/autoconf.h" \
        || die "CONFIG_SCHED_CLASS_EXT missing from the headers' autoconf.h"
    grep -qF "\"$REL\"" "$KBUILD_TREE/include/generated/utsrelease.h" \
        || die "headers utsrelease.h does not carry $REL"
    # amdgpu's trace headers resolve drivers/gpu/drm/amd relative to the Kbuild
    # tree's include/trace/define_trace.h — point that path at the patched source.
    mv "$KBUILD_TREE/drivers/gpu/drm/amd" "$HDR_DIR/amd-header-skeleton"
    ln -s "$TREE/drivers/gpu/drm/amd" "$KBUILD_TREE/drivers/gpu/drm/amd"
    CONFIG_HASH=$(sha256sum "$KBUILD_TREE/.config" | awk '{print $1}')
    FINGERPRINT=$(printf '%s\n%s\n%s\n' "$REL" "$FULLSHA" "$CONFIG_HASH")
    echo "exact kernel release, config and symbol table verified: $REL"
else
    step "configure from the running kernel (runbook step 4)"
    # Clean stale kconfig artifacts — if the tree was previously built with a
    # different flex/bison, the generated .o files won't link (undefined refs to
    # zconf_fopen, yylineno, cur_filename, etc). Force regeneration.
    rm -f scripts/kconfig/*.o scripts/kconfig/conf \
          scripts/kconfig/lexer.lex.c scripts/kconfig/parser.tab.[ch]
    zcat /proc/config.gz > .config.running
    cp .config.running .config
    make olddefconfig
    grep -q '^CONFIG_SCHED_CLASS_EXT=y' .config \
        || die "CONFIG_SCHED_CLASS_EXT lost in olddefconfig — pahole/BTF problem (see README): refusing to build an ABI-incompatible module"
    echo "CONFIG_SCHED_CLASS_EXT=y survived olddefconfig"

    step "pin the release string (runbook step 5a)"
    MIDDLE=${REL#"$BASE"}       # e.g. -1-neptune-616-g<sha>
    MIDDLE=${MIDDLE%-g"$SHA"}   # e.g. -1-neptune-616
    rm -f localversion.10-pkgrel localversion.20-pkgname
    if [[ "$MIDDLE" == *-neptune-616 ]]; then
        # match the Arch packaging's file split (cosmetic — setlocalversion just
        # concatenates localversion* in lexical order)
        echo "${MIDDLE%-neptune-616}" > localversion.10-pkgrel
        echo "-neptune-616"           > localversion.20-pkgname
    elif [ -n "$MIDDLE" ]; then
        echo "$MIDDLE" > localversion.10-pkgrel
    fi
    KREL=$(make -s kernelrelease)
    [ "$KREL" = "$REL" ] || die "kernelrelease '$KREL' != running '$REL' — localversion pinning failed"
    echo "kernelrelease matches: $KREL"

    step "Module.symvers (runbook step 6)"
    if [ -f "$FULL_BUILD_REQUIRED" ]; then
        CONFIG_DRIFT=$(scripts/diffconfig .config.running .config) \
            || die "could not compare the running and prepared kernel configs"
        [ -z "$CONFIG_DRIFT" ] \
            || die "olddefconfig changed the running kernel configuration; refusing an ABI-uncertain full build: $CONFIG_DRIFT"
    fi
    rm -f .config.running
    CONFIG_HASH=$(sha256sum .config | awk '{print $1}')
    FINGERPRINT=$(printf '%s\n%s\n%s\n' "$REL" "$FULLSHA" "$CONFIG_HASH")
fi

verify_symvers() {
    [ -s Module.symvers ] || return 1
    awk -F '\t' '
        NF >= 4 && $3 == "vmlinux" { builtin=1 }
        NF >= 4 && $3 != "vmlinux" { modular=1 }
        END { exit !(builtin && modular) }
    ' Module.symvers
}

if [ -f "$FULL_BUILD_REQUIRED" ]; then
    CACHED=
    if [ -s "$FULL_BUILD_STAMP" ] \
        && [ "$(cat "$FULL_BUILD_STAMP")" = "$FINGERPRINT" ] \
        && verify_symvers; then
        CACHED=1
        echo "reusing full-build Module.symvers for $REL"
    fi

    if [ -z "$CACHED" ] \
        && [ "$PREPARE_ONLY" = 1 ] \
        && [ "$ALLOW_MISSING_SYMVERS" = 1 ] \
        && grep -qx '# CONFIG_MODVERSIONS is not set' .config; then
        rm -f Module.symvers "$FULL_BUILD_STAMP"
        SYMVERS_OPTIONAL=1
        echo "exact headers are unavailable; preparing the Wi-Fi Kbuild tree without Module.symvers"
        echo "AIC8800 will defer exported-symbol checks to the running kernel"
    elif [ -z "$CACHED" ]; then
        for tool in make gcc ld ar nm objcopy objdump strip perl python3 cpio flex bison msgfmt; do
            command -v "$tool" >/dev/null || die "$tool is required for the full kernel-build fallback"
        done

        MIN_GB=${FULL_BUILD_MIN_FREE_GB:-40}
        [[ "$MIN_GB" =~ ^[0-9]+$ ]] || die "FULL_BUILD_MIN_FREE_GB must be a non-negative integer"
        FREE_KB=$(df -Pk "$TREE" | awk 'NR == 2 { print $4 }')
        [ -n "$FREE_KB" ] || die "could not determine free space for $TREE"
        [ "$FREE_KB" -ge "$((MIN_GB * 1024 * 1024))" ] \
            || die "full kernel build needs about ${MIN_GB} GiB free (override with FULL_BUILD_MIN_FREE_GB)"

        JOBS=${FULL_BUILD_JOBS:-$(nproc)}
        [[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || die "FULL_BUILD_JOBS must be a positive integer"
        if [ -z "${FULL_BUILD_JOBS:-}" ] && [ "$JOBS" -gt 8 ]; then
            JOBS=8
        fi

        if [ -s "$FULL_BUILD_PROGRESS" ] \
            && [ "$(cat "$FULL_BUILD_PROGRESS")" = "$FINGERPRINT" ]; then
            echo "resuming the interrupted full kernel build"
        else
            make clean
            printf '%s' "$FINGERPRINT" > "$FULL_BUILD_PROGRESS"
        fi

        echo "WARNING: exact headers are unavailable; building the complete kernel."
        echo "         This can take hours and use tens of GiB (jobs: $JOBS)."
        make -j"$JOBS" all
        verify_symvers || die "full build did not produce a complete Module.symvers"
        [ "$(cat include/config/kernel.release)" = "$REL" ] \
            || die "full build generated the wrong kernel release"

        cp Module.symvers .bc250-Module.symvers.saved
        make clean
        mv .bc250-Module.symvers.saved Module.symvers
        printf '%s' "$FINGERPRINT" > "$FULL_BUILD_STAMP"
        rm -f "$FULL_BUILD_PROGRESS"
        echo "generated Module.symvers from the exact source"
    fi
fi

if [ -s Module.symvers ]; then
    echo "Module.symvers present ($(wc -l < Module.symvers | tr -d ' ') symbols)"
elif [ "${SYMVERS_OPTIONAL:-0}" = 1 ]; then
    echo "Module.symvers intentionally omitted for Wi-Fi"
else
    die "Module.symvers missing from tree root — the headers package is unavailable and no full-build fallback was requested"
fi

if [ "$PREPARE_ONLY" = 1 ]; then
    step "modules_prepare + config re-verify"
    relax_libbpf_host_tool_werror
    make -j"$(nproc)" modules_prepare
    grep -q '^#define CONFIG_SCHED_CLASS_EXT 1' include/generated/autoconf.h \
        || die "CONFIG_SCHED_CLASS_EXT missing from autoconf.h after modules_prepare"
    grep -qF "\"$REL\"" include/generated/utsrelease.h \
        || die "utsrelease.h does not carry $REL"
    if [ "${SYMVERS_OPTIONAL:-0}" = 1 ]; then
        grep -qx '# CONFIG_MODVERSIONS is not set' .config \
            || die "CONFIG_MODVERSIONS changed during modules_prepare"
        ! grep -q '^CONFIG_MODVERSIONS=' include/config/auto.conf \
            || die "CONFIG_MODVERSIONS unexpectedly enabled during modules_prepare"
    fi
    echo "prepared exact Kbuild tree: $TREE"
    exit 0
fi

step "reset patched files to pristine before applying the patch stack"
# This tree is reused across runs (fetch-sources.sh skips re-checkout when
# already at the right kernel commit) for speed. If a vendored patch's
# *content* changes between runs -- not just the kernel commit -- the file
# left over from a previous build can be in a state that neither applies
# nor reverses cleanly against the new patch text ("tree has drifted").
# Reset exactly the files our patch stack touches to their pristine
# tree-checked-out state first, so patch application is deterministic no
# matter what a previous run left behind.
if [ "$WITH_AUDIO" = 1 ]; then
    git --git-dir="$PARKED" --work-tree="$TREE" checkout -f -- \
        drivers/gpu/drm/amd/pm/swsmu/smu11/cyan_skillfish_ppt.c \
        drivers/gpu/drm/amd/pm/swsmu/inc/pmfw_if/smu11_driver_if_cyan_skillfish.h \
        drivers/gpu/drm/amd/display/dc/clk_mgr/dcn201/dcn201_clk_mgr.c \
        drivers/gpu/drm/amd/display/dc/clk_mgr/clk_mgr.c \
        drivers/gpu/drm/amd/display/amdgpu_dm/amdgpu_dm.c
fi
if [ "$WITH_GFX1013" = 1 ]; then
    git --git-dir="$PARKED" --work-tree="$TREE" checkout -f -- \
        drivers/gpu/drm/amd/amdgpu/gmc_v10_0.c \
        drivers/gpu/drm/amd/amdgpu/amdgpu_gem.c \
        drivers/gpu/drm/amd/amdgpu/amdgpu_gmc.h \
        drivers/gpu/drm/amd/amdgpu/amdgpu_vm.c \
        drivers/gpu/drm/amd/amdgpu/amdgpu_vm.h \
        drivers/gpu/drm/amd/amdgpu/amdgpu_vm_pt.c \
        drivers/gpu/drm/amd/amdgpu/amdgpu_vm_sdma.c \
        include/uapi/drm/amdgpu_drm.h \
        drivers/gpu/drm/amd/amdgpu/amdgpu_amdkfd.c \
        drivers/gpu/drm/amd/amdgpu/amdgpu_ctx.c \
        drivers/gpu/drm/amd/amdgpu/amdgpu_gfx.c \
        drivers/gpu/drm/amd/amdgpu/gfx_v10_0.c \
        drivers/gpu/drm/amd/amdkfd/kfd_chardev.c \
        drivers/gpu/drm/amd/amdkfd/kfd_device_queue_manager.c \
        drivers/gpu/drm/amd/amdkfd/kfd_device_queue_manager.h \
        drivers/gpu/drm/amd/amdkfd/kfd_events.c \
        drivers/gpu/drm/amd/amdkfd/kfd_int_process_v10.c \
        drivers/gpu/drm/amd/amdkfd/kfd_priv.h \
        drivers/gpu/drm/amd/amdgpu/Makefile \
        drivers/gpu/drm/amd/amdgpu/amdgpu_kms.c \
        drivers/gpu/drm/amd/amdgpu/amdgpu_gem.h \
        drivers/gpu/drm/amd/amdgpu/amdgpu_device.c
    # 0023 adds these files: gone, so it applies again from the pristine tree
    rm -f "$TREE"/drivers/gpu/drm/amd/amdgpu/amdgpu_bc250_winmap.[ch]
fi

# TTM NULL-page guard and SCLK range are always applied
git --git-dir="$PARKED" --work-tree="$TREE" checkout -f -- \
    drivers/gpu/drm/amd/amdgpu/amdgpu_ttm.c \
    drivers/gpu/drm/amd/amdgpu/amdgpu.h \
    drivers/gpu/drm/amd/amdgpu/amdgpu_drv.c \
    drivers/gpu/drm/amd/pm/swsmu/smu11/cyan_skillfish_ppt.c \
    drivers/gpu/drm/amd/pm/swsmu/inc/pmfw_if/smu11_driver_if_cyan_skillfish.h \
    drivers/gpu/drm/amd/pm/swsmu/inc/smu_types.h \
    drivers/gpu/drm/amd/display/amdgpu_dm/amdgpu_dm.c \
    drivers/gpu/drm/amd/display/amdgpu_dm/amdgpu_dm_helpers.c \
    drivers/gpu/drm/amd/display/dc/core/dc_resource.c \
    drivers/gpu/drm/amd/display/dc/dc.h \
    drivers/gpu/drm/amd/display/dc/dio/dcn10/dcn10_stream_encoder.c \
    drivers/gpu/drm/amd/display/dc/dio/dcn20/dcn20_stream_encoder.h \
    drivers/gpu/drm/amd/display/dc/resource/dcn201/dcn201_resource.c \
    drivers/gpu/drm/amd/display/dc/link/link_dpms.c \
    drivers/gpu/drm/amd/display/dc/link/protocols/link_dp_capability.c \
    drivers/gpu/drm/amd/display/dc/link/protocols/link_dp_training.c \
    drivers/gpu/drm/amd/display/dc/link/protocols/link_hdmi_frl.c \
    drivers/gpu/drm/amd/display/dc/link/link_detection.c \
    drivers/gpu/drm/amd/display/dc/link/link_validation.c \
    drivers/gpu/drm/amd/amdgpu/amdgpu_discovery.c \
    drivers/gpu/drm/amd/amdgpu/amdgpu_ucode.c \
    drivers/gpu/drm/amd/amdgpu/amdgpu_vcn.c \
    drivers/gpu/drm/amd/amdgpu/amdgpu_psp.c \
    drivers/gpu/drm/amd/amdgpu/vcn_v2_0.c \
    drivers/crypto/ccp/psp-dev.c \
    drivers/crypto/ccp/sp-pci.c

# MastaG 0039/0041/0042 ports (7.2.7, applied last): reset every file they touch, so a
# re-run starts them from pristine like the rest of the stack.
MASTAG_LATE_PATCHES=(
    "$HERE/0018-amdgpu-dm-rgba8888.patch"
    "$HERE/0019-bc250-kfd-align-dword.patch"
    "$HERE/0020-bc250-hdr10plus-vsif.patch"
    # linux-cachyos-bc250 fixes of 2026-12-12 for 0019 (ALIGN vs UNRESERVE_VMID) and 0020
    # (HDR10+ property per device)
    "$HERE/0026-bc250-kfd-align-lock.patch"
    "$HERE/0027-bc250-hdr10plus-prop-per-device.patch"
    # linux-cachyos-bc250 0010 of 2026-12-16 (kalpakprod #35): VID/clock order on OD commit
    "$HERE/0028-bc250-od-commit-order.patch"
)
case "$BASE" in
    7.2.7|7.2.7-*)
        mapfile -t MASTAG_LATE_FILES < <(sed -n 's#^+++ b/##p' "${MASTAG_LATE_PATCHES[@]}" | sort -u)
        git --git-dir="$PARKED" --work-tree="$TREE" checkout -f -- "${MASTAG_LATE_FILES[@]}" ;;
esac

if [ "$WITH_AUDIO" = 1 ]; then
    if [ "$NO_TELEMETRY" = 1 ]; then
        step "skipping Cyan Skillfish telemetry+cache patch (--no-telemetry requested)"
        case "$BASE" in
            7.2.*|7.3.*)  METRICS_PATCH=$HERE/bc250-cyan-skillfish-telemetry-cache-7.2.patch ;;
            *)      METRICS_PATCH=$HERE/bc250-cyan-skillfish-telemetry-cache.patch ;;
        esac
        if patch -p1 -R --dry-run --fuzz=3 -s -f < "$METRICS_PATCH" >/dev/null 2>&1; then
            patch -p1 -R --fuzz=3 -s < "$METRICS_PATCH"
            echo "Cyan Skillfish telemetry+cache patch REVERSED (leftover from a previous build)"
        fi
    else
        step "apply Cyan Skillfish consolidated telemetry + cache patch"
        case "$BASE" in
            7.2.*|7.3.*)  METRICS_PATCH=$HERE/bc250-cyan-skillfish-telemetry-cache-7.2.patch ;;
            *)      METRICS_PATCH=$HERE/bc250-cyan-skillfish-telemetry-cache.patch ;;
        esac

        if patch -p1 -R --dry-run --fuzz=3 -s -f < "$METRICS_PATCH" >/dev/null 2>&1; then
            echo "Cyan Skillfish telemetry+cache patch already applied"
        elif patch -p1 --dry-run --fuzz=3 -s -f < "$METRICS_PATCH" >/dev/null 2>&1; then
            patch -p1 --fuzz=3 -s < "$METRICS_PATCH"
            echo "Cyan Skillfish telemetry+cache patch applied"
        else
            die "Cyan Skillfish telemetry+cache patch neither applies nor reverses cleanly — tree has drifted; inspect by hand"
        fi
    fi

    # DP spread spectrum disable is upstream since kernel 7.2
    if [ "$NO_SS" = 0 ]; then
        _ss_major=$(echo "$BASE" | cut -d. -f1)
        _ss_minor=$(echo "$BASE" | cut -d. -f2)
        if [ "$_ss_major" -gt 7 ] || { [ "$_ss_major" -eq 7 ] && [ "$_ss_minor" -ge 2 ]; }; then
            step "skipping DP spread spectrum disable patch (upstream since kernel 7.2)"
            NO_SS=1
        fi
    fi

    if [ "$NO_SS" = 1 ]; then
        step "skipping DP spread spectrum disable patch (--no-ss requested)"
        DM_SS_PATCH=$HERE/bc250-dp-audio-dm-ignore-ss.patch
        if patch -p1 -R --dry-run --fuzz=3 -s -f < "$DM_SS_PATCH" >/dev/null 2>&1; then
            patch -p1 -R --fuzz=3 -s < "$DM_SS_PATCH"
            echo "DM spread spectrum patch REVERSED (leftover from a previous build)"
        fi
    else
        step "apply DP spread spectrum disable patch (amdgpu_dm)"
        DM_SS_PATCH=$HERE/bc250-dp-audio-dm-ignore-ss.patch
        if patch -p1 -R --dry-run --fuzz=3 -s -f < "$DM_SS_PATCH" >/dev/null 2>&1; then
            echo "DM spread spectrum patch already applied"
        elif patch -p1 --dry-run --fuzz=3 -s -f < "$DM_SS_PATCH" >/dev/null 2>&1; then
            patch -p1 --fuzz=3 -s < "$DM_SS_PATCH"
            echo "DM spread spectrum patch applied"
        else
            die "DM spread spectrum patch neither applies nor reverses cleanly — tree has drifted; inspect by hand"
        fi
    fi

fi

if [ "$WITH_AUDIO" = 0 ]; then
    step "skipping audio fix patches (--audio not requested)"
fi

step "GFX1013 compute queue fix patches (async compute support)"
# Patches that repair compute queue lifecycle on BC-250. The mmio-pasid-route
# fix (0001) routes PASID TLB flushes through MMIO instead of KIQ for GFX1013,
# preventing soft lockups under sustained compute workloads. The vendored
# valve-kernel tree does NOT include this fix, so it must be applied here.
# Requires matching Mesa/RADV patches for full async compute functionality.
#
# The KFD EOP-events patch is our 7.2 port of MastaG's linux-cachyos-bc250
# kernel-7.3 patch 0024; on a 7.3 tree the ported context drifted, so use his
# original verbatim (verified to apply against linux-neptune 7.3.1-valve3).
case "$BASE" in
    7.3.*)  KFD_EOP_PATCH=$HERE/mastag/kernel-7.3/0024-bc250-kfd-eop-events.patch ;;
    *)      KFD_EOP_PATCH=$HERE/0008-bc250-kfd-eop-events.patch ;;
esac
GFX1013_PATCHES=(
    "$HERE/0001-gfx1013-mmio-pasid-route.patch"
    "$HERE/0002-gfx1013-compute-gfxoff-guard.patch"
    "$HERE/0003-gfx1013-scoped-pasid-type0.patch"
    # MastaG linux-cachyos-bc250 series (kernel 7.3), ported to 7.2; all
    # default-inert tunables/fixes for the KFD/compute path. 0005 and 0009
    # must stay ordered: 0009 anchors on the bc250_tlb_flush_type block 0005
    # adds, and both need 0003's gmc_v10_0_flush_gpu_tlb_internal refactor.
    "$HERE/0004-bc250-kfd-nohws-vmid-flush.patch"
    "$HERE/0005-bc250-gmc-flush-type-knob.patch"
    "$HERE/0006-bc250-gmc-kfd-vmid-mmio-flush.patch"
    "$HERE/0007-bc250-gfx10-second-gfx-ring.patch"
    "$KFD_EOP_PATCH"
    "$HERE/0009-bc250-mtype-rw-c-rw-s.patch"
)
# MastaG linux-cachyos-bc250 0032-0038 + 0040 (KytyPS5-Native streaming:
# deferred TLB flush, partial-unmap/huge-PDE remainders, live VM flush,
# prefault/huge-fault knobs), ported to Valve 7.2.7's amdgpu_vm_update_ctx.
# All opt-in or auto-detected by Kyty via /sys/module/amdgpu/parameters
# markers; inert for everything else. Ported/verified against 7.2.7 only.
case "$BASE" in
    7.2.7|7.2.7-*)
        GFX1013_PATCHES+=(
            "$HERE/0010-bc250-gem-va-defer-tlb-flush.patch"
            "$HERE/0011-amdgpu-vm-keep-partial-unmap-remainders.patch"
            "$HERE/0012-bc250-gem-fault-prefault.patch"
            "$HERE/0013-amdgpu-vm-clear-freed-runs.patch"
            "$HERE/0014-bc250-vm-live-flush.patch"
            "$HERE/0015-bc250-gem-huge-fault.patch"
            "$HERE/0016-bc250-vm-live-flush-ack.patch"
            "$HERE/0017-amdgpu-vm-keep-huge-remainder.patch"
            # toolkit original: BO CPU mappings at 2 MiB-congruent addresses, so 0015's
            # 2 MiB fault applies (amdgpu.bc250_thp_align=0 turns it off)
            "$HERE/0021-bc250-thp-aligned-bo-mmap.patch"
            # toolkit original: 0015's 2 MiB fault waits for a reserved BO like the 4 KiB one
            # (amdgpu.bc250_huge_wait=0 turns it off)
            "$HERE/0022-bc250-huge-fault-wait-reserved.patch"
            # linux-cachyos-bc250 0044 (window map, DRM_IOCTL_AMDGPU_BC250_WINMAP) for
            # amdgpu.ko alone: no 0043 (CPU zaps coalesced instead), no onejob batch.
            # Off until amdgpu.bc250_winmap=1 (the game tune sets it while Kyty runs).
            "$HERE/0023-bc250-amdgpu-window-map.patch"
            # linux-cachyos-bc250 fixes of 2026-12-12 (PRs by kalpakprod): 0037/0040 for our
            # 0015/0017 (huge_zap use-after-free, fault bounds wraparound, both split ends
            # checked) and 0024 for our 0008 (EOP log event cleared with its event)
            "$HERE/0024-bc250-huge-fault-remainder-fixes.patch"
            "$HERE/0025-bc250-kfd-eop-event-clear.patch"
        ) ;;
    *)  echo "note: Kyty VM patches 0010-0017/0021-0025 are 7.2.7-only; skipped on $BASE" ;;
esac
if [ "$WITH_GFX1013" = 1 ]; then
    for p in "${GFX1013_PATCHES[@]}"; do
        if patch -p1 -R --dry-run --fuzz=3 -s -f < "$p" >/dev/null 2>&1; then
            echo "$(basename "$p") already applied"
        elif patch -p1 --dry-run --fuzz=3 -s -f < "$p" >/dev/null 2>&1; then
            patch -p1 --fuzz=3 -s < "$p"
            echo "$(basename "$p") applied"
        else
            die "$(basename "$p") neither applies nor reverses cleanly — tree has drifted; inspect by hand"
        fi
    done
else
    # Ensure GFX1013 patches are not present from a previous --gfx1013 build
    # (reverse order: later patches anchor on earlier ones)
    for (( i=${#GFX1013_PATCHES[@]}-1; i>=0; i-- )); do
        p=${GFX1013_PATCHES[i]}
        if patch -p1 -R --dry-run --fuzz=3 -s -f < "$p" >/dev/null 2>&1; then
            patch -p1 -R --fuzz=3 -s < "$p"
            echo "$(basename "$p") REVERSED (leftover from a previous --gfx1013 build)"
        fi
    done
fi

if [ "$NO_TTM" = 1 ]; then
    step "skipping TTM NULL-page guard patch (--no-ttm requested)"
    TTM_PATCH=$HERE/bc250-ttm-null-page-guard.patch
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$TTM_PATCH" >/dev/null 2>&1; then
        patch -p1 -R --fuzz=3 -s < "$TTM_PATCH"
        echo "TTM NULL-page guard patch REVERSED (leftover from a previous build)"
    fi
else
    step "apply TTM NULL-page guard patch (defensive)"
    TTM_PATCH=$HERE/bc250-ttm-null-page-guard.patch
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$TTM_PATCH" >/dev/null 2>&1; then
        echo "TTM NULL-page guard already applied"
    elif patch -p1 --dry-run --fuzz=3 -s -f < "$TTM_PATCH" >/dev/null 2>&1; then
        patch -p1 --fuzz=3 -s < "$TTM_PATCH"
        echo "TTM NULL-page guard applied"
    else
        die "TTM NULL-page guard neither applies nor reverses cleanly — tree has drifted; inspect by hand"
    fi
fi

if [ "$NO_SCLK" = 1 ]; then
    step "skipping SCLK range patch (--no-sclk requested)"
    SCLK_PATCH=$HERE/bc250-sclk-range.patch
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$SCLK_PATCH" >/dev/null 2>&1; then
        patch -p1 -R --fuzz=3 -s < "$SCLK_PATCH"
        echo "SCLK range patch REVERSED (leftover from a previous build)"
    fi
else
    step "apply Cyan Skillfish SCLK range patch (350-2230 MHz)"
    SCLK_PATCH=$HERE/bc250-sclk-range.patch
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$SCLK_PATCH" >/dev/null 2>&1; then
        echo "SCLK range patch already applied"
    elif patch -p1 --dry-run --fuzz=3 -s -f < "$SCLK_PATCH" >/dev/null 2>&1; then
        patch -p1 --fuzz=3 -s < "$SCLK_PATCH"
        echo "SCLK range patch applied"
    else
        die "SCLK range patch neither applies nor reverses cleanly — tree has drifted; inspect by hand"
    fi
fi

if [ "$NO_KFD" = 1 ]; then
    step "skipping KFD flush-TLB-by-runlist patch (--no-kfd requested)"
    KFD_PATCH=$HERE/bc250-kfd-flush-tlb-by-runlist.patch
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$KFD_PATCH" >/dev/null 2>&1; then
        patch -p1 -R --fuzz=3 -s < "$KFD_PATCH"
        echo "KFD flush-TLB-by-runlist patch REVERSED (leftover from a previous build)"
    fi
else
    step "apply KFD flush-TLB-by-runlist patch (opt-in ROCm/KFD workaround)"
    KFD_PATCH=$HERE/bc250-kfd-flush-tlb-by-runlist.patch
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$KFD_PATCH" >/dev/null 2>&1; then
        echo "KFD flush-TLB-by-runlist patch already applied"
    elif patch -p1 --dry-run --fuzz=3 -s -f < "$KFD_PATCH" >/dev/null 2>&1; then
        patch -p1 --fuzz=3 -s < "$KFD_PATCH"
        echo "KFD flush-TLB-by-runlist patch applied"
    else
        die "KFD flush-TLB-by-runlist patch neither applies nor reverses cleanly — tree has drifted; inspect by hand"
    fi
fi

# BC-250 PSP/CCP bind — upstream-bound carry (Mattia Tadini's linux-crypto
# series), always applied: a device-enable fix, not a workaround.
step "apply BC-250 PSP/CCP bind patch (crypto/ccp 1022:143e)"
PSP_CCP_PATCH=$HERE/bc250-psp-ccp.patch
if patch -p1 -R --dry-run --fuzz=3 -s -f < "$PSP_CCP_PATCH" >/dev/null 2>&1; then
    echo "PSP/CCP bind patch already applied"
elif patch -p1 --dry-run --fuzz=3 -s -f < "$PSP_CCP_PATCH" >/dev/null 2>&1; then
    patch -p1 --fuzz=3 -s < "$PSP_CCP_PATCH"
    echo "PSP/CCP bind patch applied"
else
    die "PSP/CCP bind patch neither applies nor reverses cleanly — tree has drifted; inspect by hand"
fi

# DSC + PCON HDMI 2.1 are one feature now (two patches, one amdgpu.bc250_hdmi21
# switch). The DSC patch reads dc->config.bc250_hdmi21, which the PCON patch
# adds, so PCON is applied first and reversed last.
PCON_PATCH=$HERE/bc250-dcn201-pcon-hdmi21.patch
DSC_PATCH=$HERE/bc250-dcn201-dsc-enable.patch
DSC_BPP_PATCH=$HERE/bc250-dsc-debugfs-bpp-sticky.patch
FRL_BPC_PATCH=$HERE/bc250-pcon-frl-bpc-cap.patch
# MastaG/dejan_994 CH7218 quirk — needs the PCON patch's bc250_hdmi21 plumbing,
# so it applies inside this block after it and reverses before it. The DSC
# decoder restore is unconditional on a detected CH7218 (it can never override
# a truthful report); only the converter-identity override is runtime-gated by
# amdgpu.bc250_ch7218_quirk (default 0).
CH7218_PATCH=$HERE/bc250-ch7218-pcon-quirk.patch
# MastaG opt-in force-DSC for PCONs hiding their decoder (Cable Matters
# VMM7100) — amdgpu.bc250_pcon_force_dsc, default 0. Apply after CH7218.
FORCE_DSC_PATCH=$HERE/bc250-pcon-force-dsc.patch
# MastaG relink-after-long-blank — re-detects the link when the stream has
# been off > cs_relink_ms (default 3000); fixes the dark-screen-after-
# session-switch PCON bug. Default-on, tunable via amdgpu.cs_relink_*.
RELINK_PATCH=$HERE/bc250-cs-relink-after-long-blank.patch

if [ "$WITH_DSC_HDMI21" = 1 ]; then
    step "apply DCN201 PCON HDMI 2.1 patch (dp_hdmi21_pcon_support)"
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$PCON_PATCH" >/dev/null 2>&1; then
        echo "DCN201 PCON HDMI 2.1 patch already applied"
    elif patch -p1 --dry-run --fuzz=3 -s -f < "$PCON_PATCH" >/dev/null 2>&1; then
        patch -p1 --fuzz=3 -s < "$PCON_PATCH"
        echo "DCN201 PCON HDMI 2.1 patch applied"
    else
        die "DCN201 PCON HDMI 2.1 patch neither applies nor reverses cleanly — tree has drifted; inspect by hand"
    fi

    step "apply DCN201 DSC enable patch (DCN200-compatible DSC engines)"
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$DSC_PATCH" >/dev/null 2>&1; then
        echo "DCN201 DSC enable patch already applied"
    elif patch -p1 --dry-run --fuzz=3 -s -f < "$DSC_PATCH" >/dev/null 2>&1; then
        patch -p1 --fuzz=3 -s < "$DSC_PATCH"
        echo "DCN201 DSC enable patch applied"
    else
        die "DCN201 DSC enable patch neither applies nor reverses cleanly — tree has drifted; inspect by hand"
    fi

    step "apply DSC debugfs sticky-bpp patch (reliable dsc_bits_per_pixel writes)"
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$DSC_BPP_PATCH" >/dev/null 2>&1; then
        echo "DSC debugfs sticky-bpp patch already applied"
    elif patch -p1 --dry-run --fuzz=3 -s -f < "$DSC_BPP_PATCH" >/dev/null 2>&1; then
        patch -p1 --fuzz=3 -s < "$DSC_BPP_PATCH"
        echo "DSC debugfs sticky-bpp patch applied"
    else
        die "DSC debugfs sticky-bpp patch neither applies nor reverses cleanly — tree has drifted; inspect by hand"
    fi

    step "apply PCON FRL bpc cap patch (fix cold-boot 4K120 deep-color overshoot)"
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$FRL_BPC_PATCH" >/dev/null 2>&1; then
        echo "PCON FRL bpc cap patch already applied"
    elif patch -p1 --dry-run --fuzz=3 -s -f < "$FRL_BPC_PATCH" >/dev/null 2>&1; then
        patch -p1 --fuzz=3 -s < "$FRL_BPC_PATCH"
        echo "PCON FRL bpc cap patch applied"
    else
        die "PCON FRL bpc cap patch neither applies nor reverses cleanly — tree has drifted; inspect by hand"
    fi

    step "apply CH7218 PCON quirk patch (always-on DSC restore + opt-in amdgpu.bc250_ch7218_quirk identity quirk)"
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$CH7218_PATCH" >/dev/null 2>&1; then
        echo "CH7218 PCON quirk patch already applied"
    elif patch -p1 --dry-run --fuzz=3 -s -f < "$CH7218_PATCH" >/dev/null 2>&1; then
        patch -p1 --fuzz=3 -s < "$CH7218_PATCH"
        echo "CH7218 PCON quirk patch applied"
    else
        die "CH7218 PCON quirk patch neither applies nor reverses cleanly — tree has drifted; inspect by hand"
    fi

    # force-DSC must come after the CH7218 quirk — its retrieve_link_cap call
    # site anchors on the CH7218 DSC-restore call.
    step "apply PCON force-DSC patch (opt-in amdgpu.bc250_pcon_force_dsc)"
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$FORCE_DSC_PATCH" >/dev/null 2>&1; then
        echo "PCON force-DSC patch already applied"
    elif patch -p1 --dry-run --fuzz=3 -s -f < "$FORCE_DSC_PATCH" >/dev/null 2>&1; then
        patch -p1 --fuzz=3 -s < "$FORCE_DSC_PATCH"
        echo "PCON force-DSC patch applied"
    else
        die "PCON force-DSC patch neither applies nor reverses cleanly — tree has drifted; inspect by hand"
    fi

    step "apply Cyan Skillfish relink-after-long-blank patch (cs_relink_*)"
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$RELINK_PATCH" >/dev/null 2>&1; then
        echo "relink-after-long-blank patch already applied"
    elif patch -p1 --dry-run --fuzz=3 -s -f < "$RELINK_PATCH" >/dev/null 2>&1; then
        patch -p1 --fuzz=3 -s < "$RELINK_PATCH"
        echo "relink-after-long-blank patch applied"
    else
        die "relink-after-long-blank patch neither applies nor reverses cleanly — tree has drifted; inspect by hand"
    fi

else
    step "skipping DCN201 DSC + PCON HDMI 2.1 patches (not requested)"
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$RELINK_PATCH" >/dev/null 2>&1; then
        patch -p1 -R --fuzz=3 -s < "$RELINK_PATCH"
        echo "relink-after-long-blank patch REVERSED (leftover from a previous build)"
    fi
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$FORCE_DSC_PATCH" >/dev/null 2>&1; then
        patch -p1 -R --fuzz=3 -s < "$FORCE_DSC_PATCH"
        echo "PCON force-DSC patch REVERSED (leftover from a previous build)"
    fi
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$CH7218_PATCH" >/dev/null 2>&1; then
        patch -p1 -R --fuzz=3 -s < "$CH7218_PATCH"
        echo "CH7218 PCON quirk patch REVERSED (leftover from a previous build)"
    fi
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$FRL_BPC_PATCH" >/dev/null 2>&1; then
        patch -p1 -R --fuzz=3 -s < "$FRL_BPC_PATCH"
        echo "PCON FRL bpc cap patch REVERSED (leftover from a previous build)"
    fi
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$DSC_BPP_PATCH" >/dev/null 2>&1; then
        patch -p1 -R --fuzz=3 -s < "$DSC_BPP_PATCH"
        echo "DSC debugfs sticky-bpp patch REVERSED (leftover from a previous build)"
    fi
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$DSC_PATCH" >/dev/null 2>&1; then
        patch -p1 -R --fuzz=3 -s < "$DSC_PATCH"
        echo "DCN201 DSC enable patch REVERSED (leftover from a previous build)"
    fi
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$PCON_PATCH" >/dev/null 2>&1; then
        patch -p1 -R --fuzz=3 -s < "$PCON_PATCH"
        echo "DCN201 PCON HDMI 2.1 patch REVERSED (leftover from a previous build)"
    fi
fi

VCN_PATCH=$HERE/bc250-vcn-ungate.patch
VCN_MARK=$TREE/drivers/gpu/drm/amd/amdgpu/amdgpu_discovery.c
if [ "$WITH_VCN" = 1 ]; then
    step "apply VCN 2.0.3 ungate patch (experimental direct bring-up)"
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$VCN_PATCH" >/dev/null 2>&1; then
        echo "VCN ungate patch already applied"
    elif patch -p1 --dry-run --fuzz=3 -s -f < "$VCN_PATCH" >/dev/null 2>&1; then
        patch -p1 --fuzz=3 -s < "$VCN_PATCH" \
            || die "VCN ungate patch apply FAILED mid-way — tree may be inconsistent; inspect by hand"
        echo "VCN ungate patch applied"
    else
        die "VCN ungate patch neither applies nor reverses cleanly — tree has drifted; inspect by hand"
    fi
else
    if patch -p1 -R --dry-run --fuzz=3 -s -f < "$VCN_PATCH" >/dev/null 2>&1; then
        patch -p1 -R --fuzz=3 -s < "$VCN_PATCH" \
            || die "VCN ungate patch reverse FAILED mid-way — tree may be inconsistent; inspect by hand"
        echo "VCN ungate patch REVERSED (leftover from a previous build)"
    elif grep -q "bc250_vcn_ungate" "$VCN_MARK" 2>/dev/null; then
        die "VCN ungate is PARTIALLY applied in the tree (marker present, patch -R does not match) — reverse it by hand or restore the tree before building"
    fi
fi

# MastaG linux-cachyos-bc250 0039 / 0041 / 0042, ported to Valve 7.2.7 and verified
# on top of the whole stack above: RGBA8888 scanout (pink frozen screen after a late
# display hotplug under KWin), per-process DWORD alignment mode for KFD/GFX VMIDs (only
# for a process that asks: Kyty), HDR10+ dynamic metadata VSIF over DP (off unless a
# connector blob or amdgpu.bc250_hdr10plus_vsif is set).
case "$BASE" in
    7.2.7|7.2.7-*)
        step "MastaG 0039/0041/0042 ports (RGBA8888, DWORD alignment, HDR10+ VSIF)"
        for p in "${MASTAG_LATE_PATCHES[@]}"; do
            if patch -p1 -R --dry-run --fuzz=3 -s -f < "$p" >/dev/null 2>&1; then
                echo "$(basename "$p") already applied"
            elif patch -p1 --dry-run --fuzz=3 -s -f < "$p" >/dev/null 2>&1; then
                patch -p1 --fuzz=3 -s < "$p"
                echo "$(basename "$p") applied"
            else
                die "$(basename "$p") neither applies nor reverses cleanly — tree has drifted; inspect by hand"
            fi
        done ;;
    *)  echo "note: MastaG 0039/0041/0042 ports are 7.2.7-only; skipped on $BASE" ;;
esac

# linux-cachyos-bc250 0046 (2026-12-17, #40): after a DSC modeset on a CH7218, read
# DP_DSC_STATUS and re-detect if a decoder error survives clearing. Needs the relink
# patch (--dsc) and goes last: its context is the whole stack's amdgpu_dm.c, which the
# reset above brings back to pristine on every run.
if [ "$WITH_DSC_HDMI21" = 1 ]; then
    case "$BASE" in
        7.2.7|7.2.7-*)
            step "CH7218 DSC status check (0029, amdgpu.cs_dsc_check_ms)"
            DSC_CHECK_PATCH=$HERE/0029-bc250-ch7218-dsc-status-check.patch
            if patch -p1 -R --dry-run --fuzz=3 -s -f < "$DSC_CHECK_PATCH" >/dev/null 2>&1; then
                echo "0029 already applied"
            elif patch -p1 --dry-run --fuzz=3 -s -f < "$DSC_CHECK_PATCH" >/dev/null 2>&1; then
                patch -p1 --fuzz=3 -s < "$DSC_CHECK_PATCH"
                echo "0029 applied"
            else
                die "0029 neither applies nor reverses cleanly — tree has drifted; inspect by hand"
            fi ;;
        *)  echo "note: 0029 is 7.2.7-only; skipped on $BASE" ;;
    esac
fi

if [ -z "$HDR_DIR" ]; then
step "modules_prepare + config re-verify (runbook step 7)"
relax_libbpf_host_tool_werror
make -j"$(nproc)" modules_prepare
grep -q '^#define CONFIG_SCHED_CLASS_EXT 1' include/generated/autoconf.h \
    || die "CONFIG_SCHED_CLASS_EXT missing from autoconf.h after modules_prepare — syncconfig rewrote the config behind your back; check pahole"
grep -qF "\"$REL\"" include/generated/utsrelease.h \
    || die "utsrelease.h does not carry $REL — vermagic would be wrong"
echo "autoconf.h and utsrelease.h verified"
fi
# In-tree build: plain M=; headers build: external module inside the Kbuild tree.
if [ -n "$HDR_DIR" ]; then
    KMAKE=(make -C "$KBUILD_TREE" M="$TREE/drivers/gpu/drm/amd/amdgpu")
else
    KMAKE=(make M=drivers/gpu/drm/amd/amdgpu)
fi

step "build amdgpu (runbook step 7)"
# unconditional clean: syncconfig can regenerate auto.conf without touching
# the include/config/ stamp files, so stale objects would NOT rebuild (README)
"${KMAKE[@]}" clean
JOBS=$(nproc)
if ! "${KMAKE[@]}" -j"$JOBS" modules 2>&1; then
    echo "==> build failed with -j$JOBS; retrying with -j1 (GCC 15.x ICE workaround)"
    "${KMAKE[@]}" clean
    if ! "${KMAKE[@]}" -j1 modules 2>&1; then
        die "amdgpu module build failed even with -j1 — see GCC bug: pop_scope/pop_file_scope ICE"
    fi
    echo "==> build succeeded with -j1 after retry"
fi
KO=drivers/gpu/drm/amd/amdgpu/amdgpu.ko
[ -f "$KO" ] || die "build produced no $KO"

step "package + verify (runbook step 8)"
OUT=$(mktemp -d)
trap 'rm -rf "$OUT" ${HDR_DIR:+"$HDR_DIR"}' EXIT
cp "$KO" "$OUT/amdgpu.ko"
strip --strip-debug "$OUT/amdgpu.ko"
zstd -19 -q -f "$OUT/amdgpu.ko" -o "$OUT/amdgpu.ko.zst"

# Same guards install.sh runs — fail HERE, at build time, not standing at the
# console with steamos-readonly disabled. Build-time is strict: exit 2
# ("could not check") is also fatal.
"$HERE/check-module.sh" "$OUT/amdgpu.ko.zst" "$REL" \
    || die "module failed guard checks — NOT replacing $HERE/amdgpu.ko.zst"

mv -f "$OUT/amdgpu.ko.zst" "$HERE/amdgpu.ko.zst"
echo
echo "OK — $HERE/amdgpu.ko.zst built and verified for $REL."
echo "Next: sudo $HERE/install.sh"
