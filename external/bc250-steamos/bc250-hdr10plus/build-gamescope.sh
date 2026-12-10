#!/usr/bin/env bash
# Build SteamOS's gamescope + the BC-250 HDR10+ dynamic-metadata patch.
#
# Runs as the normal user (no root). The build happens in a rootless podman
# container (Arch base) whose pacman points at SteamOS's OWN repos and keyring
# and is synced with -Syuu, so every library the binary links against is the
# exact version the host has. Nothing on the host rootfs is touched; the
# toolkit installs the result to /usr/local/bin (= /var/usrlocal) separately.
#
# Usage: ./build-gamescope.sh [--version X.Y.Z[.W]] [--out DIR]
#   --version  gamescope tag to build (default: from `pacman -Q gamescope`)
#   --out      output dir (default: ~/.cache/bc250-hdr10plus/out)
# Output: $OUT/gamescope and $OUT/BUILT_FOR (host package version, e.g. 3.16.30.1-2)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCH="$HERE/patches/0001-hdr10plus-dynamic.patch"
REPO_URL="https://github.com/ValveSoftware/gamescope.git"
BASE_IMAGE="docker.io/library/archlinux:base"
IMAGE="localhost/bc250-gamescope-build"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/bc250-hdr10plus"
OUT="$CACHE/out"
VERSION=""

die() { echo "build-gamescope: ERROR: $*" >&2; exit 1; }
log() { echo "build-gamescope: $*"; }

while [ $# -gt 0 ]; do
    case "$1" in
        --version) VERSION="${2:?}"; shift 2 ;;
        --out) OUT="${2:?}"; shift 2 ;;
        -h|--help) sed -n 2,14p "$0"; exit 0 ;;
        *) die "unknown option $1" ;;
    esac
done

[ "$(id -u)" != 0 ] || die "run as the normal user (rootless podman), not root"
for c in podman git patch pacman; do command -v "$c" >/dev/null || die "missing $c"; done
[ -f "$PATCH" ] || die "patch not found: $PATCH"

PKGVER="$(pacman -Q gamescope 2>/dev/null | awk '{print $2}')"
[ -n "$PKGVER" ] || die "gamescope package not installed"
# 3.16.30.1-2 -> tag 3.16.30.1 (strip pkgrel, and any +suffix)
[ -n "$VERSION" ] || VERSION="${PKGVER%-*}"; VERSION="${VERSION%%+*}"
log "host gamescope $PKGVER -> building tag $VERSION"

# The build env is keyed on the SteamOS build so a stale container never mixes
# library versions with an updated host.
BUILD_ID="$(. /etc/os-release; echo "${BUILD_ID:-${VERSION_ID:-unknown}}")"
mkdir -p "$CACHE" "$OUT"

# --- source -----------------------------------------------------------------
SRC="$CACHE/src-$VERSION"
if [ ! -d "$SRC/.git" ]; then
    rm -rf "$SRC"
    log "cloning gamescope $VERSION (with submodules)..."
    git clone -q --depth 1 --recurse-submodules --shallow-submodules \
        -b "$VERSION" "$REPO_URL" "$SRC" || die "clone of tag $VERSION failed"
fi
git -C "$SRC" reset -q --hard
git -C "$SRC" clean -qfdx -e subprojects/packagecache
# Patch: exact apply first; a newer gamescope may need context fuzz, which is
# accepted but reported so the vendored patch gets rebased.
if git -C "$SRC" apply --check "$PATCH" 2>/dev/null; then
    git -C "$SRC" apply "$PATCH"
    log "patch applied cleanly"
elif (cd "$SRC" && patch -p1 -F2 --dry-run -s < "$PATCH" >/dev/null); then
    (cd "$SRC" && patch -p1 -F2 -s --no-backup-if-mismatch < "$PATCH")
    log "WARNING: patch needed fuzz on $VERSION (vendored for 3.16.30.1) — rebase it"
else
    die "HDR10+ patch does not apply to gamescope $VERSION"
fi

# --- build environment (SteamOS repos + keyring) -----------------------------
KEYS="$CACHE/gnupg"
rm -rf "$KEYS"; mkdir -p "$KEYS"
for f in pubring.gpg trustdb.gpg gpg.conf; do
    cp /etc/pacman.d/gnupg/$f "$KEYS/" || die "cannot read /etc/pacman.d/gnupg/$f"
done
# Host DBPath is SteamOS-specific; the container uses pacman's default.
grep -v '^DBPath' /etc/pacman.conf > "$CACHE/pacman.conf"
cp /etc/pacman.d/mirrorlist "$CACHE/mirrorlist"

DEPS=(base-devel git meson ninja cmake pkgconf glslang vulkan-headers
      wayland-protocols spirv-headers glm benchmark python
      hwdata lcms2 libavif libcap libdecor libdrm libei libinput libpipewire
      libx11 libxcb libxcomposite libxcursor libxdamage libxext libxfixes
      libxi libxkbcommon libxmu libxrender libxres libxtst libxxf86vm luajit
      pixman sdl2-compat seatd vulkan-icd-loader wayland xcb-util-errors
      xcb-util-renderutil xcb-util-wm xorg-xwayland libdisplay-info)

if ! podman image exists "$IMAGE:$BUILD_ID"; then
    log "creating build image for SteamOS build $BUILD_ID (first run downloads ~1 GB)..."
    podman pull -q "$BASE_IMAGE" >/dev/null
    podman rm -f bc250-gamescope-env >/dev/null 2>&1 || true
    podman run --name bc250-gamescope-env \
        -v "$CACHE/pacman.conf:/host/pacman.conf:ro,Z" \
        -v "$CACHE/mirrorlist:/host/mirrorlist:ro,Z" \
        -v "$KEYS:/host/gnupg:ro,Z" \
        "$BASE_IMAGE" bash -euc '
            cp /host/pacman.conf /etc/pacman.conf
            cp /host/mirrorlist /etc/pacman.d/mirrorlist
            rm -rf /etc/pacman.d/gnupg; mkdir -p /etc/pacman.d/gnupg
            cp /host/gnupg/* /etc/pacman.d/gnupg/
            sed -i "/^NoExtract/d" /etc/pacman.conf
            rm -f /var/lib/pacman/sync/*
            # -Syuu downgrades the Arch base to SteamOS versions (glibc too),
            # so the binary never needs newer symbols than the host has.
            pacman -Syuu --noconfirm --overwrite "*"
            pacman -S --noconfirm --needed --overwrite "*" '"${DEPS[*]}"'
            pacman -Scc --noconfirm >/dev/null' \
        || { podman rm -f bc250-gamescope-env >/dev/null 2>&1; die "build image setup failed"; }
    podman commit -q bc250-gamescope-env "$IMAGE:$BUILD_ID" >/dev/null
    podman rm -f bc250-gamescope-env >/dev/null
    # Drop images for older SteamOS builds.
    podman images --format '{{.Repository}}:{{.Tag}}' | grep "^$IMAGE:" | grep -v ":$BUILD_ID$" \
        | xargs -r podman rmi -f >/dev/null 2>&1 || true
fi

# --- build ---------------------------------------------------------------------
log "building (meson, release)..."
podman run --rm -v "$SRC:/src:Z" -w /src "$IMAGE:$BUILD_ID" bash -euc '
    # Same layout as Arch/Valve packaging: bundle the pinned subprojects.
    meson setup build --buildtype=release --prefix=/usr \
        -Dforce_fallback_for=stb,libdisplay-info,libliftoff,wlroots,vkroots \
        -Dpipewire=enabled -Denable_tests=false
    ninja -C build src/gamescope' || die "build failed"

BIN="$SRC/build/src/gamescope"
[ -x "$BIN" ] || die "no binary produced"

# --- guards -----------------------------------------------------------------
grep -q BC250_HDR10PLUS_VSIF "$BIN" || die "binary lacks the HDR10+ code"
if ldd "$BIN" | grep -q "not found"; then
    ldd "$BIN" | grep "not found" >&2; die "binary needs libraries the host lacks"
fi
"$BIN" --version >/dev/null 2>&1 || die "binary does not run on this host"

install -m 0755 "$BIN" "$OUT/gamescope"
echo "$PKGVER" > "$OUT/BUILT_FOR"
log "OK: $OUT/gamescope (built for gamescope $PKGVER)"
