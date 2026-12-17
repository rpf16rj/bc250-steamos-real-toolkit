#!/usr/bin/env bash
# ==============================================================================
#  BC-250 SteamOS Real Toolkit
#  SteamOS-focused helper for BC-250 CPU/GPU governors and performance profiles.
# ==============================================================================

set -euo pipefail

# Re-launch with sudo if not already root
if [[ $EUID -ne 0 ]]; then
    sudo -v
    exec sudo "$0" "$@"
fi

REAL_USER="${SUDO_USER:-$(logname 2>/dev/null || whoami)}"
REAL_HOME="$(getent passwd "$REAL_USER" | cut -d: -f6)"
[[ -z "$REAL_HOME" || ! -d "$REAL_HOME" ]] && REAL_HOME="/root"

SUDO_KEEPALIVE_PID=""
if [[ "$REAL_USER" != "root" ]] && id "$REAL_USER" >/dev/null 2>&1; then
    sudo -u "$REAL_USER" -H bash -c 'sudo -n -v' >/dev/null 2>&1 || true
    sudo -u "$REAL_USER" -H bash -c 'while sleep 60; do sudo -n -v || exit 0; done' \
        >/dev/null 2>&1 &
    SUDO_KEEPALIVE_PID=$!
fi

cleanup_sudo_keepalive() {
    [[ -n "$SUDO_KEEPALIVE_PID" ]] && kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
}
trap cleanup_sudo_keepalive EXIT

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_PATH="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
CU_LIVE_MANAGER="$SCRIPT_DIR/bc250-cu-live-manager.sh"
EXTERNAL_DIR="$SCRIPT_DIR/external"

# If this is a standalone script (e.g. downloaded via curl, no git clone),
# bootstrap the full repository and re-execute.
if [[ ! -d "$SCRIPT_DIR/.git" && ! -d "$EXTERNAL_DIR/bc250_smu_oc" ]]; then
    TOOLKIT_BASE_DIR="${REAL_HOME}/.bc250-toolkit"
    TOOLKIT_REPO_DIR="$TOOLKIT_BASE_DIR/bc250-steamos-real-toolkit"
    mkdir -p "$TOOLKIT_BASE_DIR"
    chown "$REAL_USER":"$REAL_USER" "$TOOLKIT_BASE_DIR"
    rm -rf "$TOOLKIT_REPO_DIR"
    echo "Standalone script detected — fetching the full toolkit repository..."
    if command -v git >/dev/null 2>&1; then
        runuser -u "$REAL_USER" -- git clone --depth 1 "https://github.com/rpf16rj/bc250-steamos-real-toolkit.git" "$TOOLKIT_REPO_DIR" || {
            echo "Error: failed to clone toolkit repository." >&2
            exit 1
        }
    else
        echo "git not found — falling back to curl..."
        TMP_TARBALL="$(mktemp /tmp/bc250-toolkit-XXXXXX.tar.gz)"
        curl -fsSL -o "$TMP_TARBALL" "https://github.com/rpf16rj/bc250-steamos-real-toolkit/archive/refs/heads/main.tar.gz" || {
            echo "Error: failed to download toolkit archive." >&2
            rm -f "$TMP_TARBALL"
            exit 1
        }
        mkdir -p "$TOOLKIT_REPO_DIR"
        tar -xzf "$TMP_TARBALL" -C "$TOOLKIT_REPO_DIR" --strip-components=1 || {
            echo "Error: failed to extract toolkit archive." >&2
            rm -f "$TMP_TARBALL"
            exit 1
        }
        rm -f "$TMP_TARBALL"
    fi
    chown -R "$REAL_USER":"$REAL_USER" "$TOOLKIT_REPO_DIR" 2>/dev/null || true
    exec bash "$TOOLKIT_REPO_DIR/start.sh" "$@"
fi

# Set to 1 when the toolkit is running unattended after a SteamOS update
# --revert-all pass. In AUTO mode all confirmations/pauses are skipped.
AUTO="${AUTO:-0}"

# Toolkit state dir — hosts GRUB recovery-entry preferences and helpers.
PERSIST_STATE_DIR="${REAL_HOME}/.bc250-toolkit"

# Every global derived from REAL_HOME / PERSIST_STATE_DIR lives here so
# they can be re-derived in one place if REAL_HOME changes.
derive_home_state_paths() {
    AC3_WP_CONF_DIR="${REAL_HOME}/.config/wireplumber/wireplumber.conf.d"
    AC3_WP_CONF="$AC3_WP_CONF_DIR/ac3-profile.conf"
    STEAM_COMPAT_DIR="$REAL_HOME/.local/share/Steam/compatibilitytools.d"
    RECOVERY_MENU_CONF="$PERSIST_STATE_DIR/recovery-menu.conf"
    RECOVERY_CTL="$PERSIST_STATE_DIR/bc250-recovery-ctl.sh"
    RECOVERY_TOOLKIT_PATH_FILE="$PERSIST_STATE_DIR/toolkit-path"
}
derive_home_state_paths


# ==============================================================================
# EXECUTION LOGGING
# ==============================================================================
# Capture a hidden trace of every command plus stdout/stderr so the diagnostic
# log can show exactly what the script ran and printed when an error occurs.
LOG_DIR="$SCRIPT_DIR/logs"
mkdir -p "$LOG_DIR"
chown "$REAL_USER":"$REAL_USER" "$LOG_DIR" 2>/dev/null || true
TOOLKIT_RUN_LOG="${LOG_DIR}/bc250-toolkit-run-$(date +%Y%m%d-%H%M%S)-$$.log"
TOOLKIT_TRACE_LOG="${LOG_DIR}/bc250-toolkit-trace-$(date +%Y%m%d-%H%M%S)-$$.log"
INSTALL_ALL_PROGRESS="${LOG_DIR}/install-all-progress"
# Trace goes to fd 5 so it does not clutter the terminal.
exec 5>>"$TOOLKIT_TRACE_LOG"
BASH_XTRACEFD=5
PS4='+ ${BASH_SOURCE:-$0}:${LINENO}:${FUNCNAME[0]:+${FUNCNAME[0]}()} '
set -x
# User-visible output is also saved to the run log.
exec > >(tee -a "$TOOLKIT_RUN_LOG") 2>&1

TOOLKIT_VERSION="v$(cat "$SCRIPT_DIR/VERSION" 2>/dev/null || echo "0.0.0")"
REPO_URL="https://github.com/rpf16rj/bc250-steamos-real-toolkit"
# Kernel patches target the Valve linux-neptune-72 tree only (kernel 7.2.x,
# SteamOS Beta/Preview channel — stable 3.8 ships 6.18 and cannot build them).
MIN_KERNEL_MAJOR=7
MIN_KERNEL_MINOR=2
KERNEL_UPGRADE_URL="${REPO_URL}#updating-steamos-to-kernel-72"
CHANGELOG_URL="${REPO_URL}/blob/main/CHANGELOG.md"
RELEASES_URL="${REPO_URL}/releases/latest"

# ==============================================================================
# COLORS & FORMATTING
# ==============================================================================
RESET="\e[0m"
BOLD="\e[1m"
DIM="\e[2m"
RED="\e[31m"
GREEN="\e[32m"
YELLOW="\e[33m"
CYAN="\e[36m"
WHITE="\e[97m"
MAGENTA="\e[35m"
ICON_OK="${GREEN}✓${RESET}"
ICON_WARN="${YELLOW}⚠${RESET}"

# Terminal width cap for box-drawing output — a hardcoded 69-char box wraps and
# garbles on narrow terminals (issue #51: "unusable in this state").
tty_cols() {
    local c; c=$(tput cols 2>/dev/null || true)
    [[ "$c" =~ ^[0-9]+$ ]] && (( c > 0 )) && { echo "$c"; return; }
    echo 80
}

print_banner() {
    # Same escape as `clear` but without the terminfo dependency — on a terminal
    # where `clear` is a no-op (TERM=dumb, some ssh/serial contexts) the old
    # screen stays visible under the banner and looks corrupt.
    printf '\033[2J\033[H'
    local cols; cols=$(tty_cols)
    local w=$(( cols - 6 )); (( w > 71 )) && w=71
    local title="BC-250 SteamOS Real Toolkit ${TOOLKIT_VERSION}"
    local sub="CPU/GPU Governors & Performance Profiles"
    local inner=$(( w - 2 ))
    local eq="═════════════════════════════════════════════════════════════════════"
    if (( w < ${#sub} + 4 )); then
        echo -e "  ${BOLD}${CYAN}${title}${RESET}"
        echo -e "  ${BOLD}${CYAN}${sub}${RESET}"
    else
        local t l r
        echo -e "${BOLD}${CYAN}"
        echo "  ╔${eq:0:$inner}╗"
        printf "  ║%s║\n" "$(printf '%*s' "$inner" '')"
        t=$(( inner - ${#title} )); l=$(( t / 2 )); r=$(( t - l ))
        printf "  ║%*s%s%*s║\n" "$l" '' "$title" "$r" ''
        t=$(( inner - ${#sub} )); l=$(( t / 2 )); r=$(( t - l ))
        printf "  ║%*s%s%*s║\n" "$l" '' "$sub" "$r" ''
        printf "  ║%s║\n" "$(printf '%*s' "$inner" '')"
        echo "  ╚${eq:0:$inner}╝"
        echo -e "${RESET}"
    fi
    echo -e "  ${BOLD}${YELLOW}⚠  SteamOS update notice:${RESET}"
    echo -e "  ${YELLOW}SteamOS updates may require reinstalling toolkit components. Check the toolkit status${RESET}"
    echo -e "  ${YELLOW}after every update, especially when using the Beta channel.${RESET}"
    echo ""
    echo -e "  ${DIM}Compatible with SteamOS kernel ${MIN_KERNEL_MAJOR}.${MIN_KERNEL_MINOR}.x — Beta channel, SteamOS 3.9 (current: $(uname -r))${RESET}"
    if kernel_is_73plus; then
        echo -e "  ${BOLD}${RED}⚠  Kernel 7.3.x (SteamOS 3.10 Preview) is NOT supported — games stall. Use the Beta channel (7.2.x).${RESET}"
    fi
    echo ""
}

print_section() {
    echo -e "  ${BOLD}${YELLOW}$1${RESET}"
    local cols w; cols=$(tty_cols); w=$(( cols - 6 )); (( w > 69 )) && w=69
    local eq="─────────────────────────────────────────────────────────────────────"
    echo -e "  ${DIM}${eq:0:$w}${RESET}"
}

print_item() {
    local num="$1" label="$2" desc="$3"
    local label_bytes=${#label}
    local label_visual=$(echo -n "$label" | wc -m)
    local extra=$(( label_bytes - label_visual ))
    local width=$(( 26 + extra ))
    printf "  ${BOLD}${WHITE}[${CYAN}%2s${WHITE}]${RESET}  %-${width}s ${DIM}%s${RESET}\n" "$num" "$label" "$desc"
}

print_success() { echo -e "\n  ${BOLD}${GREEN}✔  $1${RESET}\n"; }
print_error()   { echo -e "\n  ${BOLD}${RED}✘  $1${RESET}\n"; }
print_warning() { echo -e "  ${YELLOW}⚠${RESET}  $1"; }
print_info()    { echo -e "  ${CYAN}→${RESET}  $1"; }
print_step()    { echo -e "\n  ${BOLD}${MAGENTA}[$1]${RESET}  $2"; }

press_enter() {
    if [[ "$AUTO" == "1" ]]; then
        return 0
    fi
    echo -e "\n  ${DIM}Press Enter to return to the menu...${RESET}"
    read -r
}

confirm() {
    if [[ "$AUTO" == "1" ]]; then
        return 0
    fi
    local prompt="${1:-Are you sure?}"
    echo -e "\n  ${YELLOW}${prompt}${RESET} ${DIM}[y/N]${RESET} "
    read -rp "  → " ans
    [[ "$ans" =~ ^[Yy]$ ]]
}

# pick_items: multi-select checklist using whiptail (arrow keys + space).
# Usage: pick_items "Select components:" "item1:Description one" "item2:Description two" ...
# Items starting with '+' are pre-selected (e.g. "+item1:Description one").
# Sets PICK_SELECTED[] with the names of selected items (without + prefix).
pick_items() {
    local title="$1"; shift
    local -a items=() descs=() states=()
    local i

    while [[ $# -gt 0 ]]; do
        local entry="$1"; shift
        local pre="OFF"
        [[ "$entry" == +* ]] && { pre="ON"; entry="${entry#+}"; }
        local name="${entry%%:*}"
        local desc="${entry#*:}"
        [[ "$name" == "$entry" ]] && desc=""
        items+=("$name")
        descs+=("$desc")
        states+=("$pre")
    done

    local count=${#items[@]}
    if [[ $count -eq 0 ]]; then
        PICK_SELECTED=()
        return 0
    fi

    if [[ "$AUTO" == "1" ]]; then
        PICK_SELECTED=()
        for ((i=0; i<count; i++)); do
            [[ "${states[$i]}" == "ON" ]] && PICK_SELECTED+=("${items[$i]}")
        done
        return 0
    fi

    # Fallback to simple read-based toggle if whiptail is not available
    if ! command -v whiptail >/dev/null 2>&1; then
        local -a sel=()
        for ((i=0; i<count; i++)); do
            [[ "${states[$i]}" == "ON" ]] && sel+=("1") || sel+=("0")
        done
        local changed=1
        while true; do
            if [[ $changed -eq 1 ]]; then
                echo ""
                echo -e "  ${BOLD}${WHITE}${title}${RESET}"
                echo ""
                for ((i=0; i<count; i++)); do
                    if [[ "${sel[$i]}" == "1" ]]; then
                        printf "  ${BOLD}${WHITE}[${GREEN}x${WHITE}]${RESET} ${CYAN}%d${RESET}  %-28s ${DIM}%s${RESET}\n" \
                            "$((i+1))" "${items[$i]}" "${descs[$i]}"
                    else
                        printf "  ${BOLD}${WHITE}[ ${WHITE}]${RESET} ${DIM}%d${RESET}  %-28s ${DIM}%s${RESET}\n" \
                            "$((i+1))" "${items[$i]}" "${descs[$i]}"
                    fi
                done
                echo ""
                echo -e "  ${DIM}Toggle by number, or: all / none / done${RESET}"
                changed=0
            fi
            read -rp "  → " ans
            ans="${ans,,}"
            case "$ans" in
                done|d|"") break ;;
                all)  for ((i=0; i<count; i++)); do sel[$i]=1; done; changed=1 ;;
                none) for ((i=0; i<count; i++)); do sel[$i]=0; done; changed=1 ;;
                *)
                    local valid=0
                    for tok in $ans; do
                        tok="${tok//,/}"
                        if [[ "$tok" =~ ^[0-9]+$ ]] && (( tok >= 1 && tok <= count )); then
                            (( sel[tok-1] ^= 1 )); valid=1
                        fi
                    done
                    [[ $valid -eq 1 ]] && changed=1 || echo -e "  ${DIM}Invalid. Use numbers, all, none, or done.${RESET}"
                    ;;
            esac
        done
        PICK_SELECTED=()
        for ((i=0; i<count; i++)); do
            [[ "${sel[$i]}" == "1" ]] && PICK_SELECTED+=("${items[$i]}")
        done
        return 0
    fi

    # whiptail checklist: arrow keys to navigate, space to toggle, Enter to confirm
    local -a wt_args=()
    for ((i=0; i<count; i++)); do
        wt_args+=("${items[$i]}" "${descs[$i]}" "${states[$i]}")
    done

    local menu_h=$(( count + 7 ))
    (( menu_h > 20 )) && menu_h=20
    local box_h=$(( count + 6 ))
    (( box_h > 18 )) && box_h=18

    local result rc
    result=$(whiptail --title "$title" --checklist \
        "Use ↑↓ to navigate, Space to toggle, Enter to confirm" \
        "$box_h" 76 "$menu_h" "${wt_args[@]}" 3>&1 1>&2 2>&3)
    rc=$?

    if [[ $rc -ne 0 ]]; then
        PICK_SELECTED=()
        for ((i=0; i<count; i++)); do
            [[ "${states[$i]}" == "ON" ]] && PICK_SELECTED+=("${items[$i]}")
        done
        return 0
    fi

    PICK_SELECTED=()
    while IFS= read -r item; do
        [[ -n "$item" ]] && PICK_SELECTED+=("$item")
    done < <(printf '%s\n' "$result" | tr -d '"' | tr ' ' '\n' | grep -v '^$')
}

open_url() {
    local url="$1"
    if command -v xdg-open >/dev/null 2>&1; then
        sudo -u "$REAL_USER" xdg-open "$url" >/dev/null 2>&1 &
    fi
    print_info "URL: ${CYAN}${url}${RESET}"
}

run_help() {
    print_step "HLP" "Help"
    print_info "Full documentation, usage instructions and troubleshooting live in the repo README:"
    open_url "$REPO_URL"
}

run_changelog() {
    print_step "LOG" "Changelog"
    print_info "Full list of changes/updates (CHANGELOG.md on GitHub):"
    open_url "$CHANGELOG_URL"
    echo ""
    print_info "To check for a newer version, see the releases page:"
    open_url "$RELEASES_URL"
}

ensure_desktop_shortcut() {
    local desktop_dir
    desktop_dir="$(sudo -u "$REAL_USER" xdg-user-dir DESKTOP 2>/dev/null || echo "")"
    [[ -n "$desktop_dir" ]] || desktop_dir="$REAL_HOME/Desktop"
    [[ -d "$desktop_dir" ]] || mkdir -p "$desktop_dir" 2>/dev/null || return 0

    local shortcut="$desktop_dir/BC-250 Toolkit.desktop"
    if [[ -f "$shortcut" ]] && grep -q '^Exec=konsole --hold -e sudo bash ' "$shortcut"; then
        return 0
    fi

    cat > "$shortcut" <<SHORTCUT_EOF
[Desktop Entry]
Type=Application
Name=BC-250 SteamOS Real Toolkit
Comment=CPU/GPU governors, swap/zswap, sensors and community fixes for the BC-250
Exec=konsole --hold -e sudo bash "$SCRIPT_PATH"
Icon=utilities-terminal
Terminal=false
Categories=System;
SHORTCUT_EOF

    chmod +x "$shortcut"
    chown "$REAL_USER":"$REAL_USER" "$shortcut" 2>/dev/null || true
    sudo -u "$REAL_USER" gio set "$shortcut" metadata::trusted true >/dev/null 2>&1 || true
    print_info "Desktop shortcut created: $shortcut"
}

# ==============================================================================
# HELPERS
# ==============================================================================

aur_helper() {
    if command -v shelly >/dev/null 2>&1; then printf "shelly"
    elif command -v paru >/dev/null 2>&1;  then printf "paru"
    elif command -v yay >/dev/null 2>&1;   then printf "yay"
    else return 1
    fi
}

is_steamos() {
    if [[ -f /etc/os-release ]]; then
        grep -Eqi '^(ID|NAME|PRETTY_NAME)=.*(steamos|steam os)' /etc/os-release && return 0
    fi
    command -v steamos-readonly >/dev/null 2>&1 && return 0
    return 1
}

kernel_version_ok() {
    local kver kmajor kminor
    kver="$(uname -r)"
    kmajor="${kver%%.*}"
    local rest="${kver#*.}"
    kminor="${rest%%.*}"
    [[ "$kmajor" -gt "$MIN_KERNEL_MAJOR" ]] && return 0
    [[ "$kmajor" -eq "$MIN_KERNEL_MAJOR" && "$kminor" -ge "$MIN_KERNEL_MINOR" ]] && return 0
    return 1
}

require_kernel_version() {
    if kernel_version_ok; then return 0; fi
    echo -e "  ${BOLD}${RED}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
    echo -e "  ${BOLD}${RED}Kernel incompatible — $(uname -r) detected.${RESET}"
    echo -e "  ${BOLD}${RED}This feature requires SteamOS kernel ${MIN_KERNEL_MAJOR}.${MIN_KERNEL_MINOR}+ (Beta/Preview channel).${RESET}"
    echo -e "  ${BOLD}${RED}Installation aborted — nothing was changed.${RESET}"
    echo ""
    echo -e "  ${BOLD}${YELLOW}How to update:${RESET}"
    echo -e "  ${YELLOW}  Game Mode : Settings → System → System Update Channel → Preview${RESET}"
    echo -e "  ${YELLOW}              → Check For Updates → Apply → restart${RESET}"
    echo -e "  ${YELLOW}  Terminal  : sudo steamos-select-branch preview && sudo steamos-update${RESET}"
    echo ""
    echo -e "  ${BOLD}${CYAN}  Full guide: ${KERNEL_UPGRADE_URL}${RESET}"
    echo -e "  ${BOLD}${RED}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
    echo ""
    return 1
}

warn_legacy_kernel() {
    kernel_version_ok && return 0
    echo -e "  ${BOLD}${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
    echo -e "  ${BOLD}${YELLOW}⚠  This toolkit requires SteamOS kernel ${MIN_KERNEL_MAJOR}.${MIN_KERNEL_MINOR}+ (Beta/Preview channel).${RESET}"
    echo -e "  ${YELLOW}   Current kernel: $(uname -r)${RESET}"
    echo -e "  ${YELLOW}   Kernel-dependent installs are BLOCKED on this kernel.${RESET}"
    echo -e "  ${YELLOW}   Update SteamOS first — guide: ${KERNEL_UPGRADE_URL}${RESET}"
    echo -e "  ${BOLD}${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
    echo ""
}

# ==============================================================================
# ERROR LOGGING
# ==============================================================================

save_error_log() {
    local context="${1:-Unknown step}"
    local detail="${2:-}"
    local logfile="$LOG_DIR/bc250-toolkit-error-$(date +%Y%m%d-%H%M%S).log"
    {
        echo "BC-250 SteamOS Real Toolkit — Error Report"
        echo "Generated : $(date)"
        echo "Context   : $context"
        [[ -n "$detail" ]] && echo "Detail    : $detail"
        echo "Script    : $SCRIPT_PATH"
        echo "Version   : $TOOLKIT_VERSION"
        echo ""
        echo "== System Info =="
        uname -a
        [[ -f /etc/os-release ]] && cat /etc/os-release
        echo ""
        echo "== Service Status =="
        systemctl status bc250-smu-oc.service --no-pager 2>&1 || true
        echo ""
        systemctl status cyan-skillfish-governor-smu.service --no-pager 2>&1 || true
        echo ""
        echo "== Recent journal (last 150 lines) =="
        journalctl -xe --no-pager -n 150 2>&1 || true
        echo ""
        echo "== Pacman log (last 80 lines) =="
        tail -n 80 /var/log/pacman.log 2>&1 || true
        echo ""
        echo "== Shell Environment =="
        env | sort || true
        echo ""
        echo "== Script Trace (last 1000 lines) =="
        if [[ -s "$TOOLKIT_TRACE_LOG" ]]; then
            tail -n 1000 "$TOOLKIT_TRACE_LOG" 2>&1 || true
        else
            echo "No trace log available."
        fi
        echo ""
        echo "== Script Output (last 500 lines) =="
        if [[ -s "$TOOLKIT_RUN_LOG" ]]; then
            tail -n 500 "$TOOLKIT_RUN_LOG" 2>&1 || true
        else
            echo "No run log available."
        fi
    } > "$logfile" 2>/dev/null
    chown "$REAL_USER":"$REAL_USER" "$logfile" 2>/dev/null || true

    local desktop_dir
    desktop_dir="$(sudo -u "$REAL_USER" xdg-user-dir DESKTOP 2>/dev/null || echo "")"
    [[ -n "$desktop_dir" ]] || desktop_dir="${REAL_HOME}/Desktop"
    if [[ -d "$desktop_dir" ]]; then
        local desktop_log="$desktop_dir/$(basename "$logfile")"
        if cp -f "$logfile" "$desktop_log" 2>/dev/null; then
            chown "$REAL_USER":"$REAL_USER" "$desktop_log" 2>/dev/null || true
            print_info "A copy of the diagnostic log was copied to the Desktop: ${BOLD}${desktop_log}${RESET}"
        fi
    fi

    print_info "A diagnostic log was saved to: ${BOLD}${logfile}${RESET}"
    print_info "Please share this log when asking for help:"
    print_info "  Discord: BC-250 community channel"
    print_info "  GitHub:  ${CYAN}https://github.com/rpf16rj/bc250-steamos-real-toolkit/issues/new${RESET}"
}

fail_with_log() {
    local msg="$1" context="${2:-$1}"
    print_error "$msg"
    save_error_log "$context" "$msg"
}

toolkit_unhandled_error() {
    local failed_command="${1:-unknown command}" rc="${2:-1}"
    print_error "Unexpected error (exit code $rc): $failed_command"
    save_error_log "Unhandled error — $failed_command" "exit code $rc"
}

trap 'toolkit_unhandled_error "$BASH_COMMAND" "$?"' ERR

repair_pacman_keyring() {
    # The sequence users report fixing SteamOS "invalid or corrupted package
    # (PGP signature)" / keyring failures (including option 10 dep installs):
    #   rm -rf /etc/pacman.d/gnupg; pacman-key --init;
    #   pacman-key --populate archlinux holo;
    #   pacman -Sy archlinux-keyring holo-keyring
    # The keyring-package refresh matters: --populate can only import the keys
    # the *installed* keyring packages ship; stale images miss recently-added
    # packager keys and signature checks keep failing after a bare re-init.
    # The second --populate picks up keys the refreshed packages brought in.
    print_info "Detected a pacman keyring problem — attempting automatic repair..."
    rm -rf /etc/pacman.d/gnupg
    LC_ALL=C pacman-key --init || return 1
    LC_ALL=C pacman-key --populate archlinux holo 2>/dev/null || LC_ALL=C pacman-key --populate || return 1
    LC_ALL=C pacman -Sy --noconfirm archlinux-keyring holo-keyring 2>/dev/null \
        || LC_ALL=C pacman -Sy --noconfirm archlinux-keyring 2>/dev/null \
        || true
    LC_ALL=C pacman-key --populate archlinux holo 2>/dev/null || LC_ALL=C pacman-key --populate
}

# Manual entry point (Extras → Repair Pacman Keyring). Runs the same proven
# sequence users report fixing "invalid or corrupted package (PGP signature)"
# errors during option 10 dep installs; it also fires automatically whenever
# run_with_retry sees a signature/keyring failure.
run_repair_pacman_keyring() {
    print_step "FIX" "Repair Pacman Keyring"
    echo -e "  ${DIM}Rebuilds pacman's GPG keyring and refreshes archlinux-keyring/${RESET}"
    echo -e "  ${DIM}holo-keyring — fixes 'invalid or corrupted package (PGP signature)',${RESET}"
    echo -e "  ${DIM}'signature is unknown trust' and 'keyring is not writable' errors.${RESET}"
    echo ""
    confirm "Rebuild the pacman keyring now?" || { print_info "Cancelled."; return 0; }
    local was=0
    is_steamos && { was=1; steamos-readonly disable || { print_error "Could not disable read-only mode."; return 1; }; }
    if repair_pacman_keyring && LC_ALL=C pacman -Sy --noconfirm 2>&1 | tail -5; then
        print_success "Keyring rebuilt — pacman database sync succeeded."
    else
        print_error "Keyring repair or verification sync failed. Check your network and retry."
    fi
    (( was )) && steamos-readonly enable || true
}

is_network_error() {
    local output="$1"
    grep -qiE "operation too slow|timeout|timed out|connection refused|connection reset|could not resolve|network is unreachable|temporary failure in name resolution|failed to download|failed to retrieve|download.*failed|http.*error|curl.*error|git.*unable to access|git.*failed to connect|socket timed out|transfer closed|validity check|did not pass" <<< "$output"
}

prompt_retry_or_abort() {
    local context="$1"
    if [[ "$AUTO" == "1" ]]; then
        print_info "[${context}] unattended mode: network failure, skipping retry."
        return 1
    fi
    while true; do
        echo -e "\n  ${YELLOW}Network/download failure detected in:${RESET} ${context}"
        echo -e "  ${DIM}[R]etry / [A]bort${RESET}"
        read -rp "  → " ans
        case "${ans,,}" in
            r|retry|"") return 0 ;;
            a|abort|*) return 1 ;;
        esac
    done
}

run_with_retry() {
    local cmd="$1" context="${2:-command}"
    local output rc
    # Force English output for pacman and AUR helper commands so error
    # detection works regardless of the user's system locale (es, pt, uk, etc.)
    if [[ "$cmd" == *pacman* || "$cmd" == *paru* || "$cmd" == *yay* || "$cmd" == *shelly* ]]; then
        cmd="LC_ALL=C $cmd"
    fi
    print_info "[${context}] starting..."
    local keyring_repaired=0 output_tmp
    while true; do
        # Stream the command's output live (a multi-minute AUR/rust build
        # otherwise looks frozen and gets Ctrl+C'd — seen in the field as
        # 'Aborted by user' with rc=130) while still capturing it all for the
        # error detectors below. PIPESTATUS keeps the real command rc.
        output_tmp=$(mktemp)
        eval "$cmd" 2>&1 | tee "$output_tmp"
        rc=${PIPESTATUS[0]}
        output=$(<"$output_tmp")
        rm -f "$output_tmp"
        if [[ $rc -eq 0 ]]; then
            print_info "[${context}] completed."
            return 0
        fi
        # Repair the pacman keyring once on signature/keyring errors, then
        # retry. run_with_retry prepends LC_ALL=C to pacman commands so output
        # is always in English — no need for localized string matching. If the
        # signature error persists after one repair it did not take; fall
        # through to the normal failure path instead of repairing in a loop.
        if [[ $keyring_repaired -eq 0 && ( "$cmd" == *pacman* || "$cmd" == *paru* || "$cmd" == *yay* || "$cmd" == *shelly* ) ]] && echo "$output" | grep -qiE "keyring|invalid or corrupted|signature|gpgme|unknown trust|required key"; then
            keyring_repaired=1
            repair_pacman_keyring || print_error "Keyring repair did not complete."
            print_info "Retrying the failed command after keyring repair..."
            continue
        fi
        # Disk-full failures are not transient — retrying cannot help. Surface
        # the real cause (SteamOS /var is ~230MB and backs the /etc overlay,
        # so pacman reports it as '/etc too full').
        if echo "$output" | grep -qiE "too full|not enough space|no space left"; then
            print_error "A system partition ran out of space (see output above)."
            print_info "Check: df -h /var /etc — leftover build trees under /var/lib (umr, bc250-control) are common offenders and can be moved to /home."
            return $rc
        fi
        # If it looks like a transient network/download error, ask the user.
        if is_network_error "$output"; then
            # Clean AUR cache on validity-check failures to avoid stale downloads
            if echo "$output" | grep -qiE "validity check|did not pass"; then
                local pkg
                pkg=$(echo "$output" | grep -oiE "cyan-skillfish-governor[a-z-]*" | head -1) || true
                [[ -n "$pkg" ]] && aur_clean_cache "$pkg"
            fi
            prompt_retry_or_abort "$context" || return 1
            print_info "Retrying ${context}..."
            continue
        fi
        return $rc
    done
}

steamos_writable() {
    local cmd="$1"
    local first_word="${cmd%% *}"
    first_word="${first_word#\"}"
    first_word="${first_word#\'}"
    local label="steamos: ${first_word}"
    if is_steamos; then
        print_info "SteamOS detected: disabling read-only mode..."
        if ! steamos-readonly disable; then
            print_error "Failed to disable SteamOS read-only mode."
            return 1
        fi
        run_with_retry "$cmd" "$label"
        local rc=$?
        print_info "Re-enabling SteamOS read-only mode..."
        steamos-readonly enable || true
        return $rc
    else
        run_with_retry "$cmd" "$label"
    fi
}

ensure_build_deps() {
    local missing=()
    for bin in debugedit fakeroot; do
        command -v "$bin" >/dev/null 2>&1 || missing+=("$bin")
    done
    [[ ${#missing[@]} -eq 0 ]] && return 0

    print_info "Missing makepkg dependencies: ${missing[*]}"
    steamos_writable 'pacman -Syu --noconfirm base-devel debugedit fakeroot' || {
        fail_with_log "Failed to install build dependencies." "Build Dependencies"
        return 1
    }

    for bin in debugedit fakeroot; do
        if ! command -v "$bin" >/dev/null 2>&1; then
            print_error "$bin is still missing after installation."
            return 1
        fi
    done
    print_info "Build dependencies installed."
}

aur_install() {
    local package="$1" helper
    if ! helper="$(aur_helper)"; then
        print_error "No AUR helper found (shelly, paru, or yay). Please install one first."
        return 1
    fi
    print_info "Installing $package via $helper..."
    case "$helper" in
        shelly) sudo -u "$REAL_USER" env LC_ALL=C shelly aur install "$package" ;;
        paru)   sudo -u "$REAL_USER" env LC_ALL=C paru -S --noconfirm "$package" ;;
        yay)    sudo -u "$REAL_USER" env LC_ALL=C yay -S --noconfirm "$package" ;;
    esac
}

aur_clean_cache() {
    local package="$1" helper cache_dir
    if ! helper="$(aur_helper)"; then return 0; fi
    case "$helper" in
        paru) cache_dir="${REAL_HOME}/.cache/paru/clone/${package}" ;;
        yay)  cache_dir="${REAL_HOME}/.cache/yay/${package}" ;;
        *)    return 0 ;;  # shelly manages its own cache
    esac
    if [[ -d "$cache_dir" ]]; then
        print_info "Cleaning stale AUR cache for $package..."
        rm -rf "$cache_dir"
    fi
}

aur_remove() {
    local package="$1" helper
    if ! helper="$(aur_helper)"; then
        print_error "No AUR helper found (shelly, paru, or yay). Please install one first."
        return 1
    fi
    print_info "Removing $package via $helper..."
    case "$helper" in
        shelly) LC_ALL=C shelly remove "$package" ;;
        paru)   LC_ALL=C paru -Rns --noconfirm "$package" 2>/dev/null || true ;;
        yay)    LC_ALL=C yay -Rns --noconfirm "$package" 2>/dev/null || true ;;
    esac
}

# ==============================================================================
# GOVERNORS
# ==============================================================================

# pipx home lives on the persistent /var/lib/bc250 volume — NOT the default
# ~/.local/share/pipx. Running pipx as root puts the venv under /root/.local
# which sits on the read-only A/B rootfs: every SteamOS update wipes it and
# any repair attempt fails with EROFS, leaving bc250-smu-oc.service dead
# (203/EXEC on the venv interpreter). /var is writable and survives updates
# (the VA-API driver already lives in /var/lib/bc250).
BC250_PIPX_HOME="/var/lib/bc250/pipx"
# Plain-venv home for bc250-smu-oc — replaces the pipx install path (issue #41:
# pipx's shared-venv pip bootstrap keeps breaking across Python bumps; a plain
# venv has no moving parts and survives updates the same way).
BC250_SMU_VENV="/var/lib/bc250/smu-oc-venv"
BC250_PIPX_BIN_DIR="/var/lib/bc250/bin"
# Self-contained pipx venv, also on the persistent volume — last-resort
# fallback when pacman is unavailable, and it survives A/B updates.
BC250_PIPX_VENV="/var/lib/bc250/pipx-venv"

bc250_pipx() {
    mkdir -p "$BC250_PIPX_HOME" "$BC250_PIPX_BIN_DIR" 2>/dev/null || true
    # A wiped pacman package can leave a dead /usr/bin/pipx behind (binary
    # present, site-packages gone after a Python minor bump) — prefer the
    # vendored pipx whenever the system one is missing or broken.
    local pipx_bin="pipx"
    if ! command -v pipx &>/dev/null || ! pipx --version &>/dev/null; then
        [[ -x "$BC250_PIPX_VENV/bin/pipx" ]] && pipx_bin="$BC250_PIPX_VENV/bin/pipx"
    fi
    PIPX_HOME="$BC250_PIPX_HOME" PIPX_BIN_DIR="$BC250_PIPX_BIN_DIR" "$pipx_bin" "$@"
}

# pip's PEP-517 hooks run inside pipx's SHARED venv (PIPX_HOME/shared), not
# the package venv — so --no-build-isolation needs setuptools.build_meta to
# be importable by that interpreter. pipx creates the shared venv without
# system-site-packages; seed it with a .pth pointing at the system site so
# the hook finds setuptools without touching PyPI. If the shared venv does
# not exist yet (first install), pre-create it with --system-site-packages —
# pipx adopts a valid existing shared venv.
cpu_governor_seed_shared() {
    local shared_py="$BC250_PIPX_HOME/shared/bin/python" sys_site shared_site
    if [[ -x $shared_py ]]; then
        # A shared venv created under an older Python survives SteamOS
        # updates but becomes unusable — pipx then injects no working pip
        # into new package venvs and every install dies inside
        # list_installed_packages with a JSONDecodeError on empty stdout.
        # Recreate it on Python version mismatch or when pip does not run.
        local sys_mm shared_mm
        sys_mm=$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null)
        [[ -n $sys_mm ]] || return 1   # can't judge staleness without a working system python
        shared_mm=$("$shared_py" -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null)
        if [[ $shared_mm != "$sys_mm" ]] || ! "$shared_py" -m pip --version &>/dev/null; then
            print_info "Stale pipx shared venv (python ${shared_mm:-none}, system ${sys_mm:-?}) — recreating..."
            rm -rf "$BC250_PIPX_HOME/shared"
        fi
    fi
    if [[ ! -x $shared_py ]]; then
        python3 -m venv --system-site-packages "$BC250_PIPX_HOME/shared" 2>/dev/null || true
        # ensurepip can be skipped on some images — make sure shared has pip,
        # pipx depends on it for every package venv it creates.
        [[ -x $shared_py ]] && ! "$shared_py" -m pip --version &>/dev/null && \
            "$shared_py" -m ensurepip --default-pip &>/dev/null || true
    fi
    [[ -x $shared_py ]] || return 1
    "$shared_py" -c 'import setuptools.build_meta' &>/dev/null && return 0
    sys_site=$(python3 -c 'import sysconfig; print(sysconfig.get_paths()["purelib"])' 2>/dev/null)
    shared_site=$("$shared_py" -c 'import sysconfig; print(sysconfig.get_paths()["purelib"])' 2>/dev/null)
    [[ -n $sys_site && -d $sys_site && -n $shared_site ]] || return 1
    mkdir -p "$shared_site" 2>/dev/null || return 1
    echo "$sys_site" > "$shared_site/zz-bc250-system-site.pth" 2>/dev/null || return 1
    "$shared_py" -c 'import setuptools.build_meta' &>/dev/null
}

# Install the governor into a plain venv on the persistent /var volume. The
# source is copied to a scratch dir first: stale root-owned build/ or egg-info
# artifacts in the vendored tree make the in-tree wheel build fail with a
# confusing Permission denied, and building out-of-tree keeps git status clean.
cpu_governor_venv_install() {
    local tmp; tmp=$(mktemp -d /var/lib/bc250/smu-oc-build.XXXXXX) || return 1
    cp -a ./. "$tmp/" || { rm -rf "$tmp"; return 1; }
    python3 -m venv --clear --system-site-packages "$BC250_SMU_VENV" || { rm -rf "$tmp"; return 1; }
    # --no-build-isolation uses the system setuptools (no PyPI); fall back to
    # the normal isolated build if the system lacks it.
    if ! "$BC250_SMU_VENV/bin/python" -m pip install -q --no-build-isolation --force-reinstall "$tmp"; then
        print_info "Local-build install failed — retrying with standard isolated install..."
        "$BC250_SMU_VENV/bin/python" -m pip install -q --force-reinstall "$tmp" || { rm -rf "$tmp"; return 1; }
    fi
    rm -rf "$tmp"
    mkdir -p "$BC250_PIPX_BIN_DIR"
    ln -sf "$BC250_SMU_VENV"/bin/bc250-* "$BC250_PIPX_BIN_DIR/"
}

# Older installs left pipx shims in /root/.local/bin pointing at the wiped
# /root/.local/share/pipx tree — pipx warns "already on your PATH" and a bare
# `sudo bc250-apply` can still hit the dead shim. Remove only symlinks that
# point into the legacy tree.
cpu_governor_clean_stale_shims() {
    local shim target
    for shim in /root/.local/bin/bc250-apply /root/.local/bin/bc250-detect; do
        [[ -L $shim ]] || continue
        target=$(readlink "$shim" 2>/dev/null)
        case "$target" in
            /root/.local/share/pipx/*|/root/.local/pipx/*)
                rm -f "$shim"
                print_info "Removed stale shim $shim (pointed at wiped $target)."
                ;;
        esac
    done
}

cpu_governor_installed() {
    systemctl is-enabled bc250-smu-oc.service &>/dev/null || \
        [[ -x "$BC250_SMU_VENV/bin/bc250-detect" ]] || \
        bc250_pipx list 2>&1 | grep -q 'bc250-smu-oc'
}

cpu_governor_venv_healthy() {
    export PATH="$BC250_PIPX_BIN_DIR:$PATH:/root/.local/bin:${REAL_HOME:-/root}/.local/bin"
    command -v bc250-detect &>/dev/null && bc250-detect --help &>/dev/null
}

cpu_governor_ensure_pipx() {
    # Existence alone is not enough: an update can leave /usr/bin/pipx
    # present but dead (its site-packages were wiped by a Python bump).
    command -v pipx &>/dev/null && pipx --version &>/dev/null && return 0
    [[ -x "$BC250_PIPX_VENV/bin/pipx" ]] && "$BC250_PIPX_VENV/bin/pipx" --version &>/dev/null && return 0

    print_info "pipx missing or broken (SteamOS update wipes pacman packages) — reinstalling..."
    if steamos_writable 'pacman -Syu --noconfirm --needed python-pipx python-setuptools'; then
        command -v pipx &>/dev/null && pipx --version &>/dev/null && return 0
    fi

    # Last resort: self-contained pipx on the persistent /var volume. Needs
    # PyPI once, then survives updates and is rebuilt here when broken.
    print_info "pacman route unavailable — building self-contained pipx in $BC250_PIPX_VENV..."
    # --system-site-packages: Arch disables ensurepip (no bin/pip in a plain
    # venv); system-site lets `python -m pip` resolve the system pip instead.
    if python3 -m venv --clear --system-site-packages "$BC250_PIPX_VENV" && \
       "$BC250_PIPX_VENV/bin/python" -m pip install -q pipx && \
       "$BC250_PIPX_VENV/bin/pipx" --version &>/dev/null; then
        print_success "Using vendored pipx at $BC250_PIPX_VENV (survives SteamOS updates)."
        return 0
    fi
    fail_with_log "Failed to install pipx (pacman and vendored-venv fallback both failed). Try: sudo pacman -S python-pipx" "CPU Governor — pipx dependency"
    return 1
}

cpu_governor_repair_venv() {
    print_info "bc250-detect venv is broken (likely after SteamOS update). Reinstalling..."
    # Migrate any legacy pipx install away, then rebuild the plain venv.
    bc250_pipx uninstall bc250-smu-oc 2>/dev/null || true
    local cpu_gov_dir="$EXTERNAL_DIR/bc250_smu_oc"
    if [[ ! -d "$cpu_gov_dir" ]]; then
        fail_with_log "Vendored bc250_smu_oc not found at $cpu_gov_dir." "CPU Governor — missing vendored repo for venv repair"
        return 1
    fi
    pushd "$cpu_gov_dir" >/dev/null || return 1
    run_with_retry "cpu_governor_venv_install" "venv install bc250_smu_oc" || {
        fail_with_log "Failed to reinstall bc250_smu_oc into the venv." "CPU Governor — venv reinstall"
        popd >/dev/null || true
        return 1
    }
    popd >/dev/null || true
    cpu_governor_clean_stale_shims
    export PATH="$BC250_PIPX_BIN_DIR:$PATH"
    print_success "bc250-detect venv repaired."
}

cpu_governor_setup() {
    print_step "01-S" "CPU Governor — Configuration Setup"

    # Ensure pipx-installed binaries are on PATH regardless of install path
    export PATH="$BC250_PIPX_BIN_DIR:$PATH:/root/.local/bin:${REAL_HOME:-/root}/.local/bin"
    # Also pick up pipx ensurepath output if available
    command -v pipx &>/dev/null && eval "$(pipx ensurepath --shell 2>/dev/null || true)" || true

    if ! command -v bc250-apply &>/dev/null; then
        fail_with_log "bc250-apply not found in PATH. Install the CPU governor package first." "CPU Governor Setup — missing bc250-apply"
        return 1
    fi

    local cpu_dir="$EXTERNAL_DIR/bc250_smu_oc"
    if [[ -d "$cpu_dir" ]]; then
        cd "$cpu_dir" || return 1
        print_info "Running bc250-detect..."
        bc250-detect --frequency 3500 --vid 1000 --keep || {
            fail_with_log "bc250-detect failed." "CPU Governor Setup — bc250-detect"
            cd - >/dev/null || true
            return 1
        }
        print_info "Applying overclock config and installing systemd service..."
        bc250-apply --install overclock.conf || {
            fail_with_log "bc250-apply failed." "CPU Governor Setup — bc250-apply"
            cd - >/dev/null || true
            return 1
        }
        cd - >/dev/null || true
    elif [[ -f /etc/bc250-smu-oc.conf ]]; then
        print_info "Repository directory not found — re-creating systemd service from existing /etc/bc250-smu-oc.conf..."
        bc250-apply --install /etc/bc250-smu-oc.conf || {
            fail_with_log "bc250-apply failed." "CPU Governor Setup — bc250-apply existing config"
            return 1
        }
    else
        fail_with_log "No vendored bc250_smu_oc repository and no existing /etc/bc250-smu-oc.conf to re-apply." "CPU Governor Setup — missing source"
        return 1
    fi

    print_info "Enabling and starting systemd service..."
    systemctl daemon-reload 2>/dev/null || true
    systemctl enable --now bc250-smu-oc.service || {
        fail_with_log "Failed to enable service." "CPU Governor Setup — enable service"
        return 1
    }
    print_success "CPU Governor configuration applied successfully!"
}

run_cpu_governor() {
    print_step "01" "Installing CPU Governor"

    if cpu_governor_installed; then
        if ! cpu_governor_venv_healthy; then
            print_info "CPU governor is installed but the pipx venv is broken (common after SteamOS updates)."
            cpu_governor_repair_venv || return 1
            cpu_governor_setup || return 1
            print_success "CPU Governor repaired and configured successfully!"
            return 0
        fi
        if confirm "CPU governor is already installed. Reinstall it?"; then
            print_info "Removing existing installation..."
            systemctl stop bc250-smu-oc.service 2>/dev/null || true
            systemctl disable bc250-smu-oc.service 2>/dev/null || true
            bc250_pipx uninstall bc250-smu-oc 2>/dev/null || true
            [[ -f /etc/bc250-smu-oc.conf ]] && rm -f /etc/bc250-smu-oc.conf
            [[ -d "bc250_smu_oc" ]] && rm -rf "bc250_smu_oc"
        else
            print_info "Keeping existing installation — running configuration setup instead..."
            cpu_governor_setup
            return $?
        fi
    fi

    print_info "Installing dependencies: setuptools, stress"
    # setuptools enables the PyPI-free --no-build-isolation build; stress is
    # optional (stress helper). Both best-effort — their absence is not fatal.
    steamos_writable 'pacman -S --noconfirm --needed python-setuptools stress' || \
        print_warning "Could not install python-setuptools/stress — continuing (pip will fetch build deps from PyPI)."

    # A half-interrupted pacman run can leave a corrupt stress binary
    # (Exec format error when bc250-detect forks it). Verify it runs;
    # one reinstall attempt, then warn — detect needs it.
    if command -v stress &>/dev/null && ! stress --version &>/dev/null; then
        print_warning "'stress' is installed but not runnable — reinstalling..."
        steamos_writable 'pacman -S --noconfirm stress' || true
        stress --version &>/dev/null || \
            print_warning "'stress' is still broken — bc250-detect will fail. Reinstall it manually: sudo pacman -S stress"
    fi

    CPU_GOVERNOR_DIR="$EXTERNAL_DIR/bc250_smu_oc"
    if [[ ! -d "$CPU_GOVERNOR_DIR" ]]; then
        fail_with_log "Vendored bc250_smu_oc not found at $CPU_GOVERNOR_DIR." "CPU Governor Install — missing vendored repo"
        return 1
    fi
    print_info "Using vendored bc250_smu_oc repository..."
    pushd "$CPU_GOVERNOR_DIR" >/dev/null || return 1
    print_info "Installing into $BC250_SMU_VENV (plain venv — no pipx)..."
    bc250_pipx uninstall bc250-smu-oc 2>/dev/null || true
    run_with_retry "cpu_governor_venv_install" "venv install bc250_smu_oc" || { fail_with_log "Failed to install into the venv." "CPU Governor Install — venv install"; popd >/dev/null || true; return 1; }
    popd >/dev/null || true
    cpu_governor_clean_stale_shims
    export PATH="$BC250_PIPX_BIN_DIR:$PATH"

    if ! cpu_governor_venv_healthy; then
        print_info "venv install completed but bc250-detect is still not working. Attempting reinstall..."
        cpu_governor_repair_venv || return 1
    fi

    cpu_governor_setup || return 1
    print_success "CPU Governor installed successfully!"
}

gpu_governor_installed() {
    systemctl is-enabled cyan-skillfish-governor-smu.service &>/dev/null || \
        pacman -Qq cyan-skillfish-governor-smu &>/dev/null || \
        [[ -x /usr/bin/cyan-skillfish-governor-smu ]]
}

gpu_governor_setup() {
    print_step "02-S" "GPU Governor — Configuration Setup"
    # The AUR package's default-config.toml ships with dbus.enabled unset
    # (defaults to false) -- the governor needs it true to expose its D-Bus
    # interface. See: https://github.com/filippor/cyan-skillfish-governor
    if [[ -f "$GPU_DEST" ]] && ! grep -q '^\[dbus\]' "$GPU_DEST"; then
        print_info "Enabling dbus.enabled in $GPU_DEST..."
        printf '[dbus]\nenabled = true\n' | cat - "$GPU_DEST" > "${GPU_DEST}.tmp" && mv "${GPU_DEST}.tmp" "$GPU_DEST"
    fi
    print_info "Enabling and starting systemd service..."
    # Stale admin-unit artifacts in /etc shadow the packaged unit and make
    # `enable --now` fail (e.g. old drop-ins referencing binaries that no
    # longer exist — reported as ExecStartPre 203/EXEC restart loops).
    # The AUR package ships its own unit under /usr/lib/systemd/system, so
    # anything under /etc/systemd/system for this unit is foreign/stale.
    local gpu_unit="/etc/systemd/system/cyan-skillfish-governor-smu.service"
    if [[ -f "$gpu_unit" || -d "${gpu_unit}.d" || -L "/etc/systemd/system/multi-user.target.wants/cyan-skillfish-governor-smu.service" ]]; then
        print_info "Removing stale /etc unit override for cyan-skillfish-governor-smu..."
        systemctl stop cyan-skillfish-governor-smu.service 2>/dev/null || true
        systemctl disable cyan-skillfish-governor-smu.service 2>/dev/null || true
        rm -f "$gpu_unit" "/etc/systemd/system/multi-user.target.wants/cyan-skillfish-governor-smu.service"
        rm -rf "${gpu_unit}.d"
        systemctl daemon-reload || true
    fi
    # v0.4.15+ unit BindsTo=dev-cyan_skillfish_gpu.device, created by its udev
    # rule. A freshly installed rule only tags the render node at the next
    # boot (we deliberately never re-trigger drm mid-session), so `enable
    # --now` would block on the device job and then fail. Enable only, and
    # let it start at boot.
    if ! gpu_governor_device_ready; then
        systemctl enable cyan-skillfish-governor-smu.service || {
            fail_with_log "Failed to enable GPU governor service." "GPU Governor Setup — enable service"
            return 1
        }
        print_success "GPU Governor enabled — it starts after the next REBOOT (new udev rule)."
        return 0
    fi
    systemctl enable --now cyan-skillfish-governor-smu.service || {
        fail_with_log "Failed to enable GPU governor service." "GPU Governor Setup — enable service"
        return 1
    }
    print_success "GPU Governor configuration applied successfully!"
}

# v0.4.15+ governor unit BindsTo=dev-cyan_skillfish_gpu.device, which only
# exists once its udev rule has tagged the render node at boot (we never
# re-trigger drm mid-session). Before that, a (re)start fails with
# "A dependency job ... failed".
gpu_governor_device_ready() {
    [[ "$(systemctl show -p ActiveState --value dev-cyan_skillfish_gpu.device 2>/dev/null)" == active ]] && return 0
    grep -qs 'BindsTo=dev-cyan_skillfish_gpu.device' \
        /usr/lib/systemd/system/cyan-skillfish-governor-smu.service \
        /etc/systemd/system/cyan-skillfish-governor-smu.service && return 1
    return 0   # older unit without the device dependency
}

# Restart the GPU governor to pick up a new config, or defer to the next boot.
gpu_governor_restart() {
    if ! gpu_governor_device_ready; then
        print_warning "GPU config saved — the governor starts with it after the next REBOOT (its udev rule is new)."
        return 0
    fi
    systemctl restart "$GPU_SERVICE"
    if systemctl is-active --quiet "$GPU_SERVICE"; then
        print_success "${1:-GPU service is running with current config.}"
    else
        print_error "GPU service failed to start! Check: journalctl -u $GPU_SERVICE"
    fi
}

GPU_GOVERNOR_VER="0.4.15"
GPU_GOVERNOR_SHA256="69e6a9eb485cce7db98a7e03189d68c30b987dbcac6e810c428ea170778f0822"
GPU_GOVERNOR_RAW="https://raw.githubusercontent.com/filippor/cyan-skillfish-governor/v${GPU_GOVERNOR_VER}"

# Prebuilt-binary install — the AUR PKGBUILD compiles with cargo and the Rust
# toolchain segfaults on a number of SteamOS installs (issues #45/#49/#54),
# often mid-build while the user watches a dead screen. Upstream publishes a
# signed tarball; we fetch it plus the unit/dbus/udev/perf-mode files from the
# same git tag. Layout matches the PKGBUILD package() step.
gpu_governor_install_prebuilt() {
    local tb="cyan-skillfish-governor-smu-v${GPU_GOVERNOR_VER}-x86_64-linux.tar.gz"
    local url="https://github.com/filippor/cyan-skillfish-governor/releases/download/v${GPU_GOVERNOR_VER}/${tb}"
    local tmp; tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' RETURN

    print_info "Downloading prebuilt governor v${GPU_GOVERNOR_VER} (no Rust build)..."
    curl -fSL --progress-bar -o "$tmp/$tb" "$url" || {
        fail_with_log "Failed to download the governor tarball." "GPU Governor — download"; return 1; }
    echo "${GPU_GOVERNOR_SHA256}  $tmp/$tb" | sha256sum -c - >/dev/null || {
        fail_with_log "Governor tarball checksum mismatch." "GPU Governor — sha256"; return 1; }
    tar -xzf "$tmp/$tb" -C "$tmp" || { fail_with_log "Could not extract governor tarball." "GPU Governor — extract"; return 1; }
    local root="$tmp/cyan-skillfish-governor-smu-v${GPU_GOVERNOR_VER}-x86_64-linux"

    install -Dm0755 "$root/cyan-skillfish-governor-smu" /usr/bin/cyan-skillfish-governor-smu
    [[ -f "$GPU_DEST" ]] || install -Dm0644 "$root/config.toml" "$GPU_DEST"
    install -Dm0644 "$root/70-cyan-skillfish-governor.rules" /usr/lib/udev/rules.d/70-cyan-skillfish-governor.rules
    # Files missing from the release tarball — fetch from the same git tag
    curl -fsSL -o /usr/lib/systemd/system/cyan-skillfish-governor-smu.service \
        "$GPU_GOVERNOR_RAW/cyan-skillfish-governor-smu.service" || {
        fail_with_log "Could not fetch the upstream service unit." "GPU Governor — unit"; return 1; }
    curl -fsSL -o /usr/share/dbus-1/system.d/com.cyanskillfish.Governor.conf \
        "$GPU_GOVERNOR_RAW/com.cyanskillfish.Governor.conf" || {
        fail_with_log "Could not fetch the D-Bus policy." "GPU Governor — dbus"; return 1; }
    curl -fsSL -o /usr/bin/cyan-skillfish-performance-mode \
        "$GPU_GOVERNOR_RAW/scripts/cyan-skillfish-performance-mode" || {
        fail_with_log "Could not fetch cyan-skillfish-performance-mode." "GPU Governor — perf-mode"; return 1; }
    chmod 755 /usr/bin/cyan-skillfish-performance-mode

    systemctl daemon-reload
    # NOTE: deliberately no `udevadm trigger --subsystem-match=drm` — re-probing
    # the drm device mid-session is a suspect for the black/green-screen reports;
    # the rule takes effect on next boot/device event anyway.
}

run_gpu_governor() {
    print_step "02" "Installing GPU Governor"

    if gpu_governor_installed; then
        if confirm "GPU governor is already installed. Reinstall it?"; then
            print_info "Removing existing installation..."
            systemctl stop cyan-skillfish-governor-smu.service 2>/dev/null || true
            systemctl disable cyan-skillfish-governor-smu.service 2>/dev/null || true
            steamos_writable 'aur_remove cyan-skillfish-governor-smu' || true
            run_revert_gpu_governor_files 2>/dev/null || true
        else
            print_info "Keeping existing installation — running configuration setup instead..."
            gpu_governor_setup
            return $?
        fi
    fi

    print_info "Installing cyan-skillfish-governor-smu (prebuilt upstream binary)..."
    if ! steamos_writable 'gpu_governor_install_prebuilt'; then
        print_error "Prebuilt install failed — falling back to the AUR source build (needs cargo)..."
        ensure_build_deps || return 1
        aur_clean_cache cyan-skillfish-governor-smu
        steamos_writable 'aur_install cyan-skillfish-governor-smu' || {
            fail_with_log "Failed to install GPU governor." "GPU Governor Install — prebuilt+AUR"
            return 1
        }
    fi

    gpu_governor_setup || return 1
    print_success "GPU Governor installed and started successfully!"
}

run_revert_cpu_governor() {
    print_step "R-1" "Revert CPU Governor — Removing bc250-smu-oc"

    if ! systemctl is-enabled bc250-smu-oc.service &>/dev/null && \
       [[ ! -x "$BC250_SMU_VENV/bin/bc250-detect" ]] && \
       ! bc250_pipx list 2>/dev/null | grep -q 'bc250-smu-oc' && \
       ! pipx list 2>/dev/null | grep -q 'bc250-smu-oc'; then
        print_info "CPU governor does not appear to be installed — nothing to revert."
        return 0
    fi

    if ! confirm "This will stop, disable, and remove the bc250-smu-oc service. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    systemctl stop bc250-smu-oc.service 2>/dev/null || true
    systemctl disable bc250-smu-oc.service 2>/dev/null || true
    rm -rf "$BC250_SMU_VENV"
    rm -f "$BC250_PIPX_BIN_DIR"/bc250-apply "$BC250_PIPX_BIN_DIR"/bc250-detect
    bc250_pipx uninstall bc250-smu-oc 2>/dev/null || true
    # Also clear any legacy venv under the default pipx home (/root/.local)
    pipx uninstall bc250-smu-oc 2>/dev/null || true
    [[ -f /etc/bc250-smu-oc.conf ]] && rm -f /etc/bc250-smu-oc.conf
    print_success "CPU governor removed successfully."
}

run_revert_gpu_governor() {
    print_step "R-2" "Revert GPU Governor — Removing cyan-skillfish-governor-smu"

    if ! systemctl is-enabled cyan-skillfish-governor-smu.service &>/dev/null && \
       ! pacman -Qq cyan-skillfish-governor-smu &>/dev/null && \
       [[ ! -x /usr/bin/cyan-skillfish-governor-smu ]]; then
        print_info "GPU governor does not appear to be installed — nothing to revert."
        return 0
    fi

    if ! confirm "This will stop, disable, and remove the cyan-skillfish-governor-smu service. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    systemctl stop cyan-skillfish-governor-smu.service 2>/dev/null || true
    systemctl disable cyan-skillfish-governor-smu.service 2>/dev/null || true
    steamos_writable 'aur_remove cyan-skillfish-governor-smu' || true
    run_revert_gpu_governor_files
    print_success "GPU governor removed successfully."
}

# Removes files laid down by the prebuilt-binary install path (kept separate so
# reinstalls can clean the same footprint). Leaves config.toml in place — it is
# user-edited (backup= in the PKGBUILD) and harmless without the daemon.
run_revert_gpu_governor_files() {
    steamos_writable 'rm -f /usr/bin/cyan-skillfish-governor-smu \
        /usr/bin/cyan-skillfish-performance-mode \
        /usr/lib/systemd/system/cyan-skillfish-governor-smu.service \
        /usr/share/dbus-1/system.d/com.cyanskillfish.Governor.conf \
        /usr/lib/udev/rules.d/70-cyan-skillfish-governor.rules' || true
    systemctl daemon-reload 2>/dev/null || true
}

# ==============================================================================
# CPU CORE UNLOCK (rw-r-r-0644/bc250-core-unlock)
# ==============================================================================
# BC-250 ships with 2 of its 8 CPU cores gated off (6c/12t as shipped). An
# SMU mailbox message (queue 3, msg 0x98) can overwrite the core presence
# mask directly; AGESA then enumerates all 8 cores on the *next* boot. The
# write only survives warm reboots — a full cold power-off clears the mask
# back to 6c/12t — so a boot-time systemd service re-applies it every start.
# No SteamOS-specific changes were needed: the script only touches the PCI
# config space of the host bridge and the existing cyan-skillfish-governor
# service, both already present on this toolkit's supported systems.
# EXPERIMENTAL: upstream notes these cores may be disabled for a reason
# (silicon binning) — see external/bc250-core-unlock/README.md.

CORE_UNLOCK_DIR="$EXTERNAL_DIR/bc250-core-unlock"
CORE_UNLOCK_SCRIPT="$CORE_UNLOCK_DIR/bc250-unlock-cores.py"
CORE_UNLOCK_SERVICE="/etc/systemd/system/bc250-core-unlock.service"
CORE_UNLOCK_BOOT_WRAPPER="$CORE_UNLOCK_DIR/bc250-core-unlock-boot.sh"
CORE_UNLOCK_CONF="/etc/bc250-core-unlock.conf"

core_unlock_persist_installed() {
    systemctl list-unit-files bc250-core-unlock.service &>/dev/null
}

core_unlock_cores_active() {
    (( $(nproc --all 2>/dev/null || echo 0) >= 16 ))
}

install_core_unlock() {
    local auto="${1:-}"
    print_step "09" "Installing CPU Core Unlock (BC-250 6c/12t -> 8c/16t)"
    echo -e "  ${YELLOW}⚠  EXPERIMENTAL: these 2 cores may be disabled for a reason (silicon binning).${RESET}"
    echo -e "  ${YELLOW}⚠  Stress-test (mprime/stress-ng) for a few hours and check dmesg for MCEs before relying on them.${RESET}"
    echo -e "  ${YELLOW}⚠  Known issue: GPU clock reporting (pp_dpm_sclk / hwmon freq1_input) becomes inaccurate after unlocking.${RESET}"
    echo -e "  ${DIM}Fixed by the DP Audio/Video Fix (Install Manual 7), which queries GFX clock directly from the SMU and${RESET}"
    echo -e "  ${DIM}adds GPU utilization reporting. Not chained automatically here (it rebuilds a kernel module); run it too.${RESET}"
    echo -e "  ${DIM}Volatile: a cold power-off reverts to 6c/12t. A systemd service re-applies the unlock on every boot.${RESET}"
    echo -e "  ${DIM}Supports non-standard CPU masks (e.g. 0xB7) — the SMU write sets all 8 bits regardless.${RESET}"
    echo ""

    if [[ ! -f "$CORE_UNLOCK_SCRIPT" ]]; then
        fail_with_log "Vendored bc250-unlock-cores.py not found at $CORE_UNLOCK_SCRIPT." "CPU Core Unlock — missing vendored script"
        return 1
    fi

    if [[ "$auto" != "auto" ]] && ! confirm "Continue with the CPU core unlock?"; then
        print_info "Cancelled."
        return 0
    fi

    local auto_reboot_choice="yes"
    if [[ "$auto" != "auto" ]]; then
        echo ""
        echo -e "  ${DIM}After a cold power-off, the unlock always needs ONE extra reboot to take effect:${RESET}"
        echo -e "  ${DIM}the boot service rewrites the core mask, but AGESA only reads it on the FOLLOWING boot.${RESET}"
        if confirm "Automatically trigger that second reboot when needed?"; then
            auto_reboot_choice="yes"
        else
            auto_reboot_choice="no"
            print_info "Auto-reboot disabled — if status shows 'still 6c/12t' after a cold boot, run 'sudo reboot' yourself to bring up all 8 cores."
        fi
    fi

    print_info "Stopping GPU governor service (shares the SMU mailbox)..."
    local gpu_was_active=0
    systemctl is-active --quiet "$GPU_SERVICE" 2>/dev/null && gpu_was_active=1
    systemctl stop "$GPU_SERVICE" 2>/dev/null || true

    print_info "Running bc250-unlock-cores.py..."
    local unlock_output unlock_rc
    unlock_output="$(python3 "$CORE_UNLOCK_SCRIPT" 2>&1)"
    unlock_rc=$?
    echo "$unlock_output" | sed 's/^/    /'

    if (( gpu_was_active )); then
        systemctl start "$GPU_SERVICE" 2>/dev/null || true
    fi

    if (( unlock_rc != 0 )); then
        if [[ "$auto" == "auto" ]]; then
            print_warning "bc250-unlock-cores.py failed — see output above. Continuing with remaining steps (GPU CU unlock, etc.)."
        else
            fail_with_log "bc250-unlock-cores.py failed — see output above. This is expected if the core presence mask is already 0xFF (already unlocked) or on a different board/harvest." "CPU Core Unlock — bc250-unlock-cores.py"
            return 1
        fi
    fi

    # The community reports 8-core operation needs the updated (6c/8c-compatible)
    # ACPI C-/P-state tables — install/update it transparently in the same run.
    print_info "Ensuring the 6c/8c-compatible ACPI fix is installed alongside the core unlock..."
    install_acpi_fix force || print_error "ACPI fix install/update failed — CPU core unlock still applied, but C-/P-states may misbehave with 8 cores active. Retry from Install Manual (6)."

    echo "AUTO_REBOOT=$auto_reboot_choice" > "$CORE_UNLOCK_CONF"

    cat > "$CORE_UNLOCK_BOOT_WRAPPER" <<EOF
#!/usr/bin/env bash
# Generated by bc250-steamos-real-toolkit. Re-applies the CPU core unlock on
# every boot. AGESA only reads the new core presence mask on the boot AFTER
# it is written, so after a cold power-off (mask reset to 6c/12t) this always
# needs one more reboot to actually bring up 8 cores. If AUTO_REBOOT=yes in
# $CORE_UNLOCK_CONF, that second reboot is triggered automatically -- but
# only right after a fresh mask write, never on an already-0xFF boot, so a
# genuine enumeration failure can't turn this into a reboot loop.
set -u

AUTO_REBOOT="no"
[[ -f "$CORE_UNLOCK_CONF" ]] && source "$CORE_UNLOCK_CONF"

output="\$(/usr/bin/python3 "$CORE_UNLOCK_SCRIPT" 2>&1)"
rc=\$?
echo "\$output"

cores_active=0
(( \$(nproc --all 2>/dev/null || echo 0) >= 16 )) && cores_active=1

if (( rc == 0 )) && [[ "\$output" == *"OK. Reboot"* ]] && (( ! cores_active )); then
    if [[ "\$AUTO_REBOOT" == "yes" ]]; then
        echo "bc250-core-unlock: mask just written, auto-rebooting to bring up all 8 cores..."
        systemctl reboot
    else
        echo "bc250-core-unlock: mask written but AUTO_REBOOT=no in $CORE_UNLOCK_CONF -- reboot manually to bring up all 8 cores."
    fi
fi

exit \$rc
EOF
    chmod 755 "$CORE_UNLOCK_BOOT_WRAPPER"
    chown "$REAL_USER":"$REAL_USER" "$CORE_UNLOCK_BOOT_WRAPPER" 2>/dev/null || true

    cat > "$CORE_UNLOCK_SERVICE" <<EOF
[Unit]
Description=Re-apply BC-250 CPU core unlock (volatile across cold boot)
After=sysinit.target

[Service]
Type=oneshot
ExecStartPre=-/usr/bin/systemctl stop cyan-skillfish-governor-smu.service
ExecStart=$CORE_UNLOCK_BOOT_WRAPPER
ExecStartPost=-/usr/bin/systemctl start cyan-skillfish-governor-smu.service
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable bc250-core-unlock.service

    print_success "CPU core unlock applied and boot-time re-apply service installed. Reboot to bring up all 8 cores/16 threads."
    if [[ "$auto_reboot_choice" == "yes" ]]; then
        print_info "Auto-reboot is ON: after a cold power-off, the machine will reboot itself once more automatically to finish bringing up all 8 cores."
    else
        print_info "Auto-reboot is OFF: after a cold power-off, run 'sudo reboot' yourself once status shows 'still 6c/12t'."
    fi
}

# ==============================================================================
# RAM/VRAM SPLIT (fanoush/bc250_memcfg)
# ==============================================================================
# The BC-250 shares 16GB of RAM between CPU and GPU (UMA). The stock BIOS
# reserves a fixed minimum VRAM size (UMA_SIZE, stored in battery-backed
# CMOS) of 8192MB (8GB RAM / 8GB VRAM), locking half the machine's memory to
# the GPU even at idle. Dropping UMA_SIZE to 512 (the documented minimum
# floor) frees nearly all RAM when idle; Linux's amdgpu/ttm driver still
# dynamically grows VRAM above that floor as games need it, up to a
# kernel-enforced ceiling that defaults to roughly half of free RAM. That
# default ceiling can be too low for games wanting 8GB+ VRAM, so we also
# raise it via the ttm.pages_limit kernel parameter. Neither setting needs a
# modded BIOS -- UMA_SIZE is a plain CMOS write via a small vendored tool
# (fanoush/bc250_memcfg), compiled locally from source at install time.
# See: https://elektricm.github.io/amd-bc250-docs/bios/vram/

RAM_SPLIT_DIR="$EXTERNAL_DIR/bc250_memcfg"
RAM_SPLIT_BIN="$RAM_SPLIT_DIR/bc250memcfg"
RAM_SPLIT_DEFAULT_UMA_MB=512
RAM_SPLIT_STOCK_UMA_MB=8192
RAM_SPLIT_DEFAULT_TTM_PAGES=3145728   # ~12GB dynamic VRAM ceiling (4KiB pages)

ram_split_bc250_detected() {
    command -v lspci >/dev/null 2>&1 && lspci -Dn 2>/dev/null | grep -qi '1002:13fe'
}

ram_split_gcc_can_compile() {
    command -v gcc >/dev/null 2>&1 || return 1
    local probe; probe=$(mktemp -u --suffix=.c)
    printf '#include <stdio.h>\nint main(void){return 0;}\n' > "$probe"
    gcc "$probe" -o "${probe%.c}.out" >/dev/null 2>&1
    local rc=$?
    rm -f "$probe" "${probe%.c}.out"
    return $rc
}

ram_split_build_tool() {
    [[ -x "$RAM_SPLIT_BIN" ]] && return 0
    if [[ ! -f "$RAM_SPLIT_DIR/main.cpp" ]]; then
        fail_with_log "Vendored bc250_memcfg source not found at $RAM_SPLIT_DIR." "RAM/VRAM Split — missing vendored source"
        return 1
    fi
    if ! ram_split_gcc_can_compile; then
        # gcc may be present but glibc headers (stdio.h etc.) missing/stripped
        # on the SteamOS overlay -- force-reinstall rather than relying on
        # pacman's "already installed" bookkeeping (which --needed respects).
        print_info "gcc / libc headers missing or broken — (re)installing base-devel + glibc..."
        steamos_writable 'pacman -Sy --noconfirm base-devel glibc' || {
            fail_with_log "Failed to install gcc/glibc." "RAM/VRAM Split — gcc"
            return 1
        }
    fi
    if ! ram_split_gcc_can_compile; then
        fail_with_log "gcc still cannot compile a plain C program after reinstalling base-devel/glibc (missing /usr/include headers on this SteamOS image). Check 'pacman -Qo /usr/include/stdio.h' and 'ls /usr/include/stdio.h'." "RAM/VRAM Split — gcc headers"
        return 1
    fi
    print_info "Building bc250memcfg from vendored source..."
    (cd "$RAM_SPLIT_DIR" && gcc -Os -s main.cpp -o bc250memcfg) || {
        fail_with_log "Failed to build bc250memcfg." "RAM/VRAM Split — build"
        return 1
    }
}

ram_split_current_uma() {
    [[ -x "$RAM_SPLIT_BIN" ]] || return 1
    local val
    val=$(timeout 5 "$RAM_SPLIT_BIN" 2>/dev/null | awk -F= '$1 == "UMA_SIZE" {print $2}' | tr -d ' \r')
    [[ -n "$val" ]] || return 1
    echo "$((10#$val))"
}

ram_split_installed() {
    [[ -f "$GRUB_DEFAULT" ]] && grep -qE 'GRUB_CMDLINE_LINUX_DEFAULT=.*ttm\.pages_limit=' "$GRUB_DEFAULT" 2>/dev/null
}

install_ram_split() {
    local auto="${1:-}"
    print_step "10" "Installing RAM/VRAM Split (UMA_SIZE=${RAM_SPLIT_DEFAULT_UMA_MB}MB dynamic + ttm.pages_limit ceiling)"
    echo -e "  ${YELLOW}⚠  Writes to the BC-250's battery-backed CMOS (BIOS memory config) — no modded BIOS needed.${RESET}"
    echo -e "  ${DIM}Frees nearly all 16GB of RAM at idle (stock BIOS permanently reserves 8GB for VRAM);${RESET}"
    echo -e "  ${DIM}the GPU still dynamically claims up to ~12GB when a game needs it (ttm.pages_limit).${RESET}"
    echo -e "  ${DIM}Recovery if something goes wrong: clear CMOS via the board's jumper/battery.${RESET}"
    echo ""

    if [[ "$auto" != "auto" ]] && ! confirm "Continue with the RAM/VRAM split configuration?"; then
        print_info "Cancelled."
        return 0
    fi

    if ! ram_split_bc250_detected; then
        fail_with_log "BC-250 GPU (PCI ID 1002:13fe) not detected — refusing the CMOS write to avoid corrupting unrelated hardware." "RAM/VRAM Split — hardware check"
        return 1
    fi

    ram_split_build_tool || return 1

    print_info "Writing UMA_SIZE=${RAM_SPLIT_DEFAULT_UMA_MB} to CMOS..."
    local output
    output=$("$RAM_SPLIT_BIN" UMA_SIZE "$RAM_SPLIT_DEFAULT_UMA_MB" 2>&1)
    echo "$output" | sed 's/^/    /'
    [[ "$output" == "setting UMA_SIZE to $RAM_SPLIT_DEFAULT_UMA_MB" ]] || {
        fail_with_log "bc250memcfg did not confirm the UMA_SIZE write." "RAM/VRAM Split — CMOS write"
        return 1
    }
    local readback
    readback=$(ram_split_current_uma)
    [[ "$readback" == "$RAM_SPLIT_DEFAULT_UMA_MB" ]] || {
        fail_with_log "CMOS readback is ${readback:-unknown}MB, not the requested ${RAM_SPLIT_DEFAULT_UMA_MB}MB." "RAM/VRAM Split — CMOS readback"
        return 1
    }

    print_info "Raising the kernel's dynamic VRAM ceiling (ttm.pages_limit)..."
    steamos_writable "
        cp \"$GRUB_DEFAULT\" \"$GRUB_DEFAULT.bak\"
        sed -i 's/ ttm\\.pages_limit=[0-9]*//g; s/ttm\\.pages_limit=[0-9]* //g; s/ttm\\.pages_limit=[0-9]*//g' \"$GRUB_DEFAULT\"
        sed -i 's/GRUB_CMDLINE_LINUX_DEFAULT=\"\\([^\"]*\\)\"/GRUB_CMDLINE_LINUX_DEFAULT=\"\\1 ttm.pages_limit=$RAM_SPLIT_DEFAULT_TTM_PAGES\"/' \"$GRUB_DEFAULT\"
        grub_regen
    " || {
        fail_with_log "Failed to update GRUB with ttm.pages_limit." "RAM/VRAM Split — grub"
        return 1
    }

    print_success "RAM/VRAM split configured! UMA_SIZE=${RAM_SPLIT_DEFAULT_UMA_MB}MB (CMOS), ttm.pages_limit=$RAM_SPLIT_DEFAULT_TTM_PAGES (~12GB dynamic ceiling). Reboot required."
    print_info "After reboot verify: ${CYAN}free -h${RESET} and ${CYAN}cat /sys/class/drm/card0/device/mem_info_vram_total${RESET}"
}

run_revert_ram_split() {
    print_step "R-10" "Revert RAM/VRAM Split — restore stock ${RAM_SPLIT_STOCK_UMA_MB}MB split"

    if ! ram_split_installed; then
        print_info "RAM/VRAM split does not appear to be installed — nothing to revert."
        return 0
    fi

    if ! confirm "This restores the stock UMA_SIZE=${RAM_SPLIT_STOCK_UMA_MB} split and removes ttm.pages_limit from GRUB. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    if [[ -x "$RAM_SPLIT_BIN" ]] && ram_split_bc250_detected; then
        print_info "Restoring stock UMA_SIZE=${RAM_SPLIT_STOCK_UMA_MB} in CMOS..."
        local output
        output=$("$RAM_SPLIT_BIN" UMA_SIZE "$RAM_SPLIT_STOCK_UMA_MB" 2>&1)
        echo "$output" | sed 's/^/    /'
    else
        print_info "bc250memcfg unavailable — skipping CMOS restore (only removing the GRUB ttm.pages_limit override)."
    fi

    steamos_writable "
        cp \"$GRUB_DEFAULT\" \"$GRUB_DEFAULT.bak\"
        sed -i 's/ ttm\\.pages_limit=[0-9]*//g; s/ttm\\.pages_limit=[0-9]* //g; s/ttm\\.pages_limit=[0-9]*//g' \"$GRUB_DEFAULT\"
        grub_regen
    " || {
        fail_with_log "Failed to remove ttm.pages_limit from GRUB." "RAM/VRAM Split — grub revert"
        return 1
    }

    print_success "RAM/VRAM split reverted to stock ${RAM_SPLIT_STOCK_UMA_MB}MB split. Reboot to apply."
}

run_revert_core_unlock() {
    print_step "R-09" "Revert CPU Core Unlock"

    if ! core_unlock_persist_installed; then
        print_info "CPU core unlock service does not appear to be installed — nothing to revert."
        return 0
    fi

    if ! confirm "This will disable the boot-time re-apply service. The core mask itself only reverts to 6c/12t after a cold power-off (not immediately, and not on a warm reboot). Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    systemctl disable --now bc250-core-unlock.service 2>/dev/null || true
    rm -f "$CORE_UNLOCK_SERVICE" "$CORE_UNLOCK_BOOT_WRAPPER" "$CORE_UNLOCK_CONF"
    systemctl daemon-reload

    print_success "CPU core unlock boot service removed. The extra cores remain active until the next cold power-off."
}

# ==============================================================================
# CPU MITIGATIONS
# ==============================================================================

GRUB_DEFAULT="/etc/default/grub"
# SteamOS's update-grub writes the generated config to the ESP; classic distros
# use /boot/grub/grub.cfg. Prefer whichever actually exists.
grub_cfg_path() {
    if [[ -f /boot/grub/grub.cfg ]]; then
        echo "/boot/grub/grub.cfg"
    elif grep -q ' /efi ' /proc/mounts 2>/dev/null; then
        echo "/efi/EFI/steamos/grub.cfg"
    else
        echo "/boot/grub/grub.cfg"
    fi
}
GRUB_CFG="$(grub_cfg_path)"

# --- GRUB missing-module guard ----------------------------------------------
# SteamOS ships a pruned GRUB module set (e.g. no efi_uga.mod on 3.9.x), but
# grub-mkconfig still emits `insmod efi_uga` — unconditionally on EFI since the
# upstream "Disable loading all_video for EFI" change, or via the all_video
# fallback list on older builds. A failed insmod raises a GRUB error that stops
# boot at a "Press any key to continue..." prompt, which on a keyboard-less
# console is a permanent hang. Two layers of defense:
#   1. GRUB_VIDEO_BACKEND=efi_gop makes 00_header emit only `insmod efi_gop`,
#      so every future regeneration (toolkit, self-heal service, SteamOS
#      update, manual update-grub) stays clean.
#   2. grub_prune_missing_insmods comments out any `insmod <mod>` line whose
#      <mod>.mod is absent — repairs already-generated configs and covers
#      modules GRUB_VIDEO_BACKEND doesn't control.

grub_mod_dir() {
    local d
    for d in /boot/grub/*-efi /boot/grub/i386-pc; do
        [[ -d "$d" ]] && { echo "$d"; return 0; }
    done
    return 1
}

grub_ensure_efi_video_backend() {
    local moddir
    moddir=$(grub_mod_dir) || return 0
    [[ "$moddir" == *-efi ]] || return 0
    [[ -f "$moddir/efi_gop.mod" ]] || return 0
    [[ -w "$GRUB_DEFAULT" ]] || return 0
    if grep -qE '^GRUB_VIDEO_BACKEND="?efi_gop"?[[:space:]]*$' "$GRUB_DEFAULT"; then
        return 0
    elif grep -q '^GRUB_VIDEO_BACKEND=' "$GRUB_DEFAULT"; then
        sed -i 's/^GRUB_VIDEO_BACKEND=.*/GRUB_VIDEO_BACKEND=efi_gop/' "$GRUB_DEFAULT"
    else
        echo 'GRUB_VIDEO_BACKEND=efi_gop' >> "$GRUB_DEFAULT"
    fi
}

grub_prune_missing_insmods() {
    local moddir mod
    moddir=$(grub_mod_dir) || return 0
    [[ -f "$GRUB_CFG" && -w "$GRUB_CFG" ]] || return 0
    while read -r mod; do
        [[ -n "$mod" ]] || continue
        [[ -f "$moddir/$mod.mod" ]] || \
            sed -i "/^[[:space:]]*insmod[[:space:]]\\+$mod\\([[:space:]]\\|$\\)/s/^\\([[:space:]]*\\)/\\1# /" "$GRUB_CFG"
    done < <(sed -n 's/^[[:space:]]*insmod[[:space:]]\+\([A-Za-z0-9_+-]\+\).*/\1/p' "$GRUB_CFG" | sort -u)
}

grub_regen() {
    grub_ensure_efi_video_backend
    local rc=0
    if command -v update-grub >/dev/null 2>&1; then
        update-grub || rc=1
    else
        grub-mkconfig -o "$GRUB_CFG" || rc=1
    fi
    grub_prune_missing_insmods
    return $rc
}

# Repair a grub.cfg that references modules not present on disk. Silent no-op
# when everything is already fine; pass "manual" for user-facing output.
run_grub_boot_fix() {
    local manual="${1:-}"
    [[ "$manual" == "manual" ]] && print_step "GRUB" "GRUB missing-module boot fix"

    local moddir
    moddir=$(grub_mod_dir) || {
        [[ "$manual" == "manual" ]] && print_info "No GRUB module directory under /boot/grub — nothing to do."
        return 0
    }

    local dirty=0 mod
    if [[ -f "$GRUB_CFG" ]]; then
        while read -r mod; do
            [[ -n "$mod" && ! -f "$moddir/$mod.mod" ]] && { dirty=1; break; }
        done < <(sed -n 's/^[[:space:]]*insmod[[:space:]]\+\([A-Za-z0-9_+-]\+\).*/\1/p' "$GRUB_CFG" | sort -u)
    fi

    local var_needed=0
    if [[ "$moddir" == *-efi && -f "$moddir/efi_gop.mod" ]] && \
       ! grep -qE '^GRUB_VIDEO_BACKEND="?efi_gop"?[[:space:]]*$' "$GRUB_DEFAULT" 2>/dev/null; then
        var_needed=1
    fi

    if (( !dirty && !var_needed )); then
        [[ "$manual" == "manual" ]] && print_success "grub.cfg is clean and GRUB_VIDEO_BACKEND=efi_gop is already set."
        return 0
    fi

    if (( dirty )); then
        print_info "grub.cfg loads modules missing from $moddir — regenerating with efi_gop only..."
        if steamos_writable 'grub_regen'; then
            print_success "GRUB config repaired — boot will no longer pause at 'Press any key to continue'."
        else
            steamos_writable 'grub_prune_missing_insmods' || true
            print_warning "GRUB regeneration failed. Manually: add GRUB_VIDEO_BACKEND=efi_gop to $GRUB_DEFAULT, run sudo update-grub."
        fi
    else
        steamos_writable 'grub_ensure_efi_video_backend' || true
        print_info "Set GRUB_VIDEO_BACKEND=efi_gop so future GRUB regenerations skip efi_uga."
    fi
}

mitigations_currently_off() {
    [[ -f "$GRUB_DEFAULT" ]] && grep -E 'GRUB_CMDLINE_LINUX_DEFAULT=.*mitigations=off' "$GRUB_DEFAULT" >/dev/null 2>&1
}

run_disable_mitigations() {
    local auto="${1:-}"
    print_step "T-1" "Disable CPU Mitigations"

    if mitigations_currently_off; then
        print_info "CPU mitigations are already disabled."
        return 0
    fi

    if [[ "$auto" != "auto" ]] && ! confirm "This will add 'mitigations=off' to the GRUB kernel command line and regenerate the bootloader. A reboot is required. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    if [[ ! -f "$GRUB_DEFAULT" ]]; then
        print_error "$GRUB_DEFAULT not found."
        return 1
    fi

    if ! command -v update-grub >/dev/null 2>&1; then
        print_error "update-grub not found. Cannot regenerate GRUB config."
        return 1
    fi

    steamos_writable "
        cp \"$GRUB_DEFAULT\" \"$GRUB_DEFAULT.bak\"
        if grep -E 'GRUB_CMDLINE_LINUX_DEFAULT=' \"$GRUB_DEFAULT\" | grep -q 'mitigations=off'; then
            :
        else
            sed -i 's/GRUB_CMDLINE_LINUX_DEFAULT=\"\\([^\"]*\\)\"/GRUB_CMDLINE_LINUX_DEFAULT=\"\\1 mitigations=off\"/' \"$GRUB_DEFAULT\"
        fi
        grub_regen
    " || {
        print_error "Failed to disable CPU mitigations."
        return 1
    }

    print_success "CPU mitigations disabled. Reboot to apply."
    print_info "Backup saved at $GRUB_DEFAULT.bak"
}

run_revert_mitigations() {
    local auto="${1:-}"
    print_step "T-2" "Re-enable CPU Mitigations"

    if ! mitigations_currently_off; then
        print_info "CPU mitigations are already enabled."
        return 0
    fi

    if [[ "$auto" != "auto" ]] && ! confirm "This will remove 'mitigations=off' from the GRUB kernel command line and regenerate the bootloader. A reboot is required. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    if [[ ! -f "$GRUB_DEFAULT" ]]; then
        print_error "$GRUB_DEFAULT not found."
        return 1
    fi

    if ! command -v update-grub >/dev/null 2>&1; then
        print_error "update-grub not found. Cannot regenerate GRUB config."
        return 1
    fi

    steamos_writable "
        cp \"$GRUB_DEFAULT\" \"$GRUB_DEFAULT.bak\"
        sed -i 's/ mitigations=off//g; s/mitigations=off //g; s/mitigations=off//g' \"$GRUB_DEFAULT\"
        grub_regen
    " || {
        print_error "Failed to re-enable CPU mitigations."
        return 1
    }

    print_success "CPU mitigations re-enabled. Reboot to apply."
    print_info "Backup saved at $GRUB_DEFAULT.bak"
}

# ==============================================================================
# SWAP & ZRAM/ZSWAP
# ==============================================================================
# Adapted from redbeard1083/bc250-toolkit's "Enable Swap" / "ZRAM -> ZSWAP"
# steps. That toolkit targets CachyOS+Limine with a dedicated Btrfs
# /var/swap subvolume; SteamOS already ships its own swapfile mechanism
# (swapfile.service + home-swapfile.swap, 1024M at /home/swapfile on ext4)
# and zram via zram-generator, so this reuses those instead of creating a
# parallel setup: we resize SteamOS's own swapfile in place, and gate ZRAM
# off / ZSWAP on via the systemd.zram=/zswap.* kernel command-line options
# (GRUB) exactly like the upstream repo, since zram-generator itself
# honors systemd.zram=0 to suppress the zram0 device regardless of its
# config file.

SWAPFILE_PATH="/home/swapfile"
SWAPFILE_STOCK_SIZE_MB=1024   # SteamOS's own swapfile.service default
SWAPPINESS_CONF="/etc/sysctl.d/99-bc250-swappiness.conf"
MKINITCPIO_CONF="/etc/mkinitcpio.conf"
ZSWAP_TMPFILES_CONF="/etc/tmpfiles.d/bc250-zswap.conf"

swapfile_size_mb() {
    [[ -f "$SWAPFILE_PATH" ]] || { echo 0; return; }
    echo $(( $(stat -c %s "$SWAPFILE_PATH") / 1024 / 1024 ))
}

zswap_currently_on() {
    # GRUB cmdline is the persistent config, but some SteamOS kernels do not
    # honor zswap.enabled=1 at boot and leave the runtime parameter at N.
    # Treat ZSWAP as ON only when it is configured in GRUB AND enabled now.
    [[ -f "$GRUB_DEFAULT" ]] && grep -E 'GRUB_CMDLINE_LINUX_DEFAULT=.*zswap\.enabled=' "$GRUB_DEFAULT" >/dev/null 2>&1 || return 1
    [[ -r /sys/module/zswap/parameters/enabled ]] || return 1
    grep -qx 'Y' /sys/module/zswap/parameters/enabled 2>/dev/null
}

zswap_enable_runtime() {
    if [[ -w /sys/module/zswap/parameters/enabled ]]; then
        if ! grep -qx 'Y' /sys/module/zswap/parameters/enabled 2>/dev/null; then
            echo Y > /sys/module/zswap/parameters/enabled
            print_info "ZSWAP enabled at runtime immediately."
        fi
    fi
}

zram_currently_disabled() {
    [[ -f "$GRUB_DEFAULT" ]] && grep -E 'GRUB_CMDLINE_LINUX_DEFAULT=.*systemd\.zram=0' "$GRUB_DEFAULT" >/dev/null 2>&1
}

run_configure_swap() {
    local auto="${1:-}"
    print_step "SW-1" "Configure Swap"
    echo -e "  ${DIM}Resizes SteamOS's own swapfile ($SWAPFILE_PATH) and sets vm.swappiness.${RESET}"
    echo ""

    local swap_size swappiness
    if [[ "$auto" == "auto" ]]; then
        swap_size="32"
        swappiness="120"
        print_info "Install All: using defaults (32G, swappiness=120). Use 'Configure Swap' from the menu to customize."
    else
        read -rp "$(echo -e "  ${BOLD}${WHITE}Swap size in GB (default: 32):${RESET} ")" swap_size_input
        if [[ -z "$swap_size_input" ]]; then
            swap_size="32"
        elif [[ "$swap_size_input" =~ ^[0-9]+$ ]] && (( swap_size_input > 0 )); then
            swap_size="$swap_size_input"
        else
            print_error "Invalid size '$swap_size_input' — must be a positive integer. Using default 32G."
            swap_size="32"
        fi

        read -rp "$(echo -e "  ${BOLD}${WHITE}Swappiness value (default: 120):${RESET} ")" swappiness_input
        if [[ -z "$swappiness_input" ]]; then
            swappiness="120"
        elif [[ "$swappiness_input" =~ ^[0-9]+$ ]]; then
            swappiness="$swappiness_input"
        else
            print_error "Invalid swappiness '$swappiness_input' — must be a number. Using default 120."
            swappiness="120"
        fi
    fi

    local free_home_gb
    free_home_gb=$(df --output=avail -BG "$(dirname "$SWAPFILE_PATH")" | tail -1 | tr -dc '0-9')
    if [[ "$auto" != "auto" ]] && ! confirm "This will replace $SWAPFILE_PATH with a ${swap_size}G swapfile and set vm.swappiness=${swappiness} (${free_home_gb}G free on $(dirname "$SWAPFILE_PATH")). Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    print_info "Disabling and removing existing swapfile..."
    swapoff "$SWAPFILE_PATH" 2>/dev/null || true
    rm -f "$SWAPFILE_PATH"

    print_info "Creating ${swap_size}G swapfile at $SWAPFILE_PATH..."
    if findmnt -no FSTYPE "$(dirname "$SWAPFILE_PATH")" 2>/dev/null | grep -q btrfs; then
        btrfs filesystem mkswapfile --size "${swap_size}G" "$SWAPFILE_PATH" || {
            fail_with_log "Failed to create Btrfs swapfile." "Configure Swap — mkswapfile"
            return 1
        }
    else
        fallocate -l "${swap_size}G" "$SWAPFILE_PATH" 2>/dev/null || dd if=/dev/zero of="$SWAPFILE_PATH" bs=1M count=$(( swap_size * 1024 )) status=none
        chmod 600 "$SWAPFILE_PATH"
        mkswap "$SWAPFILE_PATH" || {
            fail_with_log "Failed to format swapfile." "Configure Swap — mkswap"
            return 1
        }
    fi

    print_info "Enabling swapfile..."
    swapon "$SWAPFILE_PATH" || {
        fail_with_log "Failed to enable swap." "Configure Swap — swapon"
        return 1
    }

    print_info "Setting swappiness to ${swappiness}..."
    echo "vm.swappiness = ${swappiness}" > "$SWAPPINESS_CONF"
    sysctl -p "$SWAPPINESS_CONF" >/dev/null

    print_success "Swap configured! Current swap:"
    echo ""
    swapon --show | sed 's/^/    /'
}

run_revert_swap() {
    local auto="${1:-}"
    print_step "R-SW" "Revert Swap to SteamOS Default"

    if (( $(swapfile_size_mb) <= SWAPFILE_STOCK_SIZE_MB )) && [[ ! -f "$SWAPPINESS_CONF" ]]; then
        print_info "Swap already appears to be at SteamOS defaults — nothing to revert."
        return 0
    fi

    if [[ "$auto" != "auto" ]] && ! confirm "This will shrink $SWAPFILE_PATH back to the stock ${SWAPFILE_STOCK_SIZE_MB}M and remove the custom swappiness override. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    print_info "Disabling and removing current swapfile..."
    swapoff "$SWAPFILE_PATH" 2>/dev/null || true
    rm -f "$SWAPFILE_PATH"

    print_info "Recreating stock ${SWAPFILE_STOCK_SIZE_MB}M swapfile (matching swapfile.service)..."
    mkswap --file "$SWAPFILE_PATH" --size "${SWAPFILE_STOCK_SIZE_MB}M" || {
        fail_with_log "Failed to recreate stock swapfile." "Revert Swap — mkswap"
        return 1
    }
    swapon "$SWAPFILE_PATH" || true

    print_info "Removing swappiness override (default: 60)..."
    rm -f "$SWAPPINESS_CONF"
    sysctl vm.swappiness=60 >/dev/null 2>&1 || true

    print_success "Swap reverted to SteamOS default (${SWAPFILE_STOCK_SIZE_MB}M, swappiness=60)."
}

run_zram_zswap_toggle() {
    local auto="${1:-}"
    print_step "SW-2" "Disable ZRAM & Enable ZSWAP"

    if zram_currently_disabled && zswap_currently_on; then
        print_info "ZRAM is already disabled and ZSWAP is already enabled."
        return 0
    fi

    if [[ "$auto" != "auto" ]] && ! confirm "This will disable ZRAM, enable ZSWAP (lz4, 25% pool) via GRUB kernel parameters, add lz4 modules to the initramfs, and regenerate the bootloader. A reboot is required. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    if [[ ! -f "$GRUB_DEFAULT" ]]; then
        print_error "$GRUB_DEFAULT not found."
        return 1
    fi
    if ! command -v update-grub >/dev/null 2>&1; then
        print_error "update-grub not found. Cannot regenerate GRUB config."
        return 1
    fi

    steamos_writable "
        cp \"$GRUB_DEFAULT\" \"$GRUB_DEFAULT.bak\"
        if ! grep -E 'GRUB_CMDLINE_LINUX_DEFAULT=' \"$GRUB_DEFAULT\" | grep -q 'systemd.zram=0'; then
            sed -i 's/GRUB_CMDLINE_LINUX_DEFAULT=\"\\([^\"]*\\)\"/GRUB_CMDLINE_LINUX_DEFAULT=\"\\1 systemd.zram=0\"/' \"$GRUB_DEFAULT\"
        fi
        if ! grep -E 'GRUB_CMDLINE_LINUX_DEFAULT=' \"$GRUB_DEFAULT\" | grep -q 'zswap.enabled=1'; then
            sed -i 's/GRUB_CMDLINE_LINUX_DEFAULT=\"\\([^\"]*\\)\"/GRUB_CMDLINE_LINUX_DEFAULT=\"\\1 zswap.enabled=1 zswap.max_pool_percent=25 zswap.compressor=lz4\"/' \"$GRUB_DEFAULT\"
        fi
        if ! grep -q 'lz4' \"$MKINITCPIO_CONF\" 2>/dev/null; then
            sed -i 's/^MODULES=(\\(.*\\))/MODULES=(\\1 lz4 lz4_compress)/' \"$MKINITCPIO_CONF\"
            mkinitcpio -P
        fi
        printf '%s\n' 'w /sys/module/zswap/parameters/enabled - - - - Y' > \"$ZSWAP_TMPFILES_CONF\"
        systemd-tmpfiles --create \"$ZSWAP_TMPFILES_CONF\"
        grub_regen
    " || {
        fail_with_log "Failed to disable ZRAM / enable ZSWAP." "ZRAM->ZSWAP — grub/mkinitcpio"
        return 1
    }

    # Some SteamOS kernels do not enable the runtime toggle from GRUB alone.
    # Force it on now so the user does not need another reboot.
    zswap_enable_runtime

    print_success "ZRAM disabled and ZSWAP enabled."
    print_info "Verify with: sudo cat /sys/module/zswap/parameters/enabled"
    print_info "Backup saved at $GRUB_DEFAULT.bak"
}

run_revert_zram_zswap() {
    local auto="${1:-}"
    print_step "R-SW2" "Revert ZRAM/ZSWAP to SteamOS Default"

    if ! zram_currently_disabled && ! zswap_currently_on; then
        print_info "ZRAM/ZSWAP already at SteamOS defaults — nothing to revert."
        return 0
    fi

    if [[ "$auto" != "auto" ]] && ! confirm "This will remove systemd.zram=0 / zswap.* from GRUB, remove lz4 modules from the initramfs, and regenerate the bootloader. A reboot is required. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    if [[ ! -f "$GRUB_DEFAULT" ]]; then
        print_error "$GRUB_DEFAULT not found."
        return 1
    fi
    if ! command -v update-grub >/dev/null 2>&1; then
        print_error "update-grub not found. Cannot regenerate GRUB config."
        return 1
    fi

    steamos_writable "
        cp \"$GRUB_DEFAULT\" \"$GRUB_DEFAULT.bak\"
        sed -i 's/ systemd\\.zram=0//g; s/systemd\\.zram=0 //g; s/systemd\\.zram=0//g' \"$GRUB_DEFAULT\"
        sed -i 's/ zswap\\.enabled=1 zswap\\.max_pool_percent=25 zswap\\.compressor=lz4//g' \"$GRUB_DEFAULT\"
        sed -i 's/ zswap\\.[a-z_]*=[a-zA-Z0-9]*//g' \"$GRUB_DEFAULT\"
        sed -i 's/ lz4_compress//g; s/ lz4\\b//g' \"$MKINITCPIO_CONF\" 2>/dev/null || true
        mkinitcpio -P 2>/dev/null || true
        rm -f \"$ZSWAP_TMPFILES_CONF\"
        grub_regen
    " || {
        fail_with_log "Failed to revert ZRAM/ZSWAP." "Revert ZRAM/ZSWAP — grub/mkinitcpio"
        return 1
    }

    print_success "ZRAM/ZSWAP reverted to SteamOS default. Reboot to apply."
    print_info "Backup saved at $GRUB_DEFAULT.bak"
}

# ==============================================================================
# SENSORS & FAN CONTROL (Nuvoton NCT6686D SuperIO)
# ==============================================================================

SENSORS_MODPROBE_CONF="/etc/modprobe.d/sensors.conf"
SENSORS_MODULES_LOAD_CONF="/etc/modules-load.d/99-sensors.conf"
NCT6687D_DIR="$EXTERNAL_DIR/nct6687d"
BC250_VRM_DIR="$EXTERNAL_DIR/bc250-vrm"
VRM_MODULES_LOAD_CONF="/etc/modules-load.d/bc250-vrm.conf"

sensors_driver_loaded() {
    [[ -d /sys/module/nct6683 || -d /sys/module/nct6687 ]]
}

sensors_active_driver() {
    if [[ -d /sys/module/nct6687 ]]; then
        echo "nct6687"
    elif [[ -d /sys/module/nct6683 ]]; then
        echo "nct6683"
    else
        echo "none"
    fi
}

detect_kernel_headers_package() {
    local kernel_pkg
    kernel_pkg=$(pacman -Qoq "/usr/lib/modules/$(uname -r)" 2>/dev/null | head -1) || true
    [[ -z "$kernel_pkg" ]] && return 1
    echo "${kernel_pkg}-headers"
}

install_sensors_readonly() {
    print_step "SENS" "Installing NCT6683 Read-Only Sensors Driver"

    print_info "Loading nct6683 module..."
    if ! modprobe nct6683 force=true; then
        fail_with_log "Failed to load nct6683 module." "Sensors Install — modprobe nct6683"
        return 1
    fi

    local was_steamos=0
    if is_steamos; then
        was_steamos=1
        print_info "SteamOS detected: disabling read-only mode..."
        if ! steamos-readonly disable; then
            fail_with_log "Failed to disable SteamOS read-only mode." "Sensors Install — readonly disable"
            return 1
        fi
    fi

    echo "options nct6683 force=true" > "$SENSORS_MODPROBE_CONF"
    echo "nct6683" > "$SENSORS_MODULES_LOAD_CONF"

    if (( was_steamos )); then
        print_info "Re-enabling SteamOS read-only mode..."
        steamos-readonly enable || true
    fi

    print_success "NCT6683 read-only sensors driver installed!"
    print_info "Sensors report as ${CYAN}nct6686-isa-0a20${RESET} (temperatures, voltages, fan speeds — no PWM control)."
}

install_sensors_pwm() {
    print_step "PWM" "Installing NCT6687 Full PWM Fan Control Driver"

    require_kernel_version || return 1

    local headers_pkg
    if ! headers_pkg="$(detect_kernel_headers_package)"; then
        fail_with_log "Could not determine the running kernel package for header lookup." "PWM Sensors Install — kernel detection"
        return 1
    fi
    print_info "Detected kernel headers package: $headers_pkg"

    ensure_build_deps || return 1
    steamos_writable "pacman -Syu --noconfirm '$headers_pkg'" || {
        fail_with_log "Failed to install kernel headers ($headers_pkg). A matching headers package may not exist yet for this kernel." "PWM Sensors Install — headers"
        return 1
    }

    if [[ ! -d "/usr/lib/modules/$(uname -r)/build" ]]; then
        fail_with_log "Kernel build directory not found after installing headers." "PWM Sensors Install — build dir missing"
        return 1
    fi

    if [[ ! -d "$NCT6687D_DIR" ]]; then
        fail_with_log "Vendored nct6687d not found at $NCT6687D_DIR." "PWM Sensors Install — missing vendored repo"
        return 1
    fi

    print_info "Using vendored nct6687d driver..."
    print_info "Building kernel module..."
    if ! make -C "$NCT6687D_DIR"; then
        fail_with_log "Failed to build nct6687 module." "PWM Sensors Install — make"
        return 1
    fi

    local was_steamos=0
    if is_steamos; then
        was_steamos=1
        print_info "SteamOS detected: disabling read-only mode..."
        if ! steamos-readonly disable; then
            fail_with_log "Failed to disable SteamOS read-only mode." "PWM Sensors Install — readonly disable"
            return 1
        fi
    fi

    print_info "Installing kernel module..."
    local install_rc=0
    make -C "$NCT6687D_DIR" install || install_rc=1

    if [[ $install_rc -eq 0 ]]; then
        print_info "Blacklisting nct6683 and enabling nct6687 autoload..."
        {
            echo "blacklist nct6683"
            echo "options nct6687 force=true"
        } > "$SENSORS_MODPROBE_CONF"
        echo "nct6687" > "$SENSORS_MODULES_LOAD_CONF"
    fi

    if (( was_steamos )); then
        print_info "Re-enabling SteamOS read-only mode..."
        steamos-readonly enable || true
    fi

    if [[ $install_rc -ne 0 ]]; then
        fail_with_log "Failed to install nct6687 module." "PWM Sensors Install — make install"
        return 1
    fi

    print_info "Unloading nct6683 (if loaded) and loading nct6687..."
    modprobe -r nct6683 2>/dev/null || true
    if ! modprobe nct6687 force=true; then
        fail_with_log "Module built and installed, but failed to load. A reboot may be required." "PWM Sensors Install — modprobe nct6687"
        return 1
    fi

    print_success "NCT6687 PWM fan control driver installed and loaded!"
    print_info "Sensors report as ${CYAN}nct6686-isa-0a20${RESET}. Run 'sensors' to view readings."
    print_info "PWM control: /sys/class/hwmon/*/pwmN and pwmN_enable (writable)."
    print_info "${YELLOW}Note:${RESET} this module is rebuilt against the current kernel; a kernel update may require reinstalling it."
}

run_revert_sensors() {
    print_step "R-S" "Revert Sensors Driver"

    if ! sensors_driver_loaded && [[ ! -f "$SENSORS_MODPROBE_CONF" && ! -f "$SENSORS_MODULES_LOAD_CONF" ]]; then
        print_info "No sensor driver configuration found — nothing to revert."
        return 0
    fi

    if ! confirm "This will unload nct6683/nct6687 and remove sensor autoload config. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    modprobe -r nct6687 2>/dev/null || true
    modprobe -r nct6683 2>/dev/null || true

    local was_steamos=0
    if is_steamos; then
        was_steamos=1
        steamos-readonly disable || true
    fi

    rm -f "$SENSORS_MODPROBE_CONF" "$SENSORS_MODULES_LOAD_CONF"
    local installed_ko="/usr/lib/modules/$(uname -r)/kernel/drivers/hwmon/nct6687.ko"
    if [[ -f "$installed_ko" ]]; then
        rm -f "$installed_ko"
        depmod
    fi

    if (( was_steamos )); then
        steamos-readonly enable || true
    fi

    print_success "Sensor driver configuration removed."
}

# Check if NCT6686/87 SuperIO hardware is present
nct6686_hardware_present() {
    # If a sensor driver is already loaded, hardware is present
    if sensors_driver_loaded; then
        return 0
    fi

    # Check via sysfs or ACPI
    if [[ -d /sys/devices/platform/nct6686.isa || -d /sys/devices/platform/nct6687.isa ]]; then
        return 0
    fi

    # Check ACPI for Nuvoton NCT6686/87
    if [[ -f /sys/devices/LNXSYSTM:00/LNXSYBUS:00/PNP0A08:00/device:00/PNP0C09:00/VPC2000:00/hwmon/hwmon*/name ]]; then
        if grep -q "nct6686\|nct6687" /sys/devices/LNXSYSTM:00/LNXSYBUS:00/PNP0A08:00/device:00/PNP0C09:00/VPC2000:00/hwmon/hwmon*/name 2>/dev/null; then
            return 0
        fi
    fi

    # Try probing the in-tree nct6683 module — if it loads, the hardware is there
    if modprobe nct6683 force=true 2>/dev/null; then
        modprobe -r nct6683 2>/dev/null || true
        return 0
    fi

    # Check dmesg for Nuvoton SuperIO detection
    if dmesg 2>/dev/null | grep -qi "nct668[67]"; then
        return 0
    fi

    return 1  # Hardware not found
}

# Ensure NCT6687 PWM sensor driver is installed if hardware is present
ensure_sensors_pwm_installed() {
    if ! nct6686_hardware_present; then
        print_info "NCT6686/87 SuperIO hardware not detected - skipping PWM sensor driver installation"
        return 0  # Hardware not present, nothing to do
    fi

    if sensors_driver_loaded && [[ "$(sensors_active_driver)" == "nct6687" ]]; then
        print_info "NCT6687 PWM sensor driver already loaded - skipping installation"
        return 0  # Already installed and active
    fi

    print_info "NCT6686/87 SuperIO hardware detected - ensuring PWM sensor driver is installed..."
    install_sensors_pwm
    return $?
}

# Ensure CoolerControl is installed if sensor readings are available
ensure_coolercontrol_installed() {
    # Check if we can read sensors (basic functionality)
    if ! sensors_driver_loaded; then
        print_info "No sensor driver loaded - skipping CoolerControl installation"
        return 0  # No sensor driver loaded, nothing to do
    fi

    # Check if CoolerControl is already installed
    if coolercontrol_installed; then
        print_info "CoolerControl already installed - skipping installation"
        return 0  # Already installed
    fi

    print_info "Sensor readings available - ensuring CoolerControl is installed for fan curve control..."
    install_coolercontrol
    return $?
}

# Validate that CPU core unlock was successful (checks for 8c/16t)
validate_core_unlock() {
    local core_count thread_count
    core_count=$(nproc 2>/dev/null || echo "0")
    thread_count=$(nproc --all 2>/dev/null || echo "0")

    # If we have more than 12 threads, assume core unlock worked (6c/12t stock -> 8c/16t unlocked)
    # This is a heuristic - actual threshold may vary but 12 is a safe minimum for unlocked state
    if (( thread_count > 12 )); then
        print_info "CPU core unlock validated: ${thread_count} threads detected (expected >12 for 8c/16t)"
        return 0
    else
        # Install All runs this right after applying the unlock — the extra
        # cores only appear after the reboot, so this is informational.
        print_warning "CPU core unlock: ${thread_count} threads now — the extra cores appear after the REBOOT at the end of Install All."
        print_info "If still 12 threads after rebooting, do a full power-off (cold boot) once."
        return 0
    fi
}

bc250_vrm_installed() {
    lsmod 2>/dev/null | grep -q '^bc250_vrm' || [[ -f "$VRM_MODULES_LOAD_CONF" ]]
}

install_bc250_vrm() {
    print_step "VRM" "Installing BC-250 VRM Telemetry Driver"

    if bc250_vrm_installed; then
        print_info "bc250_vrm already installed."
        return 0
    fi

    print_info "bc250_vrm reads CPU/GPU rail voltage, current, temp and power"
    print_info "through the NCT6687 SMBus master (no wiring mod). It shares the"
    print_info "chip with the nct6687 sensor driver — report any odd readings."

    require_kernel_version || return 1
    local headers_pkg
    if ! headers_pkg="$(detect_kernel_headers_package)"; then
        fail_with_log "Could not determine the running kernel package for header lookup." "VRM Install — kernel detection"
        return 1
    fi
    ensure_build_deps || return 1
    steamos_writable "pacman -Syu --noconfirm '$headers_pkg'" || {
        fail_with_log "Failed to install kernel headers ($headers_pkg)." "VRM Install — headers"
        return 1
    }
    [[ -d "/usr/lib/modules/$(uname -r)/build" ]] || {
        fail_with_log "Kernel build directory not found after installing headers." "VRM Install — build dir missing"
        return 1
    }
    [[ -d "$BC250_VRM_DIR" ]] || {
        fail_with_log "Vendored bc250-vrm not found at $BC250_VRM_DIR." "VRM Install — missing vendored repo"
        return 1
    }

    print_info "Building bc250_vrm module..."
    if ! make -C "/usr/lib/modules/$(uname -r)/build" M="$BC250_VRM_DIR" modules; then
        fail_with_log "Failed to build bc250_vrm module." "VRM Install — make"
        return 1
    fi

    steamos_writable "install -D -m 644 '$BC250_VRM_DIR/bc250_vrm.ko' '/usr/lib/modules/$(uname -r)/updates/bc250_vrm.ko' && depmod && echo bc250_vrm > '$VRM_MODULES_LOAD_CONF'" || {
        fail_with_log "Failed to install bc250_vrm module." "VRM Install — install"
        return 1
    }

    if ! modprobe bc250_vrm; then
        fail_with_log "Module installed but failed to load. A reboot may be required." "VRM Install — modprobe"
        return 1
    fi
    print_success "bc250_vrm installed — run 'sensors' for CPU/GPU rail V/I/temp/power."
}

run_revert_vrm() {
    print_step "R-VRM" "Revert BC-250 VRM Telemetry Driver"
    if ! bc250_vrm_installed && [[ ! -f "$VRM_MODULES_LOAD_CONF" ]]; then
        print_info "bc250_vrm not installed — nothing to revert."
        return 0
    fi
    if ! confirm "This will unload bc250_vrm and remove its autoload config. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi
    modprobe -r bc250_vrm 2>/dev/null || true
    steamos_writable "rm -f '$VRM_MODULES_LOAD_CONF' '/usr/lib/modules/$(uname -r)/updates/bc250_vrm.ko' && depmod"
    print_success "bc250_vrm removed."
}

run_sensors_menu() {
    while true; do
        print_banner
        print_section "Sensors & Fan Control"
        echo -e "  ${DIM}Nuvoton NCT6686D SuperIO — active driver: $(sensors_active_driver)${RESET}"
        echo ""
        print_item "1" "Read-Only Sensors (nct6683)"    "Monitoring only — temps, voltages, fan RPM"
        print_item "2" "Full PWM Fan Control (nct6687)" "Recommended — builds module, adds writable PWM control"
        print_item "3" "Revert / Remove Sensor Driver"  "Unload driver and remove autoload config"
        print_item "4" "VRM Telemetry (bc250_vrm)"      "CPU/GPU rail V/I/temp/power via NCT6687 SMBus"
        print_item "5" "Revert VRM Driver"              "Unload bc250_vrm and remove autoload config"
        print_item "0" "Back" ""
        echo ""
        echo -e "  ${BOLD}${CYAN}═════════════════════════════════════════════════════════════════════${RESET}"
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" sens_choice

        case "$sens_choice" in
            1) install_sensors_readonly; press_enter ;;
            2) install_sensors_pwm;      press_enter ;;
            3) run_revert_sensors;       press_enter ;;
            4) install_bc250_vrm;        press_enter ;;
            5) run_revert_vrm;           press_enter ;;
            0) return 0 ;;
            *)
                print_error "Invalid selection: '$sens_choice'"
                sleep 1
                ;;
        esac
    done
}

# ==============================================================================
# COOLERCONTROL
# ==============================================================================

COOLERCONTROL_VER="5.1.1"
COOLERCONTROL_BASE="https://gitlab.com/api/v4/projects/30707566/packages/generic/coolercontrol/${COOLERCONTROL_VER}"
# sha256 pinned — upstream's generic registry publishes no checksum sidecars.
COOLERCONTROL_DAEMON_SHA256="c4845f9c6f1d975c50c18a62bcddeeb1e765d4dd07376fb60e938dd6b23df86f"
COOLERCONTROL_GUI_SHA256="3bbbc3d0569951726754333b8cc0a586f3ca761f05715a94f8b3f36abbc201c3"

coolercontrol_installed() {
    pacman -Qq coolercontrold-bin &>/dev/null || pacman -Qq coolercontrold &>/dev/null || \
        [[ -x /usr/bin/coolercontrold ]] || \
        systemctl list-unit-files coolercontrold.service &>/dev/null
}

coolercontrol_gui_installed() {
    pacman -Qq coolercontrol-bin &>/dev/null || pacman -Qq coolercontrol &>/dev/null || \
        [[ -x /usr/bin/coolercontrol ]]
}

# Official upstream binaries from GitLab releases — the AUR -bin packages were
# removed (issues #53/#55), and the surviving -git PKGBUILDs need a full Rust +
# Node build that segfaults on some SteamOS installs. The raw x86_64 daemon +
# desktop binaries are glibc-linked and run on SteamOS directly.
coolercontrol_install_official() {
    local want_gui="${1:-0}"

    print_info "Downloading coolercontrold ${COOLERCONTROL_VER} (official GitLab release)..."
    local tmp; tmp=$(mktemp)
    curl -fSL --progress-bar -o "$tmp" \
        "${COOLERCONTROL_BASE}/coolercontrold_${COOLERCONTROL_VER}" || {
        rm -f "$tmp"
        fail_with_log "Failed to download coolercontrold binary." "CoolerControl Install — download"
        return 1
    }
    echo "${COOLERCONTROL_DAEMON_SHA256}  $tmp" | sha256sum -c - &>/dev/null || {
        rm -f "$tmp"
        fail_with_log "coolercontrold checksum mismatch — refusing to install." "CoolerControl Install — checksum"
        return 1
    }
    install -m 755 "$tmp" /usr/bin/coolercontrold
    rm -f "$tmp"
    /usr/bin/coolercontrold --version &>/dev/null || {
        rm -f /usr/bin/coolercontrold
        fail_with_log "Downloaded coolercontrold does not run on this system." "CoolerControl Install — binary check"
        return 1
    }

    mkdir -p /etc/coolercontrol /var/lib/coolercontrol
    cat > /etc/systemd/system/coolercontrold.service <<'EOF'
[Unit]
Description=CoolerControl Daemon
After=network.target lm-sensors.service lm_sensors.service
StartLimitIntervalSec=60
StartLimitBurst=10

[Service]
Type=notify
Environment="CC_LOG=INFO"
ExecStart=/usr/bin/coolercontrold
Restart=always
RestartSec=1
TimeoutStopSec=10
TimeoutStartSec=300
WatchdogSec=30

[Install]
WantedBy=multi-user.target
EOF

    if [[ "$want_gui" == 1 ]]; then
        print_info "Downloading CoolerControl desktop GUI ${COOLERCONTROL_VER}..."
        if curl -fSL --progress-bar -o "$tmp" \
               "${COOLERCONTROL_BASE}/coolercontrol_${COOLERCONTROL_VER}" && \
           echo "${COOLERCONTROL_GUI_SHA256}  $tmp" | sha256sum -c - &>/dev/null; then
            install -m 755 "$tmp" /usr/bin/coolercontrol
            rm -f "$tmp"
            runuser -u "$REAL_USER" -- mkdir -p "${REAL_HOME}/.local/share/applications" 2>/dev/null || \
                mkdir -p "${REAL_HOME}/.local/share/applications"
            cat > "${REAL_HOME}/.local/share/applications/coolercontrol.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=CoolerControl
Exec=/usr/bin/coolercontrol
Icon=utilities-system-monitor
Terminal=false
Categories=System;Utility;
EOF
            chown "$REAL_USER:$REAL_USER" "${REAL_HOME}/.local/share/applications/coolercontrol.desktop" 2>/dev/null || true
        else
            print_error "GUI download failed — daemon still works via the web UI."
        fi
    fi
    systemctl daemon-reload
}

install_coolercontrol() {
    print_step "CC" "Installing CoolerControl (fan & sensor control daemon)"

    if coolercontrol_installed; then
        if ! confirm "CoolerControl daemon is already installed. Reinstall it?"; then
            print_info "Keeping existing installation — ensuring service is enabled..."
            systemctl enable --now coolercontrold.service || {
                fail_with_log "Failed to enable coolercontrold service." "CoolerControl Setup — enable service"
                return 1
            }
            print_success "CoolerControl service is enabled and running!"
            print_info "Web UI: ${CYAN}https://localhost:11987${RESET}"
            return 0
        fi
        systemctl stop coolercontrold.service 2>/dev/null || true
        systemctl disable coolercontrold.service 2>/dev/null || true
        # Remove any AUR package that owns these paths — the -bin packages were
        # deleted from the AUR, and a source-built -git/plain package would leave
        # pacman-owned files that our raw binaries would diverge from.
        for pkg in coolercontrol-bin coolercontrold-bin coolercontrol coolercontrold \
                   coolercontrol-git coolercontrold-git; do
            steamos_writable "aur_remove $pkg" || true
        done
    fi

    local want_gui=0
    confirm "Also install the desktop GUI (~0.6 MB binary + menu entry)?" && want_gui=1

    steamos_writable "coolercontrol_install_official $want_gui" || return 1

    print_info "Enabling and starting coolercontrold service..."
    systemctl enable --now coolercontrold.service || {
        fail_with_log "Failed to enable coolercontrold service." "CoolerControl Install — enable service"
        return 1
    }

    print_success "CoolerControl installed and running!"
    print_info "Web UI: ${CYAN}https://localhost:11987${RESET}"
    if coolercontrol_gui_installed; then
        print_info "Desktop GUI installed — launch 'CoolerControl' from your app menu."
    fi
    print_info "${YELLOW}Tip:${RESET} install the NCT6687 PWM driver (menu ${CYAN}F${RESET}) first for full fan-curve control."
}

run_revert_coolercontrol() {
    print_step "R-CC" "Revert CoolerControl"

    if ! coolercontrol_installed && ! coolercontrol_gui_installed; then
        print_info "CoolerControl does not appear to be installed — nothing to revert."
        return 0
    fi

    if ! confirm "This will stop, disable, and remove CoolerControl. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    systemctl stop coolercontrold.service 2>/dev/null || true
    systemctl disable coolercontrold.service 2>/dev/null || true
    steamos_writable 'aur_remove coolercontrol-bin' || true
    steamos_writable 'aur_remove coolercontrol' || true
    steamos_writable 'aur_remove coolercontrold-bin' || true
    steamos_writable 'aur_remove coolercontrold' || true
    steamos_writable 'rm -f /usr/bin/coolercontrold /usr/bin/coolercontrol /etc/systemd/system/coolercontrold.service' || true
    rm -f "${REAL_HOME}/.local/share/applications/coolercontrol.desktop"
    systemctl daemon-reload 2>/dev/null || true

    print_success "CoolerControl removed successfully."
}

coolercontrol_status_label() {
    if systemctl is-active coolercontrold.service &>/dev/null; then
        echo "running"
    elif coolercontrol_installed; then
        echo "installed (not running)"
    else
        echo "not installed"
    fi
}

run_coolercontrol_menu() {
    while true; do
        print_banner
        print_section "CoolerControl"
        echo -e "  ${DIM}Fan curves & sensor dashboard — status: $(coolercontrol_status_label)${RESET}"
        echo ""
        print_item "1" "Install CoolerControl"   "Install coolercontrold (+ optional GUI) and enable service"
        print_item "2" "Revert CoolerControl"    "Stop, disable, and remove CoolerControl"
        print_item "0" "Back" ""
        echo ""
        echo -e "  ${BOLD}${CYAN}═════════════════════════════════════════════════════════════════════${RESET}"
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" cc_choice

        case "$cc_choice" in
            1) install_coolercontrol;      press_enter ;;
            2) run_revert_coolercontrol;   press_enter ;;
            0) return 0 ;;
            *)
                print_error "Invalid selection: '$cc_choice'"
                sleep 1
                ;;
        esac
    done
}

# ==============================================================================
# XBOX WIRELESS ADAPTER (xone driver)
# ==============================================================================

XONE_MODPROBE_CONF="/etc/modprobe.d/xone-blacklist.conf"

xone_installed() {
    pacman -Qq xone-dkms &>/dev/null
}

install_xbox_adapter() {
    print_step "XBOX" "Installing Xbox Wireless Adapter driver (xone)"

    require_kernel_version || return 1

    if xone_installed; then
        if ! confirm "xone-dkms is already installed. Reinstall it?"; then
            print_info "Keeping existing installation."
            return 0
        fi
    fi

    print_info "Installing dkms (required to build xone against your kernel)..."
    steamos_writable 'pacman -Syu --noconfirm dkms' || {
        fail_with_log "Failed to install dkms." "Xbox Adapter Install — dkms"
        return 1
    }

    ensure_build_deps || return 1

    local headers_pkg
    if ! headers_pkg="$(detect_kernel_headers_package)"; then
        fail_with_log "Could not determine the running kernel package for header lookup." "Xbox Adapter Install — kernel detection"
        return 1
    fi
    print_info "Detected kernel headers package: $headers_pkg"
    if ! pacman -Qq "$headers_pkg" &>/dev/null; then
        steamos_writable "pacman -Syu --noconfirm '$headers_pkg'" || {
            fail_with_log "Failed to install kernel headers ($headers_pkg). A matching headers package may not exist yet for this kernel." "Xbox Adapter Install — headers"
            return 1
        }
    else
        print_info "Kernel headers already installed."
    fi
    if [[ ! -d "/usr/lib/modules/$(uname -r)/build" ]]; then
        fail_with_log "Kernel build directory not found after installing headers." "Xbox Adapter Install — build dir missing"
        return 1
    fi

    print_info "Installing xone-dkms via AUR helper..."
    steamos_writable 'aur_install xone-dkms' || {
        fail_with_log "Failed to install xone-dkms." "Xbox Adapter Install — xone-dkms"
        return 1
    }

    print_info "Installing xone-dongle-firmware via AUR helper..."
    steamos_writable 'aur_install xone-dongle-firmware' || {
        fail_with_log "Failed to install xone-dongle-firmware." "Xbox Adapter Install — xone-dongle-firmware"
        return 1
    }

    print_info "Blacklisting conflicting drivers (xpad, mt76x2u)..."
    local was_steamos=0
    if is_steamos; then
        was_steamos=1
        steamos-readonly disable || true
    fi
    {
        echo "blacklist xpad"
        echo "blacklist mt76x2u"
    } > "$XONE_MODPROBE_CONF"
    if (( was_steamos )); then
        steamos-readonly enable || true
    fi

    print_info "Unloading conflicting drivers (if loaded) and loading xone..."
    modprobe -r mt76x2u 2>/dev/null || true
    modprobe -r xpad 2>/dev/null || true
    modprobe xone 2>/dev/null || true

    print_success "Xbox Wireless Adapter driver installed!"
    print_info "Unplug and replug the adapter if the controller doesn't pair right away."
}

run_revert_xbox_adapter() {
    print_step "R-XBOX" "Revert Xbox Wireless Adapter driver"

    if ! xone_installed; then
        print_info "xone-dkms does not appear to be installed — nothing to revert."
        return 0
    fi

    if ! confirm "This will remove xone-dkms, xone-dongle-firmware, and the driver blacklist. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    modprobe -r xone 2>/dev/null || true
    steamos_writable 'aur_remove xone-dongle-firmware' || true
    steamos_writable 'aur_remove xone-dkms' || true

    local was_steamos=0
    if is_steamos; then
        was_steamos=1
        steamos-readonly disable || true
    fi
    rm -f "$XONE_MODPROBE_CONF"
    if (( was_steamos )); then
        steamos-readonly enable || true
    fi

    print_success "Xbox Wireless Adapter driver removed."
}

xbox_adapter_status_label() {
    if lsmod | grep -q '^xone'; then
        echo "loaded"
    elif xone_installed; then
        echo "installed (not loaded)"
    else
        echo "not installed"
    fi
}

run_ds5_bridge_menu() {
    while true; do
        print_banner
        print_section "DS5 Bridge PS Button Fix"
        echo -e "  ${DIM}Patched hid-playstation.ko + Steam chord config for DualSense PS button${RESET}"
        echo ""
        print_item "1" "Install DS5 Bridge Fix"      "⚠  Patched hid-playstation.ko — exposes BTN_MODE for chord combos"
        print_item "2" "Revert DS5 Bridge Fix"       "Restore stock hid-playstation.ko"
        print_item "3" "Install DS5 Chord Config"    "Patch Steam VDF — PS+Cross=QAM, PS+Triangle=Steam overlay"
        print_item "4" "Revert DS5 Chord Config"     "Restore original Steam PS5 chord config"
        print_item "0" "Back" ""
        echo ""
        echo -e "  ${BOLD}${CYAN}═════════════════════════════════════════════════════════════════════${RESET}"
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" ds5_choice

        case "$ds5_choice" in
            1) install_ds5_bridge_fix;      press_enter ;;
            2) run_revert_ds5_bridge_fix;   press_enter ;;
            3) run_install_ds5_chord_vdf;   press_enter ;;
            4) run_revert_ds5_chord_vdf;    press_enter ;;
            0) return 0 ;;
            *)
                print_error "Invalid selection: '$ds5_choice'"
                sleep 1
                ;;
        esac
    done
}

run_xbox_adapter_menu() {
    while true; do
        print_banner
        print_section "Xbox Wireless Adapter"
        echo -e "  ${DIM}xone driver for Xbox One / Series X|S wireless adapter — status: $(xbox_adapter_status_label)${RESET}"
        echo ""
        print_item "1" "Install Xbox Adapter Driver"  "Install dkms + xone-dkms + firmware, blacklist xpad/mt76x2u"
        print_item "2" "Revert Xbox Adapter Driver"    "Remove xone driver and undo blacklist"
        print_item "0" "Back" ""
        echo ""
        echo -e "  ${BOLD}${CYAN}═════════════════════════════════════════════════════════════════════${RESET}"
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" xbox_choice

        case "$xbox_choice" in
            1) install_xbox_adapter;      press_enter ;;
            2) run_revert_xbox_adapter;   press_enter ;;
            0) return 0 ;;
            *)
                print_error "Invalid selection: '$xbox_choice'"
                sleep 1
                ;;
        esac
    done
}

# ==============================================================================
# COMMUNITY FIXES (keyboardspecialist/bc250-steamos)
# ==============================================================================

FIXES_REPO_URL="https://github.com/keyboardspecialist/bc250-steamos.git"
# Keep external scripts/repos under the toolkit tree so they are cached locally
# and executed without repeated runtime downloads.
FIXES_REPO_DIR="$EXTERNAL_DIR/bc250-steamos"

fixes_repo_sync() {
    if [[ ! -d "$FIXES_REPO_DIR" ]]; then
        fail_with_log "Vendored community fixes repo not found at $FIXES_REPO_DIR." "Community Fixes — missing vendored repo"
        return 1
    fi
    print_info "Using vendored community fixes repo..."
    chown -R "$REAL_USER":"$REAL_USER" "$FIXES_REPO_DIR" 2>/dev/null || true
}

# --- ACPI fix: CPU C-states/P-states (idle + cpufreq scaling) --------------
ACPI_FIX_DIR="/var/lib/bc250-acpi-fix"
ACPI_FIX_CPIO_MASTER="$ACPI_FIX_DIR/acpi_override.cpio"
ACPI_FIX_CPIO_BOOT="/boot/acpi_override.cpio"
# mendesrr's updated SSDT tables work with both 6c/12t (stock) and 8c/16t
# (CPU Core Unlock) BC-250 configurations, unlike the original
# bc250-collective tables which only cover 6c/12t. Same filenames, drop-in
# replacement — no other code here needed to change.
ACPI_FIX_RAW_BASE="https://raw.githubusercontent.com/mendesrr/bc250-acpi-fix-updated-8c/main"
ACPI_FIX_SOURCE_MARKER="$ACPI_FIX_DIR/.source"
ACPI_FIX_HEAL_UNIT="/etc/systemd/system/bc250-acpi-heal.service"
ACPI_FIX_CPUFREQ_UNIT="/etc/systemd/system/bc250-cpufreq.service"

acpi_fix_installed() {
    [[ -f "$ACPI_FIX_CPIO_BOOT" ]] || systemctl list-unit-files bc250-acpi-heal.service &>/dev/null
}

acpi_fix_source_current() {
    [[ -f "$ACPI_FIX_SOURCE_MARKER" ]] && [[ "$(cat "$ACPI_FIX_SOURCE_MARKER" 2>/dev/null)" == "$ACPI_FIX_RAW_BASE" ]]
}

install_acpi_fix() {
    local force="${1:-}"
    print_step "ACPI" "Installing ACPI Fix (CPU C-states/P-states, 6c/8c-compatible SSDT tables)"

    if acpi_fix_installed && acpi_fix_source_current; then
        if [[ "$force" == "force" ]]; then
            print_info "ACPI fix already installed and up to date (6c/8c-compatible SSDT tables)."
            return 0
        fi
        if ! confirm "ACPI fix is already installed and up to date. Reinstall it?"; then
            print_info "Keeping existing installation."
            return 0
        fi
    elif acpi_fix_installed; then
        print_info "Updating ACPI override to the 6c/8c-compatible SSDT tables (mendesrr/bc250-acpi-fix-updated-8c)..."
        rm -f "$ACPI_FIX_CPIO_MASTER"
    fi

    mkdir -p "$ACPI_FIX_DIR"
    if [[ ! -f "$ACPI_FIX_CPIO_MASTER" ]]; then
        local work
        work="$(mktemp -d /tmp/bc250-acpi-XXXXXX)"
        mkdir -p "$work/kernel/firmware/acpi"

        print_info "Fetching SSDT tables (mendesrr/bc250-acpi-fix-updated-8c)..."
        if ! run_with_retry "curl -fL -o \"$work/kernel/firmware/acpi/SSDT-CST.aml\" \"$ACPI_FIX_RAW_BASE/SSDT-CST.aml\"" "ACPI Fix SSDT-CST download" || \
           ! run_with_retry "curl -fL -o \"$work/kernel/firmware/acpi/SSDT-PST.aml\" \"$ACPI_FIX_RAW_BASE/SSDT-PST.aml\"" "ACPI Fix SSDT-PST download"; then
            fail_with_log "Failed to download SSDT tables." "ACPI Fix — download"
            rm -rf "$work"
            return 1
        fi
        cp "$work"/kernel/firmware/acpi/*.aml "$ACPI_FIX_DIR/"

        if ! command -v cpio >/dev/null 2>&1; then
            steamos_writable 'pacman -Sy --noconfirm cpio' || {
                fail_with_log "Failed to install cpio." "ACPI Fix — cpio package"
                rm -rf "$work"
                return 1
            }
        fi

        print_info "Building early-initrd ACPI override cpio..."
        if ! (cd "$work" && find kernel | cpio -o -H newc > "$ACPI_FIX_CPIO_MASTER"); then
            fail_with_log "Failed to build the ACPI override cpio." "ACPI Fix — cpio build"
            rm -rf "$work"
            return 1
        fi
        rm -rf "$work"
        echo "$ACPI_FIX_RAW_BASE" > "$ACPI_FIX_SOURCE_MARKER"
    fi

    local was_steamos=0
    if is_steamos; then
        was_steamos=1
        print_info "SteamOS detected: disabling read-only mode..."
        if ! steamos-readonly disable; then
            fail_with_log "Failed to disable SteamOS read-only mode." "ACPI Fix — readonly disable"
            return 1
        fi
    fi

    cp -f "$ACPI_FIX_CPIO_MASTER" "$ACPI_FIX_CPIO_BOOT"
    # A rebuilt master lacks BC-250 Sleep's S3 table: its tool adds it to boot + master.
    sleep_acpi_readd

    if grep -q '^GRUB_EARLY_INITRD_LINUX_CUSTOM=' "$GRUB_DEFAULT" 2>/dev/null; then
        sed -i 's|^GRUB_EARLY_INITRD_LINUX_CUSTOM=.*|GRUB_EARLY_INITRD_LINUX_CUSTOM="acpi_override.cpio"|' "$GRUB_DEFAULT"
    else
        echo 'GRUB_EARLY_INITRD_LINUX_CUSTOM="acpi_override.cpio"' >> "$GRUB_DEFAULT"
    fi

    print_info "Regenerating GRUB config..."
    local grub_rc=0
    grub_regen || grub_rc=1
    if [[ $grub_rc -ne 0 ]]; then
        fail_with_log "Failed to regenerate GRUB config." "ACPI Fix — grub-mkconfig"
        (( was_steamos )) && { steamos-readonly enable || true; }
        return 1
    fi

    cat > "$ACPI_FIX_HEAL_UNIT" <<EOF
[Unit]
Description=BC-250 ACPI override self-heal (restore after SteamOS updates)
After=local-fs.target

[Service]
Type=oneshot
ExecStart=/bin/bash -c '\\
  if [[ ! -f $ACPI_FIX_CPIO_BOOT ]] || ! cmp -s "$ACPI_FIX_CPIO_MASTER" "$ACPI_FIX_CPIO_BOOT"; then \\
    steamos-readonly disable; \\
    cp -f "$ACPI_FIX_CPIO_MASTER" "$ACPI_FIX_CPIO_BOOT"; \\
    command -v update-grub >/dev/null && update-grub || grub-mkconfig -o /boot/grub/grub.cfg; \\
    sed -i '/^[[:space:]]*insmod[[:space:]]\\+efi_uga\\b/s/^/#/' /boot/grub/grub.cfg; \\
    steamos-readonly enable; \\
    echo "bc250: ACPI override restored after OS update; REBOOT to re-activate C/P-states" | systemd-cat -p warning; \\
  fi'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

    cat > "$ACPI_FIX_CPUFREQ_UNIT" <<'EOF'
[Unit]
Description=BC-250 set schedutil cpufreq governor (needs ACPI P-states)
After=multi-user.target

[Service]
Type=oneshot
ExecStart=/bin/bash -c '\
  if compgen -G /sys/devices/system/cpu/cpu0/cpufreq >/dev/null; then \
    echo schedutil | tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null; \
  else \
    echo "bc250: cpufreq not present -- ACPI override not active this boot" | systemd-cat -p warning; \
  fi'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

    systemctl daemon-reload
    systemctl enable bc250-acpi-heal.service bc250-cpufreq.service

    if (( was_steamos )); then
        print_info "Re-enabling SteamOS read-only mode..."
        steamos-readonly enable || true
    fi

    print_success "ACPI fix installed! Reboot required to activate CPU C-states/P-states."
    print_info "After reboot verify: ${CYAN}ls /sys/devices/system/cpu/cpu0/cpuidle/${RESET} and ${CYAN}cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_available_frequencies${RESET}"
}

run_revert_acpi_fix() {
    print_step "R-ACPI" "Revert ACPI Fix"

    if ! acpi_fix_installed; then
        print_info "ACPI fix does not appear to be installed — nothing to revert."
        return 0
    fi

    if sleep_present; then
        print_warning "BC-250 Sleep is installed and keeps its S3 table in this ACPI override."
        print_warning "Removing the override without it breaks S3: BC-250 Sleep is removed first."
        revert_bc250_sleep || return 1
        sleep_present && { print_info "ACPI fix kept."; return 0; }
    fi

    if ! confirm "This will remove the ACPI override and self-heal services. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    systemctl disable --now bc250-acpi-heal.service bc250-cpufreq.service 2>/dev/null || true

    local was_steamos=0
    if is_steamos; then
        was_steamos=1
        steamos-readonly disable || true
    fi

    rm -f "$ACPI_FIX_CPIO_BOOT" "$ACPI_FIX_HEAL_UNIT" "$ACPI_FIX_CPUFREQ_UNIT"
    sed -i '/^GRUB_EARLY_INITRD_LINUX_CUSTOM=/d' "$GRUB_DEFAULT" 2>/dev/null || true
    grub_regen || true
    systemctl daemon-reload

    if (( was_steamos )); then
        steamos-readonly enable || true
    fi

    print_success "ACPI fix removed. Reboot to fully revert to stock C/P-state behavior."
}

# --- shared kernel-headers-package helpers ----------------------------------
# Several upstream community-fix scripts each derive "the headers package that
# matches the running kernel" and download it from Valve's package mirror, but
# get one or both of the following wrong for non-standard kernel flavors (e.g.
# the "-drm-exec" experimental variant):
#   1. repo channel: hardcode "jupiter-main", which 404s on a system pinned to
#      a versioned branch (e.g. jupiter-3.8) even though the exact package is
#      one repo channel away.
#   2. pkgver derivation: a naive single-hyphen-to-dot substitution mishandles
#      flavors whose own version string contains more than one hyphen (e.g.
#      "drmexec7-valve24.3" needs to become "drmexec7.valve24.3", not just the
#      first hyphen converted).
# These helpers compute the correct package name once and fetch it from
# whatever repo channel actually has it, for reuse by every fix that needs it.

# Echoes the exact headers package filename for the running kernel, or returns
# 1 if $REL doesn't look like a SteamOS neptune kernel release.
bc250_headers_pkg_name() {
    local rel="${1:-$(uname -r)}" sha rest flavor mid pkgrel kver pkgver
    case "$rel" in
        *-neptune-*-g*) ;;
        *) return 1 ;;
    esac
    sha="${rel##*-g}"
    rest="${rel%-g"$sha"}"
    flavor="${rest##*-neptune-}"
    mid="${rest%-neptune-"$flavor"}"
    pkgrel="${mid##*-}"
    kver="${mid%-"$pkgrel"}"
    pkgver="${kver//-/.}"
    echo "linux-neptune-$flavor-headers-$pkgver-$pkgrel-x86_64.pkg.tar.zst"
    # Valve maps only the first hyphen: 7.2.15-valve1-nofrl -> 7.2.15.valve1nofrl
    local alt="${kver/-/.}"; alt="${alt//-/}"
    [[ "$alt" != "$pkgver" ]] && echo "linux-neptune-$flavor-headers-$alt-$pkgrel-x86_64.pkg.tar.zst"
    return 0
}

# Downloads $1 (a headers package filename) to $2 (destination path), trying
# this system's actual configured repo channels (from /etc/pacman.conf) before
# falling back to the channels upstream scripts hardcode. Returns 1 if no
# candidate channel has it.
bc250_fetch_headers_pkg() {
    local hdrpkg="$1" dest="$2"
    local mirror="https://steamdeck-packages.steamos.cloud/archlinux-mirror"
    local -a candidates=()
    while IFS= read -r repo; do
        [[ "$repo" == jupiter-* ]] && candidates+=("$repo")
    done < <(sed -n 's/^\[\(.*\)\]$/\1/p' /etc/pacman.conf 2>/dev/null)
    candidates+=(jupiter-main jupiter-beta jupiter-beta-staging)

    local repo
    for repo in "${candidates[@]}"; do
        if curl -fsSL -o "$dest" "$mirror/$repo/os/x86_64/$hdrpkg" 2>/dev/null; then
            print_info "Headers package staged from repo '$repo' -> $hdrpkg"
            return 0
        fi
        rm -f "$dest"
    done
    return 1
}

# --- DisplayPort audio/video clock fix (patched amdgpu.ko) ------------------
# Upstream's own fetch-sources.sh now probes every jupiter-* repo channel
# itself (via its vendored fetch-steamos-package.sh), so this is just a
# redundant-but-harmless pre-stage using this toolkit's shared helpers above:
# if the package is already cached locally, fetch-sources.sh's own idempotent
# check skips re-downloading it.
audio_fix_prefetch_headers() {
    local fix_dir="$1" hdrpkg
    while IFS= read -r hdrpkg; do
        [[ -f "$fix_dir/$hdrpkg" ]] && return 0
    done < <(bc250_headers_pkg_name)
    while IFS= read -r hdrpkg; do
        bc250_fetch_headers_pkg "$hdrpkg" "$fix_dir/$hdrpkg" && return 0
    done < <(bc250_headers_pkg_name)
    print_info "Could not pre-stage the headers package from any known repo channel; letting fetch-sources.sh try (and report) on its own."
}

audio_fix_resolve_fullsha() {
    local rel="${1:-$(uname -r)}" short fullsha
    short="${rel##*-g}"
    [[ "$short" =~ ^[0-9a-fA-F]{7,40}$ ]] || return 1
    fullsha=$(timeout 15 git ls-remote https://github.com/Evlav/linux-integration.git 2>/dev/null \
        | awk -v prefix="$short" '$1 ~ "^" prefix { print $1; exit }')
    [[ "$fullsha" =~ ^[0-9a-fA-F]{40}$ ]] || return 1
    printf '%s\n' "$fullsha"
}

# install.sh/rollback.sh (upstream) hardcode "mkinitcpio -p linux-neptune-616",
# which fails on non-standard kernel flavors whose preset has a suffix (e.g.
# the "-drm-exec" experimental variant: linux-neptune-616-drm-exec.preset).
# The module itself installs fine either way; only the initramfs rebuild at
# the very end needs the right preset name. Symlink the expected name to
# whatever preset actually exists so their hardcoded call works unmodified.
audio_fix_patch_fetch_sources() {
    local fetch_script="$1"
    [[ -f "$fetch_script" ]] || return 1

    # Older upstream revisions had a dependency scan using tar | sed | awk that
    # exited from awk after the first exact match. With pipefail, that made
    # tar receive SIGPIPE and aborted fetch-sources.sh before any dependency
    # was extracted. Upstream has since fixed this directly (no more "exit"
    # in the awk match), so the pattern below is normally absent — patch it
    # only if a stale/older fetch-sources.sh still has it.
    if grep -q 'if (n==p) { print; exit }' "$fetch_script"; then
        print_info "Patching dependency scan to avoid tar SIGPIPE under pipefail."
        sed -i 's/if (n==p) { print; exit }/if (n==p) { print }/' "$fetch_script"
    fi
    return 0
}

audio_fix_ensure_mkinitcpio_preset() {
    local expected="/etc/mkinitcpio.d/linux-neptune-616.preset"
    [[ -e "$expected" ]] && return 0

    local actual
    actual=$(compgen -G "/etc/mkinitcpio.d/linux-neptune-6*.preset" 2>/dev/null | head -1) || true
    [[ -n "$actual" ]] || return 0

    print_info "mkinitcpio preset '$expected' missing; linking to '$(basename "$actual")' (non-standard kernel flavor)."
    local was_steamos=0
    if is_steamos; then
        was_steamos=1
        steamos-readonly disable || { print_info "Could not disable read-only mode; skipping preset symlink."; return 1; }
    fi
    ln -sf "$(basename "$actual")" "$expected"
    if (( was_steamos )); then
        steamos-readonly enable || true
    fi
}

audio_fix_hpd_debounce_grub_installed() {
    [[ -f "$GRUB_DEFAULT" ]] && grep -E 'GRUB_CMDLINE_LINUX_DEFAULT=.*amdgpu\.hdmi_hpd_debounce_delay_ms=1500' "$GRUB_DEFAULT" >/dev/null 2>&1
}

audio_fix_ensure_hpd_debounce_grub_param() {
    if audio_fix_hpd_debounce_grub_installed; then
        return 0
    fi
    if [[ ! -f "$GRUB_DEFAULT" ]] || ! command -v update-grub >/dev/null 2>&1; then
        print_info "Could not add amdgpu.hdmi_hpd_debounce_delay_ms=1500 to GRUB (missing $GRUB_DEFAULT or update-grub)."
        print_info "Add it manually for HDMI HPD debounce: edit $GRUB_DEFAULT and run sudo update-grub."
        return 0
    fi
    steamos_writable "
        cp \"$GRUB_DEFAULT\" \"$GRUB_DEFAULT.bak\"
        if ! grep -E 'GRUB_CMDLINE_LINUX_DEFAULT=' \"$GRUB_DEFAULT\" | grep -q 'amdgpu.hdmi_hpd_debounce_delay_ms=1500'; then
            sed -i 's/GRUB_CMDLINE_LINUX_DEFAULT=\"\\([^\"]*\\)\"/GRUB_CMDLINE_LINUX_DEFAULT=\"\\1 amdgpu.hdmi_hpd_debounce_delay_ms=1500\"/' \"$GRUB_DEFAULT\"
        fi
        grub_regen
    " || {
        print_info "Failed to add amdgpu.hdmi_hpd_debounce_delay_ms=1500 to GRUB. Add it manually for HDMI HPD debounce."
        return 0
    }
    print_info "Added amdgpu.hdmi_hpd_debounce_delay_ms=1500 to GRUB for HDMI HPD debounce."
}

audio_fix_remove_hpd_debounce_grub_param() {
    if ! audio_fix_hpd_debounce_grub_installed; then
        return 0
    fi
    if [[ ! -f "$GRUB_DEFAULT" ]] || ! command -v update-grub >/dev/null 2>&1; then
        return 0
    fi
    steamos_writable "
        cp \"$GRUB_DEFAULT\" \"$GRUB_DEFAULT.bak\"
        sed -i 's/ amdgpu\\.hdmi_hpd_debounce_delay_ms=1500//g; s/amdgpu\\.hdmi_hpd_debounce_delay_ms=1500 //g; s/amdgpu\\.hdmi_hpd_debounce_delay_ms=1500//g' \"$GRUB_DEFAULT\"
        grub_regen
    " || {
        print_info "Failed to remove amdgpu.hdmi_hpd_debounce_delay_ms=1500 from GRUB."
        return 0
    }
    print_info "Removed amdgpu.hdmi_hpd_debounce_delay_ms=1500 from GRUB."
}

audio_fix_remove_cs_legacy_grub_param() {
    if [[ ! -f "$GRUB_DEFAULT" ]] || ! command -v update-grub >/dev/null 2>&1; then
        return 0
    fi
    if ! grep -E 'GRUB_CMDLINE_LINUX_DEFAULT=.*amdgpu\.cs_legacy_8core_metrics=1' "$GRUB_DEFAULT" >/dev/null 2>&1; then
        return 0
    fi
    steamos_writable "
        cp \"$GRUB_DEFAULT\" \"$GRUB_DEFAULT.bak\"
        sed -i 's/ amdgpu\\.cs_legacy_8core_metrics=1//g; s/amdgpu\\.cs_legacy_8core_metrics=1 //g; s/amdgpu\\.cs_legacy_8core_metrics=1//g' \"$GRUB_DEFAULT\"
        grub_regen
    " || {
        print_info "Failed to remove amdgpu.cs_legacy_8core_metrics=1 from GRUB."
        return 0
    }
    print_info "Removed amdgpu.cs_legacy_8core_metrics=1 from GRUB."
}

# The 8-core SMU metrics layout depends on the BIOS: the current community BIOS
# carries the SMU telemetry patch (136-byte tables), while a stock ASRock board
# (P3.00) and older modded BIOSes do not (116-byte tables). Only the latter need
# amdgpu.cs_legacy_8core_metrics=1; on the patched firmware the legacy decode
# produces garbage, which reads as most per-core temperatures being 0.
bc250_bios_version() {
    cat /sys/class/dmi/id/bios_version 2>/dev/null || echo "unknown"
}

audio_fix_cs_legacy_grub_installed() {
    [[ -f "$GRUB_DEFAULT" ]] && grep -E 'GRUB_CMDLINE_LINUX_DEFAULT=.*amdgpu\.cs_legacy_8core_metrics=1' "$GRUB_DEFAULT" >/dev/null 2>&1
}

audio_fix_ensure_cs_legacy_grub_param() {
    audio_fix_cs_legacy_grub_installed && return 0
    if [[ ! -f "$GRUB_DEFAULT" ]] || ! command -v update-grub >/dev/null 2>&1; then
        print_info "Could not add amdgpu.cs_legacy_8core_metrics=1 to GRUB (missing $GRUB_DEFAULT or update-grub)."
        print_info "Add it manually: edit $GRUB_DEFAULT and run sudo update-grub."
        return 0
    fi
    steamos_writable "
        cp \"$GRUB_DEFAULT\" \"$GRUB_DEFAULT.bak\"
        if ! grep -E 'GRUB_CMDLINE_LINUX_DEFAULT=' \"$GRUB_DEFAULT\" | grep -q 'amdgpu.cs_legacy_8core_metrics=1'; then
            sed -i 's/GRUB_CMDLINE_LINUX_DEFAULT=\"\\([^\"]*\\)\"/GRUB_CMDLINE_LINUX_DEFAULT=\"\\1 amdgpu.cs_legacy_8core_metrics=1\"/' \"$GRUB_DEFAULT\"
        fi
        grub_regen
    " || {
        print_info "Failed to add amdgpu.cs_legacy_8core_metrics=1 to GRUB. Add it manually."
        return 0
    }
    print_info "Added amdgpu.cs_legacy_8core_metrics=1 to GRUB. Reboot to activate correct telemetry."
}

audio_fix_cleanup_legacy_edid() {
    local changed=0

    # Remove all legacy EDID firmware binaries (any .bin in /lib/firmware/edid)
    local edid_dir="/lib/firmware/edid"
    if [[ -d "$edid_dir" ]]; then
        local legacy_bins=()
        while IFS= read -r f; do
            legacy_bins+=("$f")
        done < <(find "$edid_dir" -maxdepth 1 -name '*.bin' -type f 2>/dev/null)

        if (( ${#legacy_bins[@]} > 0 )); then
            print_info "Removing legacy EDID firmware: ${legacy_bins[*]}"
            steamos_writable "rm -f ${legacy_bins[*]}" || true
            changed=1
        fi

        # Remove empty edid dir if nothing left
        if [[ -z "$(ls -A "$edid_dir" 2>/dev/null)" ]]; then
            steamos_writable "rmdir '$edid_dir' 2>/dev/null" || true
        fi
    fi

    # Remove any drm.edid_firmware=... from GRUB cmdline (any connector, any path)
    if [[ -f "$GRUB_DEFAULT" ]] && grep -q 'drm\.edid_firmware' "$GRUB_DEFAULT" 2>/dev/null; then
        print_info "Removing drm.edid_firmware from GRUB cmdline (using native EDID now)."
        steamos_writable "
            cp \"$GRUB_DEFAULT\" \"$GRUB_DEFAULT.bak\"
            sed -i 's/ drm\\.edid_firmware=[^ \"\\t]*//g; s/drm\\.edid_firmware=[^ \"\\t]* //g; s/drm\\.edid_firmware=[^ \"\\t]*//g' \"$GRUB_DEFAULT\"
            grub_regen
        " || {
            print_info "Failed to remove drm.edid_firmware from GRUB. Remove it manually."
        }
        changed=1
    fi

    # Remove edid_firmware hook from mkinitcpio config and drop-in configs
    local mkinitcpio_conf="/etc/mkinitcpio.conf"
    local mkinitcpio_conf_dir="/etc/mkinitcpio.conf.d"
    local mkinitcpio_files=("$mkinitcpio_conf")
    [[ -d "$mkinitcpio_conf_dir" ]] && while IFS= read -r f; do
        mkinitcpio_files+=("$f")
    done < <(find "$mkinitcpio_conf_dir" -name '*.conf' -type f 2>/dev/null)

    for mc in "${mkinitcpio_files[@]}"; do
        if [[ -f "$mc" ]] && grep -q 'edid_firmware' "$mc" 2>/dev/null; then
            print_info "Removing edid_firmware hook from $mc."
            steamos_writable "
                cp \"$mc\" \"$mc.bak\"
                sed -i 's/ edid_firmware//g; s/edid_firmware //g; s/edid_firmware//g' \"$mc\"
            " || {
                print_info "Failed to remove edid_firmware hook from $mc. Remove it manually."
            }
            changed=1
        fi
    done

    # Remove edid_firmware hook install script and hook itself
    local hook_files=(/etc/initcpio/install/edid_firmware /etc/initcpio/hooks/edid_firmware)
    local existing_hooks=()
    for hf in "${hook_files[@]}"; do
        [[ -f "$hf" ]] && existing_hooks+=("$hf")
    done
    if (( ${#existing_hooks[@]} > 0 )); then
        print_info "Removing edid_firmware mkinitcpio hook files: ${existing_hooks[*]}"
        steamos_writable "rm -f ${existing_hooks[*]}" || true
        changed=1
    fi

    if (( changed )); then
        print_info "Legacy EDID cleanup complete. Native display EDID will be used after reboot."
    fi
}

install_audio_fix() {
    print_step "AUDIO" "Installing DisplayPort Audio/Video Clock + GPU Metrics Fix"

    require_kernel_version || return 1
    kernel_73_guard || return 1

    audio_fix_cleanup_legacy_edid

    echo -e "  ${YELLOW}⚠  This rebuilds and replaces amdgpu.ko with a kernel-specific patched module.${RESET}"
    echo -e "  ${YELLOW}⚠  A bad build can leave the machine with no display at boot.${RESET}"
    echo ""
    if ! confirm "Continue with the DisplayPort audio/video fix?"; then
        print_info "Cancelled."
        return 0
    fi

    # Detect kernel major and minor version
    local kver_major kver_minor kver_rest
    kver_major="$(uname -r | cut -d. -f1)"
    kver_rest="$(uname -r | cut -d. -f2-)"
    kver_minor="${kver_rest%%.*}"

    # Build checklist — all patches individually selectable
    # Groups: Performance/Graphics | Hardware | Experimental (DP/HDMI Port)
    local -a checklist_items=(
        "+GPU Telemetry+Cache:GPU clock readout, utilization, adjustable cache"
        "+SCLK Range (350-2230):Widen GPU clock range for userspace governors"
        "+KFD Flush TLB:Memory coherence fix for compute workloads"
        "+TTM NULL-page Guard:Prevent crashes from NULL page mappings"
    )
    # DP Spread Spectrum only needed before kernel 7.2 (upstream since then)
    if [[ "$kver_major" -lt 7 ]] || { [[ "$kver_major" -eq 7 ]] && [[ "$kver_minor" -lt 2 ]]; }; then
        checklist_items+=("+DP Spread Spectrum:Cleaner audio via DP/HDMI (disable spread spectrum)")
    fi

    pick_items "Select kernel patches to include:" "${checklist_items[@]}"

    local selected_str="${PICK_SELECTED[*]}"
    local audio_flags="--audio"

    [[ " $selected_str " == *" GPU Telemetry+Cache "* ]] || audio_flags="$audio_flags --no-telemetry"
    [[ " $selected_str " == *" DP Spread Spectrum "* ]] || audio_flags="$audio_flags --no-ss"
    [[ " $selected_str " == *" TTM NULL-page Guard "* ]] || audio_flags="$audio_flags --no-ttm"
    [[ " $selected_str " == *" SCLK Range (350-2230) "* ]] || audio_flags="$audio_flags --no-sclk"
    [[ " $selected_str " == *" KFD Flush TLB "* ]] || audio_flags="$audio_flags --no-kfd"

    fixes_repo_sync || return 1

    local fix_dir="$FIXES_REPO_DIR/bc250-audio-fix"
    if [[ ! -d "$fix_dir" ]]; then
        fail_with_log "bc250-audio-fix directory not found in the fixes repository." "Audio Fix — missing directory"
        return 1
    fi

    print_info "Running patch-driver.sh (fetch-sources.sh && build.sh && install.sh)..."
    print_info "This clones the matching Valve kernel source tree and can take several minutes."
    audio_fix_prefetch_headers "$fix_dir"
    audio_fix_patch_fetch_sources "$fix_dir/fetch-sources.sh" || {
        fail_with_log "Could not prepare the DisplayPort fix dependency fetch script." "Audio Fix — fetch-sources compatibility patch"
        return 1
    }
    audio_fix_ensure_mkinitcpio_preset
    # patch-driver.sh refuses to run as root (it calls sudo itself for the
    # install step only) -- run it as the real user; you may be prompted for
    # your sudo password when it reaches install.sh.
    chown -R "$REAL_USER":"$REAL_USER" "$fix_dir"
    local fullsha patch_env=""
    fullsha=$(audio_fix_resolve_fullsha || true)
    if [[ -n "$fullsha" ]]; then
        print_info "Resolved kernel commit ${fullsha:0:12}; passing full SHA to patch-driver.sh."
        patch_env="export FULLSHA='$fullsha';"
    else
        print_info "Could not resolve the short kernel commit locally; patch-driver.sh will use its normal source lookup."
    fi
    [ "${BC250_NO_PREBUILT:-0}" = "1" ] && patch_env="${patch_env}export BC250_NO_PREBUILT=1;"
    if ! runuser -u "$REAL_USER" -- bash -c "cd '$fix_dir' && ${patch_env} ./patch-driver.sh ${audio_flags}"; then
        fail_with_log "DisplayPort audio/video fix build/install failed. The built-in vermagic/ABI guards refuse to install a mismatched module, so your display driver should be unchanged." "Audio Fix — patch-driver.sh"
        return 1
    fi

    print_success "DisplayPort audio/video fix installed! Reboot required."
    # Kernel module was replaced — make sure the GRUB recovery entries exist.
    install_recovery_entries auto || true
    print_info "After reboot, verify DisplayPort video/audio play back at normal speed."
    print_info "${YELLOW}If anything misbehaves:${RESET} use the Revert option, then reboot."

    echo ""
    if audio_fix_hpd_debounce_grub_installed; then
        print_info "amdgpu.hdmi_hpd_debounce_delay_ms=1500 is already in GRUB — HPD debounce active."
    elif confirm "Add amdgpu.hdmi_hpd_debounce_delay_ms=1500 to GRUB for HDMI HPD debounce (prevents spurious HPD on TV power cycling)?"; then
        audio_fix_ensure_hpd_debounce_grub_param
    else
        print_info "Skipped HPD debounce param. Add amdgpu.hdmi_hpd_debounce_delay_ms=1500 manually if needed."
    fi

}

run_revert_audio_fix() {
    print_step "R-AUDIO" "Revert DisplayPort Audio/Video Fix"

    local fix_dir="$FIXES_REPO_DIR/bc250-audio-fix"
    if [[ ! -d "$fix_dir" ]]; then
        print_info "Fixes repository not found locally — nothing to revert."
        return 0
    fi

    if ! confirm "This will restore the stock amdgpu.ko module. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    audio_fix_ensure_mkinitcpio_preset

    if ! (cd "$fix_dir" && ./rollback.sh); then
        fail_with_log "Failed to roll back the DisplayPort audio/video fix." "Audio Fix — rollback.sh"
        return 1
    fi

    print_success "DisplayPort audio/video fix reverted to stock amdgpu.ko. Reboot to apply."

    if audio_fix_hpd_debounce_grub_installed; then
        if confirm "Also remove amdgpu.hdmi_hpd_debounce_delay_ms=1500 from GRUB?"; then
            audio_fix_remove_hpd_debounce_grub_param
        else
            print_info "HPD debounce param kept. Remove manually if no longer needed."
        fi
    fi
}

# --- DS5 Bridge PS Button Fix (patched hid-playstation.ko) --------------------
# The DS5-Linux-Bridge (https://github.com/kungaa/DS5-Linux-Bridge/) presents
# the DualSense via USB with VID 054c/PID 0ce6 but does not implement feature
# report 0x09 (pairing info). The hid-playstation driver aborts probing on
# this failure, falling back to generic usbhid — which doesn't declare BTN_MODE
# in the evdev capabilities, preventing Steam/Gamescope chord combos like
# Guide+A (Quick Access Menu) from working. This patches hid-playstation to
# make the pairing info, firmware info, and calibration feature reports
# non-fatal, allowing the driver to bind and expose BTN_MODE correctly.
ds5_bridge_fix_installed() {
    local rel marker module
    rel=$(uname -r)
    marker="/usr/lib/modules/$rel/updates/.bc250-ds5-bridge-fix"
    module="/usr/lib/modules/$rel/updates/hid-playstation.ko.zst"
    [[ -f "$module" ]] && [[ -f "$marker" ]]
}

ds5_chord_vdf_path() {
    local steam_cfg="$REAL_HOME/.local/share/Steam/steamapps/common/Steam Controller Configs"
    local steam_id dir
    for dir in "$steam_cfg"/*/config/443510/controller_ps5.vdf; do
        [[ -f "$dir" ]] || continue
        steam_id="$(basename "$(dirname "$(dirname "$(dirname "$dir")")")")"
        echo "$steam_cfg/$steam_id/config/443510/controller_ps5.vdf"
        return 0
    done
    return 1
}

ds5_chord_vdf_patched() {
    local vdf
    vdf="$(ds5_chord_vdf_path 2>/dev/null)" || return 1
    [[ -f "$vdf" ]] && grep -q 'system_key_1' "$vdf" && grep -q 'button_a' "$vdf"
}

install_ds5_chord_vdf() {
    local fix_dir="$1"
    local template="$fix_dir/controller_ps5_chord.vdf"
    local vdf steam_id steam_cfg

    steam_cfg="$REAL_HOME/.local/share/Steam/steamapps/common/Steam Controller Configs"
    vdf="$(ds5_chord_vdf_path 2>/dev/null)"

    if [[ -z "$vdf" || ! -f "$vdf" ]]; then
        print_info "Steam PS5 chord config not found yet — will be applied on next Steam restart."
        # Install to a well-known location; Steam will pick it up when it creates the config
        local steam_id
        steam_id="$(ls "$steam_cfg" 2>/dev/null | head -1)" || true
        if [[ -n "$steam_id" ]]; then
            local dest_dir="$steam_cfg/$steam_id/config/443510"
            mkdir -p "$dest_dir"
            vdf="$dest_dir/controller_ps5.vdf"
        else
            print_info "Steam user config directory not found. Skipping VDF patch."
            return 0
        fi
    fi

    if [[ ! -f "$template" ]]; then
        print_info "VDF template not found in toolkit. Skipping VDF patch."
        return 0
    fi

    # Backup original if not already backed up
    if [[ -f "$vdf" && ! -f "${vdf}.bc250-bak" ]]; then
        cp "$vdf" "${vdf}.bc250-bak"
        chown "$REAL_USER":"$REAL_USER" "${vdf}.bc250-bak"
    fi

    # Get the Steam ID from the path to fix the url field
    local steam_id_from_path
    steam_id_from_path="$(basename "$(dirname "$(dirname "$(dirname "$vdf")")")")"

    # Copy template and fix the url path with the actual Steam ID
    sed "s|autosave:///home/deck/.local/share/Steam/steamapps/common/Steam Controller Configs/[0-9]*/config/443510/controller_ps5.vdf|autosave:///home/deck/.local/share/Steam/steamapps/common/Steam Controller Configs/$steam_id_from_path/config/443510/controller_ps5.vdf|" "$template" > "$vdf"
    chown "$REAL_USER":"$REAL_USER" "$vdf"

    print_info "PS5 chord config patched: button_a -> system_key_1 (QAM)"
    print_info "Restart Steam (or reboot) to apply the chord config."
}

revert_ds5_chord_vdf() {
    local vdf backup
    vdf="$(ds5_chord_vdf_path 2>/dev/null)" || return 0
    backup="${vdf}.bc250-bak"

    if [[ -f "$backup" ]]; then
        cp "$backup" "$vdf"
        chown "$REAL_USER":"$REAL_USER" "$vdf"
        rm -f "$backup"
        print_info "PS5 chord config restored to original."
    fi
}

run_install_ds5_chord_vdf() {
    print_step "DS5-CHORD-VDF" "Install DS5 Chord Config (Steam VDF patch)"

    echo -e "  ${DIM}Patches the Steam PS5 chord config to map PS+Cross -> QAM (system_key_1).${RESET}"
    echo -e "  ${DIM}Requires: DS5 Bridge PS Button fix already installed (for BTN_MODE events).${RESET}"
    echo ""

    fixes_repo_sync || return 1

    local fix_dir="$FIXES_REPO_DIR/ds5-bridge-fix"
    if [[ ! -f "$fix_dir/controller_ps5_chord.vdf" ]]; then
        fail_with_log "VDF template not found: $fix_dir/controller_ps5_chord.vdf" "DS5 Chord VDF — missing template"
        return 1
    fi

    if ds5_chord_vdf_patched 2>/dev/null; then
        print_info "PS5 chord config is already patched."
        return 0
    fi

    install_ds5_chord_vdf "$fix_dir"
    print_success "DS5 Chord Config installed! Restart Steam (or reboot) to apply."
}

run_revert_ds5_chord_vdf() {
    print_step "R-DS5-CHORD-VDF" "Revert DS5 Chord Config (Steam VDF patch)"

    if ! ds5_chord_vdf_patched 2>/dev/null; then
        print_info "PS5 chord config is not patched."
        return 0
    fi

    if ! confirm "Restore the original Steam PS5 chord config?"; then
        print_info "Cancelled."
        return 0
    fi

    revert_ds5_chord_vdf
    print_success "DS5 Chord Config reverted. Restart Steam (or reboot) to apply."
}

install_ds5_bridge_fix() {
    print_step "DS5-BRIDGE" "Installing DS5 Bridge PS Button Fix (patched hid-playstation.ko)"
    require_kernel_version || return 1
    kernel_73_guard || return 1

    echo -e "  ${YELLOW}⚠  This builds and installs a patched hid-playstation.ko kernel module.${RESET}"
    echo -e "  ${YELLOW}⚠  A bad build can prevent the DualSense driver from loading at boot.${RESET}"
    echo -e "  ${DIM}Fixes: DS5-Linux-Bridge PS button not working for chord combos (Guide+A for QAM).${RESET}"
    echo -e "  ${DIM}The hid-playstation driver currently fails to probe the bridge device because${RESET}"
    echo -e "  ${DIM}it doesn't implement feature report 0x09 (pairing info). This patch makes${RESET}"
    echo -e "  ${DIM}that and two other feature reports non-fatal, allowing the driver to bind${RESET}"
    echo -e "  ${DIM}and expose BTN_MODE correctly for Steam/Gamescope chord combos.${RESET}"
    echo ""
    if ! confirm "Continue with the DS5 Bridge PS Button fix?"; then
        print_info "Cancelled."
        return 0
    fi

    fixes_repo_sync || return 1

    local fix_dir="$FIXES_REPO_DIR/ds5-bridge-fix"
    if [[ ! -d "$fix_dir" ]]; then
        fail_with_log "ds5-bridge-fix directory not found in the fixes repository." "DS5 Bridge Fix — missing directory"
        return 1
    fi

    print_info "Running patch-driver.sh (fetch sources && build && install)..."
    print_info "This reuses the audio fix's kernel source tree and can take several minutes."
    chown -R "$REAL_USER":"$REAL_USER" "$fix_dir"
    if ! runuser -u "$REAL_USER" -- bash -c "cd '$fix_dir' && ./patch-driver.sh"; then
        fail_with_log "DS5 Bridge PS Button fix build/install failed." "DS5 Bridge Fix — patch-driver.sh"
        return 1
    fi

    print_success "DS5 Bridge PS Button fix installed! Reboot required."

    print_info "After reboot, connect the DS5 Bridge and verify:"
    print_info "  ${CYAN}lsmod | grep hid_playstation${RESET}    (should show 1 user)"
    print_info "  ${CYAN}evtest /dev/input/eventN${RESET}        (BTN_MODE should be in capabilities)"
    print_info "${YELLOW}If anything misbehaves:${RESET} use the Revert option, then reboot."
}

run_revert_ds5_bridge_fix() {
    print_step "R-DS5-BRIDGE" "Revert DS5 Bridge PS Button Fix"

    local fix_dir="$FIXES_REPO_DIR/ds5-bridge-fix"
    if [[ ! -d "$fix_dir" ]]; then
        print_info "Fixes repository not found locally — nothing to revert."
        return 0
    fi

    if ! ds5_bridge_fix_installed; then
        print_info "DS5 Bridge fix is not installed."
        return 0
    fi

    if ! confirm "This will restore the stock hid-playstation.ko module. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    if ! (cd "$fix_dir" && ./patch-driver.sh uninstall); then
        fail_with_log "Failed to roll back the DS5 Bridge PS Button fix." "DS5 Bridge Fix — uninstall"
        return 1
    fi

    print_success "DS5 Bridge PS Button fix reverted to stock hid-playstation.ko. Reboot to apply."
}

# --- HDMI AC-3 Surround Encoding (Dolby Digital via eARC) --------------------
# The BC-250's DMI identifies as "AMD BC-250" instead of "OEM F7F", so
# SteamOS's valve-fremont hardware profile (which enables AC3 profiles) is
# never loaded. This installs a udev rule + WirePlumber config to enable our
# tuned bc250-hdmi-ac3.conf profile set (640 kbps + IEC61937 AES channel
# status, vs stock 448 kbps/no AES), giving a 5.1 sink that encodes to AC-3 via the
# a52 ALSA plugin. Zero latency, minimal CPU overhead (libavcodec a52enc).
# Requires: alsa-plugins (a52 plugin), ffmpeg (libavcodec for encoding).
AC3_UDEV_RULE="/etc/udev/rules.d/91-ac3-audio.rules"
# AC3_WP_CONF_DIR / AC3_WP_CONF are set in derive_home_state_paths() (top of
# file) so they can be re-derived for the real user when running as root.

ac3_surround_installed() {
    [[ -f "$AC3_UDEV_RULE" ]] && [[ -f "$AC3_WP_CONF" ]]
}

ac3_profile_active() {
    ac3_pactl list cards 2>/dev/null | grep "Active Profile" | grep -q "ac3"
}

ac3_pactl() {
    local uid
    uid=$(id -u "$REAL_USER")
    sudo -u "$REAL_USER" env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" pactl "$@"
}

AC3_USER_SCRIPT="$SCRIPT_DIR/extras/hdmi-ac3-encoding/ac3-user-setup.sh"

# --- VA-API video driver (simpmix/bc250-encoding-decoding-fix) ----------------
# The BC-250's VCN block is fused off at the factory; this driver exposes VA-API
# encode AND decode (H.264/HEVC incl. Main10, VideoProc scaling) implemented
# with Vulkan compute shaders + threaded CPU wavefront/SIMD.
# Driver + shaders live in /var/lib/bc250 (survives SteamOS A/B updates); only
# the env files live in /etc (also survives updates).
# NOTE: the upstream bundle also ships a DKMS audio module (bc250_audio_fix) —
# we deliberately do NOT install it; audio is handled by the toolkit's own fixes.
VAAPI_STATE_DIR="/var/lib/bc250"
VAAPI_ENV_CONF="/etc/environment.d/99-bc250-vaapi.conf"
VAAPI_ENV_PROFILE="/etc/profile.d/zz-bc250-vaapi.sh"
VAAPI_URL_64="https://github.com/simpmix/bc250-encoding-decoding-fix/releases/latest/download/bc250-driver-linux-x86_64.tar.gz"
VAAPI_URL_32="https://github.com/simpmix/bc250-encoding-decoding-fix/releases/latest/download/bc250-driver-linux-i386.tar.gz"

vaapi_driver_installed() {
    [[ -f "$VAAPI_STATE_DIR/dri/bc250_drv_video.so" && -f "$VAAPI_ENV_CONF" ]] && vaapi_driver_deps_ok
}

vaapi_driver_deps_ok() {
    # A missing DT_NEEDED (e.g. libx264.so.N, added in upstream v0.5.1) makes
    # the whole .so fail to dlopen — libva then reports no hardware at all.
    ! ldd "$VAAPI_STATE_DIR/dri/bc250_drv_video.so" 2>/dev/null | grep -q "not found"
}

# The upstream tarball ships only the driver .so — no shared-lib deps — but
# since v0.5.1 it links versioned x264 symbols (x264_encoder_open_<N>), so a
# system x264 with a different SONAME cannot satisfy it (and SteamOS has no
# lib32-x264 at all). Provision the exact SONAME into /var/lib/bc250/lib{,32}
# — Arch archive for amd64, Debian snapshot for i386 — and ldconfig it.
vaapi_provide_x264() {
    local sonum="$1" arch="$2" dest_dir="$3" work pkg vers deb
    work=$(mktemp -d)
    install -d -m 0755 "$dest_dir"
    if [[ "$arch" == "amd64" ]]; then
        pkg=$(curl -fsSL "https://archive.archlinux.org/packages/x/x264/" 2>/dev/null | \
              grep -oE "x264-3%3A0\.${sonum}\.r[0-9]+\.[a-z0-9]+-[0-9]+-x86_64\.pkg\.tar\.zst" | sort -uV | tail -1)
        if [[ -n "$pkg" ]] && curl -fsSL -o "$work/x264.pkg" "https://archive.archlinux.org/packages/x/x264/${pkg}" && \
           tar -xf "$work/x264.pkg" -C "$work" "usr/lib/libx264.so.${sonum}" 2>/dev/null; then
            install -m 0755 "$work/usr/lib/libx264.so.${sonum}" "$dest_dir/libx264.so.${sonum}"
            rm -rf "$work"; return 0
        fi
    fi
    # Debian snapshot — only source for i386, fallback for amd64.
    vers=$(curl -fsSL "https://snapshot.debian.org/package/x264/" 2>/dev/null | \
           grep -oE "2%3A0\.${sonum}\.[0-9]+%2B[a-z0-9]+-[0-9]+" | sort -uV | tail -1)
    [[ -n "$vers" ]] && \
    deb=$(curl -fsSL "https://snapshot.debian.org/package/x264/${vers}/" 2>/dev/null | \
          grep -oE "/archive/debian/[^\"]*libx264-${sonum}_[^\"]*_${arch}\.deb" | sort -u | tail -1)
    if [[ -n "${deb:-}" ]] && curl -fsSL -o "$work/x264.deb" "https://snapshot.debian.org${deb}" && \
       (cd "$work" && ar x x264.deb && tar -xJf data.tar.* 2>/dev/null); then
        local lib
        lib=$(find "$work" -name "libx264.so.${sonum}" | head -1)
        [[ -n "$lib" ]] && install -m 0755 "$lib" "$dest_dir/libx264.so.${sonum}" && { rm -rf "$work"; return 0; }
    fi
    rm -rf "$work"; return 1
}

vaapi_ensure_runtime_deps() {
    local changed=0 so arch dest
    for arch in amd64 i386; do
        if [[ "$arch" == "amd64" ]]; then
            so="$VAAPI_STATE_DIR/dri/bc250_drv_video.so"; dest="$VAAPI_STATE_DIR/lib"
        else
            so="$VAAPI_STATE_DIR/dri32/bc250_drv_video.so"; dest="$VAAPI_STATE_DIR/lib32"
        fi
        [[ -f "$so" ]] || continue
        local missing
        missing=$(ldd "$so" 2>/dev/null | sed -n 's/.*\(libx264\.so\.[0-9]*\).*not found.*/\1/p' | head -1)
        [[ -n "$missing" ]] || continue
        local sonum="${missing##*.so.}"
        if [[ -f "$dest/libx264.so.${sonum}" ]] || vaapi_provide_x264 "$sonum" "$arch" "$dest"; then
            changed=1
            print_info "Provisioned $missing for $arch driver (system x264 SONAME differs)."
        else
            print_warning "Could not fetch $missing for $arch — the driver will not load for $arch clients."
        fi
    done
    if [[ "$changed" == "1" ]]; then
        printf '%s\n%s\n' "$VAAPI_STATE_DIR/lib" "$VAAPI_STATE_DIR/lib32" > /etc/ld.so.conf.d/99-bc250-vaapi.conf
        ldconfig
    fi
    local leftover
    leftover=$(ldd "$VAAPI_STATE_DIR/dri/bc250_drv_video.so" 2>/dev/null | grep "not found" || true)
    [[ -n "$leftover" ]] && print_warning "Unresolved driver deps remain: ${leftover//$'\n'/; }"
    return 0
}

vaapi_write_env() {
    local drv_path="/var/lib/bc250/dri:/var/lib/bc250/dri32:/usr/local/lib/dri:/usr/local/lib64/dri:/usr/lib/dri:/usr/lib64/dri:/usr/lib32/dri"
    install -d -m 0755 /etc/environment.d /etc/profile.d
    cat > "$VAAPI_ENV_CONF" <<EOF
LIBVA_DRIVER_NAME=bc250
LIBVA_DRIVERS_PATH=$drv_path
BC250_SHADER_DIR=/var/lib/bc250/shaders
EOF
    cat > "$VAAPI_ENV_PROFILE" <<EOF
export LIBVA_DRIVER_NAME=bc250
export LIBVA_DRIVERS_PATH=$drv_path
export BC250_SHADER_DIR=/var/lib/bc250/shaders
EOF
    rm -f /etc/profile.d/bc250-vaapi.sh
    chmod 644 "$VAAPI_ENV_CONF" "$VAAPI_ENV_PROFILE"
}

install_vaapi_driver() {
    local auto="${1:-}"
    print_step "VAAPI" "Install VA-API Video Driver (H.264/HEVC encode+decode via Vulkan compute)"

    echo -e "  ${DIM}  simpmix/bc250-encoding-decoding-fix — the VCN block is fused off on${RESET}"
    echo -e "  ${DIM}  the BC-250; this driver exposes VA-API encode AND decode instead:${RESET}"
    echo -e "  ${DIM}  h264_vaapi/hevc_vaapi encoders + bit-exact H.264/HEVC decoders${RESET}"
    echo -e "  ${DIM}  (incl. HEVC Main10), via Vulkan compute + threaded CPU wavefront.${RESET}"
    echo -e "  ${DIM}  Used by Sunshine/Moonlight, Steam Link, OBS, FFmpeg and mpv --hwdec=vaapi.${RESET}"
    echo -e "  ${DIM}  Sets LIBVA_DRIVER_NAME=bc250 system-wide.${RESET}"
    echo ""

    if vaapi_driver_installed; then
        if [[ "$auto" == "auto" ]]; then
            print_info "VA-API driver already installed — skipping."
            return 0
        fi
        confirm "VA-API driver already installed. Reinstall/upgrade to latest release?" || return 0
    fi

    command -v curl >/dev/null 2>&1 || { print_error "curl is required."; return 1; }

    local work
    work=$(mktemp -d)

    print_info "Downloading latest bc250 VA-API driver release..."
    if ! run_with_retry "curl -fL -o \"$work/vaapi-x86_64.tar.gz\" \"$VAAPI_URL_64\"" "VA-API driver download"; then
        rm -rf "$work"
        fail_with_log "Failed to download the VA-API driver package." "VA-API driver — download"
        return 1
    fi
    if ! curl -fsSL -o "$work/vaapi-i386.tar.gz" "$VAAPI_URL_32" 2>/dev/null; then
        print_info "32-bit asset not found in this release — Steam Link support skipped."
    fi

    tar -xzf "$work/vaapi-x86_64.tar.gz" -C "$work" || { rm -rf "$work"; print_error "Failed to extract driver package."; return 1; }
    [[ -f "$work/vaapi-i386.tar.gz" ]] && tar -xzf "$work/vaapi-i386.tar.gz" -C "$work" 2>/dev/null || true

    if [[ ! -f "$work/bc250-driver/bc250_drv_video.so" ]]; then
        rm -rf "$work"; print_error "bc250_drv_video.so not found in the package."; return 1
    fi
    if ! compgen -G "$work/bc250-driver/shaders/*.spv" > /dev/null; then
        rm -rf "$work"; print_error "No compiled .spv shaders in the package — driver would fail at runtime."; return 1
    fi

    install -d -m 0755 "$VAAPI_STATE_DIR/dri" "$VAAPI_STATE_DIR/dri32" "$VAAPI_STATE_DIR/shaders"
    install -m 0755 "$work/bc250-driver/bc250_drv_video.so" "$VAAPI_STATE_DIR/dri/bc250_drv_video.so"
    install -m 0644 "$work/bc250-driver/shaders"/*.spv "$VAAPI_STATE_DIR/shaders/"
    if [[ -f "$work/bc250-driver-i386/bc250_drv_video.so" ]]; then
        install -m 0755 "$work/bc250-driver-i386/bc250_drv_video.so" "$VAAPI_STATE_DIR/dri32/bc250_drv_video.so"
        print_info "32-bit driver installed (Steam Link runtime)."
    fi

    vaapi_ensure_runtime_deps

    # Mirrors for libva builds that only search /usr/local — tolerated if read-only
    install -d -m 0755 /usr/local/lib/dri /usr/local/share/bc250/shaders 2>/dev/null || true
    install -m 0755 "$work/bc250-driver/bc250_drv_video.so" /usr/local/lib/dri/bc250_drv_video.so 2>/dev/null || true
    install -m 0644 "$work/bc250-driver/shaders"/*.spv /usr/local/share/bc250/shaders/ 2>/dev/null || true

    vaapi_write_env
    rm -rf "$work"

    print_success "VA-API video driver installed (driver + shaders in $VAAPI_STATE_DIR)."
    print_info "Start a new session (or reboot) for LIBVA_DRIVER_NAME=bc250 to apply."
    print_info "Encode test: LIBVA_DRIVER_NAME=bc250 ffmpeg -init_hw_device vaapi=va:/dev/dri/renderD128 -f lavfi -i testsrc=duration=2:size=1920x1080:rate=60 -vf 'format=nv12,hwupload' -c:v hevc_vaapi -f null -"
    print_info "Decode test: mpv --hwdec=vaapi <file> (H.264/HEVC incl. 10-bit)."
    print_info "Sunshine note: its cap_sys_admin binary can't see env vars — use upstream's"
    print_info "tools/install_vaapi_boot_redirect.sh if you stream with Sunshine."
}

run_revert_vaapi_driver() {
    print_step "R-VAAPI" "Revert VA-API Video Driver"

    if ! vaapi_driver_installed && [[ ! -d "$VAAPI_STATE_DIR" ]]; then
        print_info "VA-API driver is not installed — nothing to revert."
        return 0
    fi

    if ! confirm "Remove the VA-API video driver and its environment config?"; then
        print_info "Cancelled."
        return 0
    fi

    rm -rf "$VAAPI_STATE_DIR/dri" "$VAAPI_STATE_DIR/dri32" "$VAAPI_STATE_DIR/shaders" "$VAAPI_STATE_DIR/lib" "$VAAPI_STATE_DIR/lib32"
    rm -f /etc/ld.so.conf.d/99-bc250-vaapi.conf && ldconfig 2>/dev/null || true
    rmdir "$VAAPI_STATE_DIR" 2>/dev/null || true
    rm -f "$VAAPI_ENV_CONF" "$VAAPI_ENV_PROFILE" /etc/profile.d/bc250-vaapi.sh
    rm -f /usr/local/lib/dri/bc250_drv_video.so 2>/dev/null || true
    rm -rf /usr/local/share/bc250 2>/dev/null || true

    print_success "VA-API video driver removed."
    print_info "Start a new session (or reboot) to clear LIBVA_DRIVER_NAME from the environment."
}

install_ac3_surround() {
    local auto="${1:-}"
    print_step "AC3" "Installing HDMI AC-3 Surround Encoding (Dolby Digital)"

    echo -e "  ${DIM}Enables AC-3 (Dolby Digital) encoding over HDMI/DP for 5.1 surround${RESET}"
    echo -e "  ${DIM}via eARC. Bypasses TV LPCM downmix — receiver gets true 5.1 DD.${RESET}"
    echo -e "  ${DIM}Zero latency, minimal CPU overhead (native a52 encoding).${RESET}"
    echo -e "  ${DIM}Requires: Combined Audio+GFX1013 Fix (option 10), alsa-plugins (a52), ffmpeg (libavcodec).${RESET}"
    echo ""

    # Check that the DP Audio/Video Fix is installed (this feature depends on it)
    print_info "Checking DP Audio/Video Fix (amdgpu patched module)..."
    local resolved_amdgpu
    resolved_amdgpu=$(modinfo -F filename amdgpu 2>/dev/null || echo "")
    if [[ "$resolved_amdgpu" != *"/updates/"* ]]; then
        print_error "The Combined Audio+GFX1013 Fix (option 10) is required for AC-3 Surround."
        print_info "The BC-250 has no native HDMI output — audio goes through DisplayPort,"
        print_info "and the Combined Fix patches the amdgpu driver to fix audio clock issues."
        print_info "Please install option 10 (Combined Audio+GFX1013) first, reboot, then try again."
        fail_with_log "DP Audio/Video Fix not installed — AC-3 Surround requires it" "AC-3 install — missing DP audio patch"
        return 1
    fi
    print_info "DP Audio/Video Fix detected: $resolved_amdgpu"

    # Check and install dependencies
    print_info "Checking dependencies (alsa-plugins, ffmpeg)..."
    local missing=()
    [[ -f /usr/lib/alsa-lib/libasound_module_pcm_a52.so ]] || missing+=("alsa-plugins")
    ldconfig -p 2>/dev/null | grep -q libavcodec || missing+=("ffmpeg")
    if (( ${#missing[@]} > 0 )); then
        print_info "Installing missing dependencies: ${missing[*]}"
        local was_steamos_deps=0
        if is_steamos; then
            was_steamos_deps=1
            steamos-readonly disable || { print_error "Could not disable read-only mode."; return 1; }
        fi
        if ! run_with_retry "pacman -S --needed --noconfirm ${missing[*]}" "AC-3 dependencies"; then
            print_error "Failed to install dependencies: ${missing[*]}"
            (( was_steamos_deps )) && steamos-readonly enable || true
            return 1
        fi
        (( was_steamos_deps )) && steamos-readonly enable || true
    else
        print_info "All dependencies already installed."
    fi

    # Check that an HDMI/DP audio card exists
    print_info "Detecting HDMI/DP audio card..."
    local uid
    uid=$(id -u "$REAL_USER")
    local detect_output
    detect_output=$(sudo -u "$REAL_USER" env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" bash "$AC3_USER_SCRIPT" detect 2>/dev/null || true)
    local hdmi_card_name
    hdmi_card_name=$(echo "$detect_output" | grep "^CARD=" | cut -d= -f2)
    if [[ -z "$hdmi_card_name" ]]; then
        print_error "No HDMI/DP audio card found."
        print_info "The BC-250 outputs audio through DisplayPort. If you're using a"
        print_info "DP-to-HDMI adapter, make sure it's an active adapter and is connected."
        fail_with_log "No HDMI/DP audio card found" "AC-3 install — no audio card"
        return 1
    fi
    print_info "Found audio card: $hdmi_card_name"

    if [[ "$auto" != "auto" ]]; then
        if ! confirm "Continue with AC-3 Surround Encoding installation?"; then
            print_info "Cancelled."
            return 0
        fi
    fi

    # 1. Install tuned ACP profile set + udev rule
    print_info "Installing ACP profile set bc250-hdmi-ac3.conf (640 kbps)..."
    local was_steamos=0
    if is_steamos; then
        was_steamos=1
        steamos-readonly disable || { print_error "Could not disable read-only mode."; return 1; }
    fi
    install -m 0644 "$SCRIPT_DIR/extras/hdmi-ac3-encoding/bc250-hdmi-ac3.conf" \
        /usr/share/alsa-card-profile/mixer/profile-sets/bc250-hdmi-ac3.conf || {
        print_error "Failed to install ACP profile set."
        (( was_steamos )) && steamos-readonly enable || true
        return 1
    }
    # Drop the obsolete named-PCM encoders from earlier builds (the profile set
    # now uses the stock a52+hw: transport directly).
    rm -f /etc/alsa/conf.d/62-bc250-ac3.conf /etc/alsa/conf.d/62-bc250-a52-stereo.conf 2>/dev/null || true
    print_info "Installing udev rule for ACP_PROFILE_SET=bc250-hdmi-ac3.conf..."
    echo 'SUBSYSTEM=="sound", KERNEL=="card0", ENV{ACP_PROFILE_SET}="bc250-hdmi-ac3.conf"' > "$AC3_UDEV_RULE"
    udevadm control --reload-rules 2>/dev/null || true
    udevadm trigger /sys/class/sound/card0 2>/dev/null || true
    if (( was_steamos )); then
        steamos-readonly enable || true
    fi

    # 2-4. Run user-session setup (WirePlumber config, restart, profile selection)
    #    These must run as the real user to access PipeWire.
    print_info "Installing WirePlumber config and selecting AC-3 profile..."
    local user_output
    user_output=$(sudo -u "$REAL_USER" env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" bash "$AC3_USER_SCRIPT" install 2>&1 || true)
    echo "$user_output" | grep -v "^CARD=\|^SINK=\|^SUCCESS=\|^ERROR=\|^REVERTED=" || true

    local card_name ac3_sink
    card_name=$(echo "$user_output" | grep "^CARD=" | cut -d= -f2)
    ac3_sink=$(echo "$user_output" | grep "^SINK=" | cut -d= -f2)

    if echo "$user_output" | grep -q "^SUCCESS"; then
        print_success "AC-3 Surround Encoding installed! Profile: output:hdmi-ac3-surround"
        print_info "Default sink set to: $ac3_sink"
        print_info "Receiver should show Dolby Digital (DD/DD+) when audio plays."
        print_info "The sink stays active for 1 hour after last sound to prevent PCM fallback."
    else
        print_error "AC-3 installation failed."
        echo "$user_output" | grep "^ERROR:" | sed 's/^ERROR:/  Error:/' || true
        fail_with_log "AC-3 install failed" "${user_output}"
        return 1
    fi


    # Post-install audio test
    ac3_post_install_test "$card_name" "$ac3_sink"
}

ac3_post_install_test() {
    local card_name="$1" ac3_sink="$2"

    echo ""
    if ! confirm "Would you like to run a quick audio test to verify Dolby Digital is working?"; then
        print_info "Skipping audio test. You can test later by playing any audio."
        print_info "Make sure your receiver is set to the HDMI input and shows Dolby Digital."
        return 0
    fi

    print_step "AC3-TEST" "Running 5.1 surround audio test..."
    print_info "You should hear a tone on each speaker (Left, Right, Center, LFE, Rear Left, Rear Right)."
    print_info "Your receiver should display Dolby Digital / DD during the test."
    echo ""

    # Run speaker-test as the real user (needs PipeWire access)
    local uid
    uid=$(id -u "$REAL_USER")
    local test_output
    test_output=$(sudo -u "$REAL_USER" env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" bash "$AC3_USER_SCRIPT" test "$ac3_sink" 2>&1 || true)
    echo "$test_output" | tail -5

    echo ""
    if confirm "Did you hear audio from the test?"; then
        print_success "AC-3 Surround Encoding is working correctly!"
        print_info "Your receiver should be showing Dolby Digital."
        return 0
    fi

    # Audio test failed — run auto-diagnosis
    print_error "No audio detected. Running auto-diagnosis..."
    ac3_auto_diagnose "$card_name" "$ac3_sink"
}

ac3_auto_diagnose() {
    local card_name="$1" ac3_sink="$2"
    local issues=()

    echo ""
    print_step "AC3-DIAG" "Auto-diagnosis"

    # Check 1: Is the sink still there?
    if ! ac3_pactl list sinks short 2>/dev/null | grep -q "$ac3_sink"; then
        issues+=("AC-3 sink '$ac3_sink' not found — it may have been removed after WirePlumber restart")
    fi

    # Check 2: Is the profile still active?
    local active_profile
    active_profile=$(ac3_pactl list cards 2>/dev/null | grep -A20 "Name: $card_name" | grep "Active Profile" | awk -F': ' '{print $2}')
    if [[ "$active_profile" != *"ac3"* ]]; then
        issues+=("Active profile is '$active_profile' (expected output:hdmi-ac3-surround)")
    fi

    # Check 3: Is the sink the default?
    local default_sink
    default_sink=$(ac3_pactl get-default-sink 2>/dev/null)
    if [[ "$default_sink" != *"$ac3_sink"* ]]; then
        issues+=("Default sink is '$default_sink' (expected $ac3_sink)")
    fi

    # Check 4: Is the ALSA device actually open?
    local alsa_status
    alsa_status=$(cat /proc/asound/card0/pcm3p/sub0/status 2>/dev/null | head -1 || echo "N/A")
    if [[ "$alsa_status" == "N/A" || "$alsa_status" == "" ]]; then
        issues+=("ALSA HDMI device /proc/asound/card0/pcm3p not accessible")
    fi

    # Check 5: Is the a52 plugin loaded?
    if ! [[ -f /usr/lib/alsa-lib/libasound_module_pcm_a52.so ]]; then
        issues+=("a52 ALSA plugin not found at /usr/lib/alsa-lib/libasound_module_pcm_a52.so")
    fi

    # Check 6: Is WirePlumber running?
    local uid
    uid=$(id -u "$REAL_USER")
    if ! sudo -u "$REAL_USER" env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" systemctl --user is-active wireplumber 2>/dev/null | grep -q "active"; then
        issues+=("WirePlumber service is not active")
    fi

    # Check 7: Is the udev rule in place?
    if ! [[ -f "$AC3_UDEV_RULE" ]]; then
        issues+=("Udev rule $AC3_UDEV_RULE not found")
    fi

    # Check 8: Is the WirePlumber config in place?
    if ! [[ -f "$AC3_WP_CONF" ]]; then
        issues+=("WirePlumber config $AC3_WP_CONF not found")
    fi

    # Check 9: Is the bc250-hdmi-ac3.conf profile set present?
    if ! [[ -f /usr/share/alsa-card-profile/mixer/profile-sets/bc250-hdmi-ac3.conf ]]; then
        issues+=("bc250-hdmi-ac3.conf profile set not found in /usr/share/alsa-card-profile/mixer/profile-sets/")
    fi

    # Check 10: Check receiver connection
    local display_connected
    display_connected=$(cat /sys/class/drm/card*/status 2>/dev/null | grep -c "connected" || echo "0")
    if [[ "$display_connected" -eq 0 ]]; then
        issues+=("No connected display detected in /sys/class/drm/")
    fi

    # Report findings
    echo ""
    if (( ${#issues[@]} == 0 )); then
        print_info "All checks passed — configuration looks correct."
        print_info "The issue may be on the receiver/TV side:"
        echo ""
        echo -e "    ${DIM}- Verify your receiver is set to the correct HDMI input${RESET}"
        echo -e "    ${DIM}- Check that eARC is enabled in your TV settings${RESET}"
        echo -e "    ${DIM}- Try power-cycling the receiver${RESET}"
        echo -e "    ${DIM}- Some TVs need 'Audio Format' set to 'Auto' or 'Bitstream' in their audio settings${RESET}"
        echo -e "    ${DIM}- Make sure the TV is not forcing PCM output${RESET}"
    else
        print_error "Found ${#issues[@]} issue(s):"
        for issue in "${issues[@]}"; do
            echo -e "    ${RED}- $issue${RESET}"
        done
    fi

    # Generate diagnostic log
    echo ""
    ac3_generate_diagnostic_log "$card_name" "$ac3_sink" "$active_profile" issues[@]

    echo ""
    if confirm "Would you like to revert AC-3 Surround Encoding and restore HDMI stereo?"; then
        run_revert_ac3_surround
    else
        print_info "AC-3 Surround Encoding remains installed."
        print_info "You can revert later from the menu (option 13R) or re-run the test."
    fi
}

ac3_generate_diagnostic_log() {
    local card_name="$1" ac3_sink="$2" active_profile="$3"
    local -n diag_issues="$4"
    local logfile="$LOG_DIR/bc250-ac3-diagnostic-$(date +%Y%m%d-%H%M%S).log"

    {
        echo "BC-250 SteamOS Real Toolkit — AC-3 Surround Diagnostic Report"
        echo "Generated   : $(date)"
        echo "Toolkit     : $TOOLKIT_VERSION"
        echo "Option      : 13 (Install AC-3 Surround Encoding)"
        echo ""
        echo "== Operating System =="
        [[ -f /etc/os-release ]] && cat /etc/os-release || echo "Unknown"
        echo ""
        echo "== Kernel =="
        uname -r
        uname -a
        echo ""
        echo "== Build Info =="
        echo "Kernel build: $(uname -v 2>/dev/null || echo 'N/A')"
        echo "GCC: $(gcc --version 2>/dev/null | head -1 || echo 'N/A')"
        echo ""

        echo "== Audio Card / PipeWire / WirePlumber (user session) =="
        local uid
        uid=$(id -u "$REAL_USER")
        sudo -u "$REAL_USER" env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" bash "$AC3_USER_SCRIPT" diag 2>/dev/null || echo "N/A"
        echo ""
        echo "== Active Profile =="
        echo "Card: $card_name"
        echo "Profile: ${active_profile:-unknown}"
        echo ""
        echo "== ALSA HDMI Device Status =="
        cat /proc/asound/card0/pcm3p/sub0/status 2>/dev/null || echo "Device not accessible"
        echo ""
        cat /proc/asound/card0/pcm3p/sub0/hw_params 2>/dev/null || echo "No hw_params (device not open)"
        echo ""
        echo "== Udev Rule =="
        [[ -f "$AC3_UDEV_RULE" ]] && cat "$AC3_UDEV_RULE" || echo "Not installed"
        echo ""
        echo "== WirePlumber AC-3 Config =="
        [[ -f "$AC3_WP_CONF" ]] && cat "$AC3_WP_CONF" || echo "Not installed"
        echo ""
        echo "== bc250-hdmi-ac3.conf Profile Set =="
        [[ -f /usr/share/alsa-card-profile/mixer/profile-sets/bc250-hdmi-ac3.conf ]] && \
            head -30 /usr/share/alsa-card-profile/mixer/profile-sets/bc250-hdmi-ac3.conf || \
            echo "Not found"
        echo ""
        echo "== a52 Plugin =="
        ls -la /usr/lib/alsa-lib/libasound_module_pcm_a52.so 2>/dev/null || echo "Not found"
        echo ""
        echo "== ffmpeg/libavcodec =="
        ldconfig -p 2>/dev/null | grep libavcodec || echo "libavcodec not found"
        echo ""
        echo "== Display/Connection =="
        for f in /sys/class/drm/card*/status; do
            [[ -f "$f" ]] && echo "$(basename "$(dirname "$f")"): $(cat "$f")"
        done 2>/dev/null || echo "N/A"
        echo ""
        echo "== Diagnosis Issues =="
        if (( ${#diag_issues[@]} > 0 )); then
            for issue in "${diag_issues[@]}"; do
                echo "  - $issue"
            done
        else
            echo "  (no issues detected by auto-diagnosis)"
        fi
        echo ""
        echo "== Recent dmesg (audio/HDMI related, last 30) =="
        dmesg 2>/dev/null | grep -i "hdmi\|audio\|snd\|hda\|drm" | tail -30 || echo "dmesg not accessible"
    } > "$logfile" 2>/dev/null

    chown "$REAL_USER":"$REAL_USER" "$logfile" 2>/dev/null || true

    # Copy to Desktop if available
    local desktop_dir
    desktop_dir="$(sudo -u "$REAL_USER" xdg-user-dir DESKTOP 2>/dev/null || echo "")"
    [[ -n "$desktop_dir" ]] || desktop_dir="${REAL_HOME}/Desktop"
    if [[ -d "$desktop_dir" ]]; then
        local desktop_log="$desktop_dir/$(basename "$logfile")"
        if cp -f "$logfile" "$desktop_log" 2>/dev/null; then
            chown "$REAL_USER":"$REAL_USER" "$desktop_log" 2>/dev/null || true
            print_info "Diagnostic log copied to Desktop: ${BOLD}${desktop_log}${RESET}"
        fi
    fi

    print_info "Diagnostic log saved to: ${BOLD}${logfile}${RESET}"
    echo ""
    print_info "Please share this log when reporting the issue:"
    print_info "  Discord: BC-250 community channel"
    print_info "  GitHub:  ${CYAN}https://github.com/rpf16rj/bc250-steamos-real-toolkit/issues/new${RESET}"
}

run_revert_ac3_surround() {
    print_step "R-AC3" "Revert HDMI AC-3 Surround Encoding"

    if ! ac3_surround_installed && ! ac3_profile_active; then
        print_info "AC-3 Surround Encoding is not installed — nothing to revert."
        return 0
    fi

    if ! ac3_surround_installed && ac3_profile_active; then
        print_info "Config files not found, but AC-3 profile is still active — will revert profile."
    fi

    if ! confirm "This will restore the default HDMI stereo profile. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    # Remove udev rule
    local was_steamos=0
    if is_steamos; then
        was_steamos=1
        steamos-readonly disable || true
    fi
    rm -f "$AC3_UDEV_RULE"
    udevadm control --reload-rules 2>/dev/null || true
    udevadm trigger /sys/class/sound/card0 2>/dev/null || true
    # Remove our tuned AC-3 profile set and user config leftovers
    rm -f /usr/share/alsa-card-profile/mixer/profile-sets/bc250-hdmi-ac3.conf 2>/dev/null || true
    rm -f /etc/alsa/conf.d/62-bc250-ac3.conf 2>/dev/null || true
    rm -f /etc/alsa/conf.d/62-bc250-a52-stereo.conf 2>/dev/null || true
    rm -f "$REAL_HOME/.config/wireplumber/wireplumber.conf.d/surround-profile.conf" 2>/dev/null || true
    rm -f "$REAL_HOME/.config/wireplumber/wireplumber.conf.d/ac3-profile.conf" 2>/dev/null || true
    if (( was_steamos )); then
        steamos-readonly enable || true
    fi

    # Remove WirePlumber config, restart WP, restore stereo profile
    # (runs as real user to access PipeWire)
    print_info "Reverting WirePlumber config and restoring HDMI stereo profile..."
    local uid
    uid=$(id -u "$REAL_USER")
    local revert_output
    revert_output=$(sudo -u "$REAL_USER" env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" bash "$AC3_USER_SCRIPT" revert 2>&1 || true)
    echo "$revert_output" | grep -v "^REVERTED$" || true

    print_success "AC-3 Surround Encoding reverted. HDMI stereo profile restored."
}

DUAL_AUDIO_DIR="$SCRIPT_DIR/external/bc250-dual-audio"
DUAL_AUDIO_WP_VERSION="0.5.17"

dual_audio_wp_version_ok() {
    local ver
    ver=$(wireplumber --version 2>/dev/null | grep -Eo '0\.5\.[0-9]+' | head -1 || true)
    [[ "$ver" == "$DUAL_AUDIO_WP_VERSION" ]]
}

dual_audio_installed() {
    [[ -f /etc/alsa/conf.d/61-bc250-a52.conf ]] && \
    [[ -f "$REAL_HOME/.config/wireplumber/wireplumber.conf.d/50-bc250-audio.conf" ]] && \
    [[ -f "$REAL_HOME/.config/pipewire/pipewire.conf.d/60-bc250-ac3-output.conf" ]] && \
    [[ -f /usr/local/share/wireplumber/scripts/90-bc250-audio-mode.lua ]]
}

dual_audio_ensure_wireplumber() {
    dual_audio_wp_version_ok && return 0
    local cur=$(wireplumber --version 2>/dev/null | grep -Eo '0\.5\.[0-9]+' | head -1 || echo unknown)
    print_info "WirePlumber ${cur} detected; dual-audio requires ${DUAL_AUDIO_WP_VERSION}."
    local d="$DUAL_AUDIO_DIR/deps"
    local wp="$d/wireplumber-${DUAL_AUDIO_WP_VERSION}-1-x86_64.pkg.tar.zst"
    local lwp="$d/libwireplumber-${DUAL_AUDIO_WP_VERSION}-1-x86_64.pkg.tar.zst"
    [[ -f "$wp" && -f "$lwp" ]] || { print_error "WP ${DUAL_AUDIO_WP_VERSION} packages not found in ${d}."; return 1; }
    confirm "Install WirePlumber ${DUAL_AUDIO_WP_VERSION}?" || { print_info "Cancelled."; return 1; }
    local was=0; is_steamos && { was=1; steamos-readonly disable || { print_error "Cannot disable RO."; return 1; }; }
    run_with_retry "sudo LC_ALL=C pacman -U --noconfirm --overwrite '*' '$lwp' '$wp'" "WirePlumber ${DUAL_AUDIO_WP_VERSION} packages" || {
        (( was )) && steamos-readonly enable || true
        print_error "Failed to install WP ${DUAL_AUDIO_WP_VERSION}."; return 1; }
    (( was )) && steamos-readonly enable || true
    dual_audio_wp_version_ok || { print_error "WP version check failed post-install."; return 1; }
    print_success "WirePlumber ${DUAL_AUDIO_WP_VERSION} installed."
}

install_dual_audio() {
    print_step "DUAL-AUDIO" "Installing BC-250 Dual-Output Audio (MastaG v0.15+v0.17)"
    echo -e "  ${DIM}  Native HDMI/DP + Dolby Digital 5.1 (AC3 640 kbps)${RESET}"
    echo ""
    dual_audio_installed && { print_info "Already installed."; return 0; }
    dual_audio_ensure_wireplumber || return 1
    ac3_surround_installed && { print_info "Old AC-3 detected; reverting..."; run_revert_ac3_surround || true; }
    # Check and install dependencies (pipewire-tools for wp-metadata/pw-metadata)
    print_info "Checking dependencies (pipewire-tools)..."
    local missing=()
    command -v pw-metadata >/dev/null 2>&1 || missing+=("pipewire-tools")
    if (( ${#missing[@]} > 0 )); then
        print_info "Installing missing dependencies: ${missing[*]}"
        local was_deps=0; is_steamos && { was_deps=1; steamos-readonly disable || { print_error "Could not disable read-only mode."; return 1; }; }
        if ! run_with_retry "pacman -S --needed --noconfirm ${missing[*]}" "Dual Audio dependencies"; then
            print_error "Failed to install dependencies: ${missing[*]}"
            (( was_deps )) && steamos-readonly enable || true
            return 1
        fi
        (( was_deps )) && steamos-readonly enable || true
    else
        print_info "All dependencies already installed."
    fi
    confirm "Install dual-output audio?" || { print_info "Cancelled."; return 0; }
    local was=0; is_steamos && { was=1; steamos-readonly disable || return 1; }
    sudo install -d -m 0755 /etc/alsa/conf.d
    sudo install -d -m 0755 /usr/local/share/wireplumber/scripts/monitors
    sudo install -m 0644 "$DUAL_AUDIO_DIR/etc/alsa/conf.d/61-bc250-a52.conf" /etc/alsa/conf.d/61-bc250-a52.conf
    sudo install -m 0644 "$DUAL_AUDIO_DIR/usr/local/share/wireplumber/scripts/90-bc250-audio-mode.lua" /usr/local/share/wireplumber/scripts/90-bc250-audio-mode.lua
    sudo install -m 0644 "$DUAL_AUDIO_DIR/usr/local/share/wireplumber/scripts/monitors/alsa.lua" /usr/local/share/wireplumber/scripts/monitors/alsa.lua
    # Remove leftover EAC3 backend from previous v0.12/v0.13 install (v0.14 removed E-AC-3)
    sudo rm -f /usr/local/libexec/bc250-eac3-backend /usr/local/libexec/bc250-pipe-size
    sudo rm -f /etc/systemd/user/bc250-eac3-backend.service
    rm -f "${XDG_RUNTIME_DIR:-/run/user/$(id -u "$REAL_USER")}/bc250-eac3-768.pcm" \
          "${XDG_RUNTIME_DIR:-/run/user/$(id -u "$REAL_USER")}/bc250-eac3.pcm" 2>/dev/null || true
    (( was )) && steamos-readonly enable || true
    # WirePlumber and PipeWire user configs go in ~/.config — /etc/ paths are
    # volatile on SteamOS (symlinked to /run/ or restored to stock on reboot).
    install -d -m 0755 "$REAL_HOME/.config/wireplumber/wireplumber.conf.d"
    install -d -m 0755 "$REAL_HOME/.config/pipewire/pipewire.conf.d"
    install -m 0644 "$DUAL_AUDIO_DIR/etc/wireplumber/wireplumber.conf.d/50-bc250-audio.conf" "$REAL_HOME/.config/wireplumber/wireplumber.conf.d/50-bc250-audio.conf"
    install -m 0644 "$DUAL_AUDIO_DIR/etc/pipewire/pipewire.conf.d/60-bc250-ac3-output.conf" "$REAL_HOME/.config/pipewire/pipewire.conf.d/60-bc250-ac3-output.conf"
    chown -R "$REAL_USER":"$REAL_USER" "$REAL_HOME/.config/wireplumber" "$REAL_HOME/.config/pipewire" 2>/dev/null || true
    rm -f "$REAL_HOME/.config/wireplumber/wireplumber.conf.d/50-bc250-ac3.conf" 2>/dev/null || true
    rm -f "$REAL_HOME/.config/wireplumber/wireplumber.conf.d/ac3-profile.conf" 2>/dev/null || true
    rm -f "$REAL_HOME/.config/wireplumber/wireplumber.conf.d/surround-profile.conf" 2>/dev/null || true
    rm -f "$REAL_HOME/.config/pipewire/pipewire.conf.d/ac3-sink.conf" 2>/dev/null || true
    # Remove AC-3 profile sets (stock hdmi-ac3.conf + our bc250-hdmi-ac3.conf)
    if [[ -f /usr/share/alsa-card-profile/mixer/profile-sets/hdmi-ac3.conf ]] || \
       [[ -f /usr/share/alsa-card-profile/mixer/profile-sets/bc250-hdmi-ac3.conf ]]; then
        local was2=0; is_steamos && { was2=1; steamos-readonly disable || true; }
        sudo rm -f /usr/share/alsa-card-profile/mixer/profile-sets/hdmi-ac3.conf \
                  /usr/share/alsa-card-profile/mixer/profile-sets/bc250-hdmi-ac3.conf
        (( was2 )) && steamos-readonly enable || true
    fi
    local uid=$(id -u "$REAL_USER")
    sudo -u "$REAL_USER" env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" systemctl --user daemon-reload 2>/dev/null || true
    sudo -u "$REAL_USER" env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" systemctl --user disable --now bc250-eac3-backend.service 2>/dev/null || true
    sudo -u "$REAL_USER" env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" systemctl --user restart pipewire pipewire-pulse wireplumber 2>/dev/null || true
    sleep 4
    print_success "Dual-output audio v0.15+v0.17 installed! Reboot before use."
}

run_revert_dual_audio() {
    print_step "R-DUAL" "Revert BC-250 Dual-Output Audio"
    dual_audio_installed || { print_info "Not installed."; return 0; }
    confirm "Remove dual-output audio?" || { print_info "Cancelled."; return 0; }
    local uid=$(id -u "$REAL_USER")
    sudo -u "$REAL_USER" env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" systemctl --user disable --now bc250-eac3-backend.service 2>/dev/null || true
    local was=0; is_steamos && { was=1; steamos-readonly disable || return 1; }
    sudo rm -f /etc/alsa/conf.d/61-bc250-a52.conf
    sudo rm -f /usr/local/share/wireplumber/scripts/90-bc250-audio-mode.lua
    sudo rm -f /usr/local/share/wireplumber/scripts/monitors/alsa.lua
    sudo rm -f /usr/local/libexec/bc250-eac3-backend /usr/local/libexec/bc250-pipe-size
    sudo rm -f /etc/systemd/user/bc250-eac3-backend.service
    rm -f "${XDG_RUNTIME_DIR:-/run/user/$(id -u "$REAL_USER")}/bc250-eac3-768.pcm" \
          "${XDG_RUNTIME_DIR:-/run/user/$(id -u "$REAL_USER")}/bc250-eac3.pcm" 2>/dev/null || true

    # Restore stock SteamOS WirePlumber (0.5.15) if dual audio had replaced it
    local wp_ver
    wp_ver=$(wireplumber --version 2>/dev/null | grep -Eo '0\.5\.[0-9]+' | head -1 || true)
    if [[ "$wp_ver" != "0.5.15" ]]; then
        print_info "Restoring stock SteamOS WirePlumber 0.5.15 (was ${wp_ver:-unknown})..."
        if ! run_with_retry "pacman -S --noconfirm --overwrite '*' wireplumber libwireplumber" "stock WirePlumber restore"; then
            print_error "Failed to restore stock WirePlumber. Run: sudo pacman -S wireplumber libwireplumber"
        else
            print_success "Stock WirePlumber restored."
        fi
    fi

    # Restore hdmi-ac3.conf profile set (removed by dual audio install)
    if [[ ! -f /usr/share/alsa-card-profile/mixer/profile-sets/hdmi-ac3.conf ]]; then
        print_info "Restoring hdmi-ac3.conf profile set..."
        run_with_retry "pacman -S --noconfirm --overwrite '*' alsa-card-profiles" "alsa-card-profiles restore" || \
            print_error "Failed to restore alsa-card-profiles. Run: sudo pacman -S alsa-card-profiles"
    fi

    (( was )) && steamos-readonly enable || true
    rm -f "$REAL_HOME/.config/wireplumber/wireplumber.conf.d/50-bc250-audio.conf" 2>/dev/null || true
    rm -f "$REAL_HOME/.config/pipewire/pipewire.conf.d/60-bc250-ac3-output.conf" 2>/dev/null || true
    sudo -u "$REAL_USER" env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" systemctl --user daemon-reload 2>/dev/null || true
    sudo -u "$REAL_USER" env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" systemctl --user restart pipewire pipewire-pulse wireplumber 2>/dev/null || true
    print_success "Dual-output audio reverted. Reboot to apply."
}

# ---------------------------------------------------------------------------
# FSR4 Proton (MastaG pre-built packages — extracted to home partition)
# ---------------------------------------------------------------------------
MASTAG_REPO_URL="https://github.com/MastaG/linux-cachyos-bc250/releases/download/repo"
MASTAG_REPO_NAME="bc250-cachyos"
MASTAG_PROTON_PACKAGES=("protonge-latest-bc250" "proton-cachyos-native-bc250" "proton-cachyos-slr-bc250")
# STEAM_COMPAT_DIR is set in derive_home_state_paths() (top of file) so it
# can be re-derived for the real user when running as root.

fsr4_proton_installed() {
    [[ -f "$STEAM_COMPAT_DIR/.bc250-fsr4-marker" ]] && \
        [[ -s "$STEAM_COMPAT_DIR/.bc250-fsr4-marker" ]]
}

fsr4_proton_installed_pkgs() {
    if [[ -f "$STEAM_COMPAT_DIR/.bc250-fsr4-marker" ]]; then
        cut -d: -f1 "$STEAM_COMPAT_DIR/.bc250-fsr4-marker"
        return 0
    fi
    return 1
}

fsr4_proton_installed_toolnames() {
    if [[ -f "$STEAM_COMPAT_DIR/.bc250-fsr4-marker" ]]; then
        cut -d: -f2 "$STEAM_COMPAT_DIR/.bc250-fsr4-marker"
        return 0
    fi
    return 1
}

fsr4_proton_is_pkg_installed() {
    local pkg="$1"
    [[ -f "$STEAM_COMPAT_DIR/.bc250-fsr4-marker" ]] && \
        grep -q "^${pkg}:" "$STEAM_COMPAT_DIR/.bc250-fsr4-marker"
}

fsr4_proton_marker_add() {
    local pkg="$1" tool="$2"
    local marker="$STEAM_COMPAT_DIR/.bc250-fsr4-marker"
    fsr4_proton_is_pkg_installed "$pkg" && \
        sed -i "/^${pkg}:/d" "$marker" 2>/dev/null
    echo "${pkg}:${tool}" >> "$marker"
}

fsr4_proton_marker_remove() {
    local pkg="$1"
    local marker="$STEAM_COMPAT_DIR/.bc250-fsr4-marker"
    sed -i "/^${pkg}:/d" "$marker" 2>/dev/null
    [[ -s "$marker" ]] || rm -f "$marker"
}

_MASTAG_REPO_ADDED_BY_US=0

_mastag_repo_add() {
    if grep -q "^\[${MASTAG_REPO_NAME}\]" /etc/pacman.conf 2>/dev/null; then
        return 0
    fi
    cat >> /etc/pacman.conf <<EOF

[${MASTAG_REPO_NAME}]
SigLevel = Optional TrustAll
Server = ${MASTAG_REPO_URL}
EOF
    _MASTAG_REPO_ADDED_BY_US=1
}

_mastag_repo_remove() {
    (( _MASTAG_REPO_ADDED_BY_US )) || return 0
    sed -i "/^\[${MASTAG_REPO_NAME}\]$/,/^Server = ${MASTAG_REPO_URL//\//\\/}$/d" /etc/pacman.conf 2>/dev/null || true
    sed -i '/^$/{ N; /^\n$/d }' /etc/pacman.conf 2>/dev/null || true
    _MASTAG_REPO_ADDED_BY_US=0
}

_fsr4_download_and_install() {
    local proton_pkg="$1"
    local dl_dir="${REAL_HOME}/.cache/bc250-fsr4-download"
    mkdir -p "$dl_dir"

    print_info "Downloading ${proton_pkg} to ${dl_dir}..."
    if ! run_with_retry "pacman -Sw --noconfirm --cachedir '$dl_dir' '$proton_pkg'" "Proton package download"; then
        print_error "Failed to download ${proton_pkg}."
        rm -rf "$dl_dir"
        return 1
    fi

    local pkg_file
    pkg_file=$(find "$dl_dir" -name "${proton_pkg}-*.pkg.tar.zst" -type f | head -1)
    if [[ -z "$pkg_file" ]]; then
        rm -rf "$dl_dir"
        print_error "Downloaded package file not found."
        return 1
    fi

    local extract_dir="${dl_dir}/extracted"
    mkdir -p "$extract_dir"
    print_info "Extracting package..."
    if ! tar -x --use-compress-program=zstd -f "$pkg_file" -C "$extract_dir" 2>&1 | tail -5; then
        rm -rf "$dl_dir"
        print_error "Failed to extract package."
        return 1
    fi

    local tool_src
    tool_src=$(find "$extract_dir" -mindepth 4 -maxdepth 4 -type d -path "*/compatibilitytools.d/*" | head -1)
    if [[ -z "$tool_src" ]]; then
        tool_src=$(find "$extract_dir" -type d -name "compatibilitytools.d" | head -1)
        if [[ -n "$tool_src" ]]; then
            tool_src=$(find "$tool_src" -mindepth 1 -maxdepth 1 -type d | head -1)
        fi
    fi
    if [[ -z "$tool_src" ]]; then
        rm -rf "$dl_dir"
        print_error "Could not find compatibility tool directory in package."
        return 1
    fi

    local tool_name
    tool_name=$(basename "$tool_src")

    mkdir -p "$STEAM_COMPAT_DIR"
    print_info "Installing ${tool_name} to ${STEAM_COMPAT_DIR}..."
    if [[ -d "$STEAM_COMPAT_DIR/$tool_name" ]]; then
        rm -rf "$STEAM_COMPAT_DIR/$tool_name"
    fi
    if ! cp -a "$tool_src" "$STEAM_COMPAT_DIR/"; then
        rm -rf "$dl_dir"
        print_error "Failed to copy compatibility tool to ${STEAM_COMPAT_DIR}."
        return 1
    fi

    fsr4_proton_marker_add "$proton_pkg" "$tool_name"
    rm -rf "$dl_dir"
    print_success "Installed: ${tool_name}"
    return 0
}

install_fsr4_proton() {
    print_step "FSR4" "Install FSR4-capable Proton (MastaG pre-built)"
    echo -e "  ${DIM}  Pre-built Proton with OptiScaler + FSR4 provider + pinned config${RESET}"
    echo -e "  ${DIM}  Requires patched Mesa/RADV from this toolkit (Combined Fix or GFX1013 Fix)${RESET}"
    echo -e "  ${DIM}  Installs to home partition (SteamOS root is too small for 1.6 GB Proton)${RESET}"
    echo ""

    # Check prerequisites — patched RADV must be installed
    if ! grep -q "VK_DRIVER_FILES" /etc/environment 2>/dev/null || \
       ! grep -q "bc250-gfx1013" /etc/environment 2>/dev/null; then
        print_error "Patched Mesa/RADV not found. Install the Combined Fix or GFX1013 Fix first."
        print_info "FSR4 requires the patched RADV driver with FSR4 support."
        return 1
    fi

    # Show installed variants
    if fsr4_proton_installed; then
        print_info "Already installed: $(fsr4_proton_installed_pkgs | tr '\n' ' ')"
        echo ""
    fi

    echo -e "  ${CYAN}Choose Proton variant:${RESET}"
    echo -e "  ${DIM}  1) protonge-latest-bc250 (GE-Proton + FSR4) — tracks new GE releases${RESET}"
    echo -e "  ${DIM}  2) proton-cachyos-native-bc250 (CachyOS native Proton + FSR4) — fastest, no runtime${RESET}"
    echo -e "  ${DIM}  3) proton-cachyos-slr-bc250 (CachyOS Proton in SLR + FSR4) — for anti-cheat games${RESET}"
    echo -e "  ${DIM}  4) Install Decky plugin only (copy FSR4 launch options to Quick Access Menu)${RESET}"
    echo -e "  ${DIM}  A) Install ALL Proton variants${RESET}"
    echo ""
    local proton_choice
    read -rp "  Select [1-4, A] (default A): " proton_choice
    local -a pkg_list=()
    case "${proton_choice^^}" in
        1) pkg_list=("protonge-latest-bc250") ;;
        2) pkg_list=("proton-cachyos-native-bc250") ;;
        3) pkg_list=("proton-cachyos-slr-bc250") ;;
        4) install_fsr4_launch_options_plugin; return 0 ;;
        *) pkg_list=("${MASTAG_PROTON_PACKAGES[@]}") ;;
    esac
    echo ""

    # Check and install dependencies
    print_info "Checking dependencies..."
    local missing=()
    command -v curl >/dev/null 2>&1 || missing+=("curl")
    command -v tar >/dev/null 2>&1 || missing+=("tar")
    command -v zstd >/dev/null 2>&1 || missing+=("zstd")
    if (( ${#missing[@]} > 0 )); then
        print_info "Installing missing dependencies: ${missing[*]}"
        local was_deps=0; is_steamos && { was_deps=1; steamos-readonly disable || { print_error "Could not disable read-only mode."; return 1; }; }
        if ! run_with_retry "pacman -S --needed --noconfirm ${missing[*]}" "FSR4 Proton dependencies"; then
            print_error "Failed to install dependencies: ${missing[*]}"
            (( was_deps )) && steamos-readonly enable || true
            return 1
        fi
        (( was_deps )) && steamos-readonly enable || true
    else
        print_info "All dependencies already installed."
    fi

    # Check free space on home (need ~2 GB per variant, ~5 GB for all)
    local home_free_mb needed_mb
    home_free_mb=$(df --output=avail -m /home 2>/dev/null | tail -1 | tr -d ' ')
    needed_mb=$(( 2500 * ${#pkg_list[@]} ))
    if [[ -n "$home_free_mb" ]] && (( home_free_mb < needed_mb )); then
        print_error "Only ${home_free_mb}MB free on /home — need at least ${needed_mb} MB for ${#pkg_list[@]} variant(s)."
        return 1
    fi

    local total_label
    (( ${#pkg_list[@]} > 1 )) && total_label="ALL ${#pkg_list[@]} variants" || total_label="${pkg_list[0]}"
    if ! confirm "Install ${total_label} (~615 MB download each, ~1.6 GB installed each to /home)?"; then
        print_info "Cancelled."
        return 0
    fi

    # Disable read-only if SteamOS (needed to add temp repo to pacman.conf)
    local was=0; is_steamos && { was=1; steamos-readonly disable || return 1; }

    # Add MastaG repo temporarily and sync
    _mastag_repo_add
    print_info "Syncing MastaG repository..."
    if ! run_with_retry "pacman -Sy --noconfirm" "MastaG repo sync"; then
        _mastag_repo_remove
        (( was )) && steamos-readonly enable || true
        print_error "Failed to sync MastaG repository."
        return 1
    fi

    local pkg installed_tools=""
    for pkg in "${pkg_list[@]}"; do
        echo ""
        print_info "Processing ${pkg}..."
        if _fsr4_download_and_install "$pkg"; then
            installed_tools+="$(grep "^${pkg}:" "$STEAM_COMPAT_DIR/.bc250-fsr4-marker" | cut -d: -f2) "
        else
            print_error "Failed to install ${pkg}, continuing with remaining variants..."
        fi
    done

    # Remove the temporary repo and restore read-only
    _mastag_repo_remove
    LC_ALL=C pacman -Sy --noconfirm 2>/dev/null || true
    (( was )) && steamos-readonly enable || true

    if [[ -z "$installed_tools" ]]; then
        print_error "No variants were installed successfully."
        return 1
    fi

    echo ""
    print_success "FSR4 Proton installed: ${installed_tools}"
    echo ""
    echo -e "  ${BOLD}${CYAN}Next steps:${RESET}"
    echo -e "  ${DIM}  1. Restart Steam${RESET}"
    echo -e "  ${DIM}  2. In game Properties → Compatibility, select one of:${RESET}"
    local t
    for t in $installed_tools; do
        echo -e "  ${DIM}     ${t}${RESET}"
    done
    echo -e "  ${DIM}  3. New prefixes default to no upscaling — the OptiScaler menu opens on${RESET}"
    echo -e "  ${DIM}     first launch to pick one; frame-gen ships OFF${RESET}"
    echo ""
    echo -e "  ${BOLD}Launch options (optional, per-game):${RESET}"
    echo -e "  ${DIM}  PROTON_FSR4_UPGRADE=0 %command%            # disable FSR4 upgrade${RESET}"
    echo -e "  ${DIM}  BC250_FSR4_DEBUG=1 %command%               # FSR4 watermark + OptiScaler log${RESET}"
    echo -e "  ${DIM}  RADV_DIRECTMESH=1 %command%                # enable mesh/task shaders${RESET}"
    echo -e "  ${DIM}  PROTON_USE_OPTISCALER=freefg-all %command%          # all 5 upscalers — pick in-game via OptiScaler menu${RESET}"
    echo -e "  ${DIM}  PROTON_USE_OPTISCALER=freefg-hlxfsr4 %command%      # FreeFG 1.4.0 FG + HLX FSR 4 (HelixSR 3.3.0, native Vulkan)${RESET}"
    echo -e "  ${DIM}  PROTON_USE_OPTISCALER=freefg-hlxdlss %command%      # FreeFG FG + HLX DLSS (Model E) upscaler${RESET}"
    echo -e "  ${DIM}  PROTON_USE_OPTISCALER=freefg %command%              # FreeFG FG + FSR4 RC12 upscaler${RESET}"
    echo -e "  ${DIM}  PROTON_USE_OPTISCALER=freefg-hlxdlssk %command%     # HLX DLSS Preset K — sharper, slower, can sparkle${RESET}"
    echo -e "  ${DIM}  PROTON_USE_OPTISCALER=freefg-hlxfsr4full %command%  # full FSR 4.1.2 network — sharper, slower${RESET}"
    echo -e "  ${DIM}  PROTON_USE_OPTISCALER=off %command%                 # no OptiScaler/FSR4 at all${RESET}"
    echo -e "  ${DIM}  PROTON_OPTISCALER_MENU=1 %command%             # re-show the first-launch upscaler/FG menu${RESET}"
    echo -e "  ${DIM}  # persistent defaults live in ~/.config/bc250-fsr4/settings (menu=, default=)${RESET}"
    echo -e "  ${DIM}  BC250_OPTISCALER_EXTRA=\"FrameGen.Enabled=true\" %command%  # frame-gen (off by default)${RESET}"
    echo -e "  ${DIM}  PROTON_OPTISCALER_NAME=dxgi.dll %command%  # fix for games shipping own winmm.dll${RESET}"
    echo -e "  ${DIM}  Old variant names (helixsr, fsr411f, signed, ...) still work — auto-aliased.${RESET}"
    echo -e "  ${DIM}  BC250_OPTISCALER_EXTRA=\"Spoofing.Dxgi=true\" %command%  # enable DLSS+Reflex via OptiScaler${RESET}"
    echo -e "  ${DIM}  BC250_OPTISCALER_EXTRA=\"Spoofing.Dxgi=true;Spoofing.Registry=true\" %command%${RESET}"
    echo -e "  ${DIM}  BC250_OPTISCALER_EXTRA=... %command%        # per-game OptiScaler overrides${RESET}"
    echo ""
    echo -e "  ${YELLOW}Note:${RESET} Do NOT use PROTON_DLSS_UPGRADE, PROTON_XESS_UPGRADE, etc."
    echo -e "  — the pinned manifest does not ship those, and they will prevent the game from starting."
    echo -e "  ${YELLOW}Anti-cheat:${RESET} FSR4/OptiScaler auto-disable on EAC/BattlEye detection."
    echo -e "  For manual override: PROTON_FSR4_UPGRADE=0 %command% or BC250_FSR4_IGNORE_ANTICHEAT=1"
    echo -e "  ${YELLOW}DLSS spoof:${RESET} BC250_OPTISCALER_EXTRA=\"Spoofing.Dxgi=true\" makes games offer DLSS/Reflex"
    echo -e "  which OptiScaler translates to FSR4. Add Spoofing.Registry=true if game warns about GPU/driver."
    echo ""
}

revert_fsr4_proton() {
    print_step "R-FSR4" "Revert FSR4-capable Proton"
    if ! fsr4_proton_installed; then
        print_info "No FSR4 Proton variants installed."
        return 0
    fi

    local installed_pkgs installed_tools
    installed_pkgs=$(fsr4_proton_installed_pkgs)
    installed_tools=$(fsr4_proton_installed_toolnames)

    echo -e "  ${CYAN}Installed variants:${RESET}"
    local i=1
    local pkg tool
    while IFS= read -r pkg && IFS= read -r tool <&3; do
        echo -e "  ${DIM}  ${i}) ${pkg} (${tool})${RESET}"
        (( i++ ))
    done <<< "$installed_pkgs" 3<<< "$installed_tools"
    echo -e "  ${DIM}  A) Remove ALL${RESET}"
    echo ""
    local revert_choice
    read -rp "  Select [1-$((i-1)), A] (default A): " revert_choice

    local -a remove_pkgs=()
    if [[ "${revert_choice^^}" == "A" || -z "$revert_choice" ]]; then
        mapfile -t remove_pkgs <<< "$installed_pkgs"
    else
        local idx=$((revert_choice - 1))
        local -a all_pkgs=()
        mapfile -t all_pkgs <<< "$installed_pkgs"
        if (( idx >= 0 && idx < ${#all_pkgs[@]} )); then
            remove_pkgs=("${all_pkgs[$idx]}")
        else
            print_error "Invalid selection."
            return 1
        fi
    fi

    confirm "Remove ${#remove_pkgs[@]} variant(s)?" || { print_info "Cancelled."; return 0; }

    local pkg tool
    for pkg in "${remove_pkgs[@]}"; do
        tool=$(grep "^${pkg}:" "$STEAM_COMPAT_DIR/.bc250-fsr4-marker" | cut -d: -f2)
        if [[ -n "$tool" && -d "$STEAM_COMPAT_DIR/$tool" ]]; then
            print_info "Removing ${tool} from ${STEAM_COMPAT_DIR}..."
            rm -rf "$STEAM_COMPAT_DIR/$tool"
        fi
        fsr4_proton_marker_remove "$pkg"
        print_success "Removed: ${tool}"
    done

    print_info "Restart Steam to apply."
}

# Tries to install a prebuilt patched Mesa tarball from the rolling `prebuilt`
# GitHub release instead of compiling. Requires an exact match of Mesa
# version + toolkit VERSION + mesh mode + patch-series fingerprint
# (patches=<sha256>), and a host glibc >= the build's
# (glibc is forward-compatible — the manifest stores the minimum). Any
# mismatch returns non-zero and the caller falls back to a local build.
# A Mesa that fails its checks is never installed: a broken RADV would take
# down Game Mode (gamescope needs Vulkan), so the guard stays strict.
# Mesh-mode menu answer -> build-mesa.sh flags. Default (Enter): Mesa main + MastaG's
# current mesa-git series (unpinned); 1 = pinned stable MastaG set; 2 = lonewolf native mesh.
gfx1013_mesh_flag() {
    case "$1" in
        2|n|N|native) print_info "Using native mesh shader mode." >&2; echo "--native-mesh" ;;
        1|m|M|mastag) print_info "Using MastaG mesh shader mode (pinned Mesa)." >&2; echo "--mastag-mesh" ;;
        *) print_info "Using MastaG on Mesa main (git, unpinned)." >&2; echo "--mastag-mesh --mesa-git" ;;
    esac
}

# Builds Mesa with the chosen flags. Mesa main moves every day: when a --mesa-git build
# fails (a MastaG patch that no longer applies, a new build dependency), the pinned
# stable MastaG set is built instead, so the GPU is never left without the patched RADV.
gfx1013_build_mesa() {
    local mesa_dir=$1 mesh_flag=$2
    runuser -u "$REAL_USER" -- bash -c "cd '$mesa_dir' && ./build-mesa.sh ${mesh_flag}" && return 0
    [[ "$mesh_flag" == *--mesa-git* ]] || return 1
    print_warning "Mesa main did not build with MastaG's current series; building the pinned stable MastaG set instead."
    gfx1013_try_mesa_prebuilt "$mesa_dir" "--mastag-mesh" && return 0
    runuser -u "$REAL_USER" -- bash -c "cd '$mesa_dir' && ./build-mesa.sh --mastag-mesh"
}

gfx1013_try_mesa_prebuilt() {
    local mesa_dir=$1 mesh_flag=$2
    [ "${BC250_NO_PREBUILT:-0}" = "1" ] && return 1
    # Mesa main is built from source: no prebuilt matches an unpinned tree.
    [[ "$mesh_flag" == *--mesa-git* ]] && return 1
    command -v curl >/dev/null || return 1
    command -v zstd >/dev/null || return 1
    local version mesa_ver mesh glibc_have asset base dl manifest glibc_need lowest pdir series phash p
    version=$(<"$mesa_dir/VERSION") || return 1
    mesa_ver=$(sed -n 's/^MESA_VERSION=//p' "$mesa_dir/build-mesa.sh" | head -n1)
    # capture ldd fully first — `ldd | head` under pipefail dies on SIGPIPE
    glibc_have=$(ldd --version)
    glibc_have=$(echo "$glibc_have" | grep -oE '[0-9]+\.[0-9]+' | head -n1)
    case "$mesh_flag" in
        *native*) mesh=native; pdir=mesa-native-mesh ;;
        *)        mesh=mastag; pdir=mesa ;;
    esac
    # Patch-series fingerprint — a new patch revision must not reuse a
    # tarball built from the old series. Keep in sync with
    # package-mesa-prebuilt.sh.
    series="$mesa_dir/patches/$pdir/series"
    [ -f "$series" ] || return 1
    phash=$(cd "$mesa_dir/patches/$pdir" && {
        cat "$mesa_dir/build-mesa.sh"
        cat series
        while IFS= read -r p; do
            case "$p" in ''|\#*) continue ;; esac
            cat -- "$p" || return 1
        done < series
    } | sha256sum | cut -c1-16) || return 1
    [ -n "$mesa_ver" ] && [ -n "$glibc_have" ] || return 1

    asset="mesa-${mesa_ver}-bc250.${version}-${mesh}"
    base="https://github.com/rpf16rj/bc250-steamos-real-toolkit/releases/download/prebuilt"

    dl="$mesa_dir/prebuilt-dl"
    mkdir -p "$dl"
    curl -fsSL --max-time 15 -o "$dl/$asset.flags" "$base/$asset.flags" || return 1
    manifest=$(cat "$dl/$asset.flags")
    # exact fields
    [[ "$manifest" == *"mesa=${mesa_ver} "* || "$manifest" == *"mesa=${mesa_ver}" ]] || return 1
    [[ "$manifest" == *"mesh=${mesh} "*  || "$manifest" == *"mesh=${mesh}"  ]] || return 1
    [[ "$manifest" == *"patches=${phash} "* || "$manifest" == *"patches=${phash}" ]] || return 1
    # glibc minimum: need <= have
    glibc_need=$(echo "$manifest" | grep -oE 'glibc=[0-9]+\.[0-9]+' | cut -d= -f2)
    [ -n "$glibc_need" ] || return 1
    lowest=$(printf '%s\n%s\n' "$glibc_need" "$glibc_have" | sort -V)
    lowest=${lowest%%$'\n'*}
    [ "$lowest" = "$glibc_need" ] || return 1

    curl -fsSL --max-time 300 -o "$dl/$asset.tar.zst" "$base/$asset.tar.zst" || return 1
    curl -fsSL --max-time 15 -o "$dl/$asset.tar.zst.sha256" "$base/$asset.tar.zst.sha256" || return 1
    (cd "$dl" && sha256sum -c "$asset.tar.zst.sha256" >/dev/null) || return 1

    print_info "Installing prebuilt Mesa ${mesa_ver} (mesh: ${mesh}) — skipping source build"
    runuser -u "$REAL_USER" -- bash -c "cd '$mesa_dir' && ./install-mesa-prebuilt.sh '$dl/$asset.tar.zst'"
}

gfx1013_ensure_mesa_build_deps() {
    # SteamOS's immutable rootfs strips dev headers and .pc files from many
    # packages to save space, even though pacman's local DB still lists the
    # package as fully installed (owning those paths). Building Mesa from
    # source needs those files back. This function force-reinstalls the
    # packages known to hit this (found empirically building Mesa 26.2 with
    # -Dplatforms=x11,wayland -Dllvm=disabled -Dvulkan-drivers=amd — x11 is
    # required so the RADV ICD gets VK_KHR_xcb_surface/xlib_surface; without
    # it, Proton/Wine games that create their Vulkan surface via XWayland
    # fail to launch even though the compositor session itself is Wayland),
    # so a single `pacman -S --overwrite` pass restores everything without
    # guesswork or repeated failed meson runs.
    local pkgs=(meson ninja python-mako python-packaging python-yaml
                glibc linux-api-headers libdrm wayland wayland-protocols
                libffi systemd-libs libelf zlib zstd expat glslang
                libxcb libx11 libxext libxdamage libxfixes libxrandr
                libxshmfence libxxf86vm libxrender libxau libxdmcp xorgproto
                xcb-util xcb-util-wm xcb-util-keysyms xcb-util-renderutil xcb-util-image
                lib32-glibc lib32-gcc-libs lib32-libdrm lib32-libffi
                lib32-libx11 lib32-libxcb lib32-libxext lib32-libxrandr
                lib32-libxshmfence lib32-libxxf86vm lib32-libxrender
                lib32-libxau lib32-libxdmcp lib32-libxdamage lib32-libxfixes
                lib32-expat lib32-zlib lib32-zstd
                lib32-wayland
                lib32-mesa
                lm_sensors
                libva)
    local need_install=0
    command -v meson >/dev/null 2>&1 || need_install=1
    command -v ninja >/dev/null 2>&1 || need_install=1
    command -v cc >/dev/null 2>&1 || need_install=1
    command -v glslangValidator >/dev/null 2>&1 || need_install=1
    python3 -c "import packaging" 2>/dev/null || need_install=1
    python3 -c "import yaml" 2>/dev/null || need_install=1
    [[ -f /usr/include/stdio.h ]] || need_install=1
    [[ -f /usr/include/linux/errno.h ]] || need_install=1
    [[ -f /usr/lib/pkgconfig/libdrm.pc ]] || need_install=1
    [[ -f /usr/lib/pkgconfig/wayland-client.pc ]] || need_install=1
    [[ -f /usr/lib/pkgconfig/libffi.pc ]] || need_install=1
    [[ -f /usr/lib/pkgconfig/libudev.pc ]] || need_install=1
    [[ -f /usr/include/gelf.h ]] || need_install=1
    [[ -f /usr/lib/pkgconfig/xcb.pc ]] || need_install=1
    [[ -f /usr/lib/pkgconfig/x11.pc ]] || need_install=1
    [[ -f /usr/lib/pkgconfig/xrandr.pc ]] || need_install=1
    [[ -f /usr/lib/pkgconfig/xshmfence.pc ]] || need_install=1
    [[ -f /usr/lib/pkgconfig/zlib.pc ]] || need_install=1
    [[ -f /usr/lib/pkgconfig/libzstd.pc ]] || need_install=1
    [[ -f /usr/lib/pkgconfig/expat.pc ]] || need_install=1
    [[ -f /usr/lib/pkgconfig/wayland-scanner.pc ]] || need_install=1
    [[ -f /usr/include/gnu/stubs-32.h ]] || need_install=1
    [[ -f /usr/lib/pkgconfig/libva.pc ]] || need_install=1

    [[ "$need_install" = 1 ]] || return 0

    local root_free_mb
    root_free_mb=$(df --output=avail -m / 2>/dev/null | tail -1 | tr -d ' ')
    if [[ -n "$root_free_mb" ]] && (( root_free_mb < 300 )); then
        print_info "${YELLOW}Warning:${RESET} only ${root_free_mb}MB free on / — restoring headers may fail if it runs out."
        print_info "If it fails, free space first (e.g. 'sudo pacman -Rns rust' if installed and unused) and retry."
    fi

    print_info "Restoring dev headers/pkgconfig files SteamOS strips from its image (${pkgs[*]})..."
    local was_steamos=0
    if is_steamos; then
        was_steamos=1
        steamos-readonly disable || { print_info "Could not disable read-only mode."; return 1; }
    fi
    local rc=0
    # Use --overwrite '*' to restore files SteamOS stripped from the image.
    # Drop --needed so pacman reinstalls even when the DB thinks the package
    # is already present (the local DB lists the package as fully installed
    # but the actual .pc files and headers were removed from the image).
    run_with_retry "sudo LC_ALL=C pacman -S --noconfirm --overwrite '*' ${pkgs[*]}" "Mesa build deps" || rc=1
    if (( was_steamos )); then
        steamos-readonly enable || true
    fi
    if (( rc != 0 )); then
        return "$rc"
    fi
    # Verify critical .pc files are now present
    local missing_pc=()
    for pc in wayland-client wayland-scanner libudev libdrm libffi zlib libzstd expat; do
        [[ -f "/usr/lib/pkgconfig/${pc}.pc" ]] || missing_pc+=("$pc")
    done
    if (( ${#missing_pc[@]} > 0 )); then
        print_error "Some pkgconfig files are still missing after reinstall: ${missing_pc[*]}"
        print_info "This may happen if the SteamOS image was updated and package versions changed."
        print_info "Try running: sudo pacman -Syu --overwrite '*' ${pkgs[*]}"
        return 1
    fi
    return 0
}

install_gfx1013_fix() {
    print_step "GFX1013" "Installing GFX1013 Compute Queue Fix"

    require_kernel_version || return 1
    kernel_73_guard || return 1

    echo -e "  ${YELLOW}⚠  This rebuilds and replaces amdgpu.ko with a kernel-specific patched module.${RESET}"
    echo -e "  ${YELLOW}⚠  A bad build can leave the machine with no display at boot.${RESET}"
    echo -e "  ${DIM}Fixes GPU compute queue lifecycle on BC-250 for async compute support.${RESET}"
    echo -e "  ${DIM}Includes kernel patches + Mesa/RADV patches for full async compute functionality.${RESET}"
    echo -e "  ${DIM}Kernel: compute GFXOFF guard, PASID TLB fix, KFD runlist flush, TTM guard,${RESET}"
    echo -e "  ${DIM}  widened SMU SCLK range (350-2230 MHz) for userspace governors.${RESET}"
    echo -e "  ${DIM}Mesa: async compute fix, DirectMesh mesh/task shaders (opt-in via RADV_DIRECTMESH=1),${RESET}"
    echo -e "  ${DIM}  FSR4 V3 deferred SDot hybrid (MAD24 chains, dense pre-pass, always active).${RESET}"
    echo -e "  ${DIM}Performance gains of +20-25% in async compute workloads (e.g., Cyberpunk 2077).${RESET}"
    echo ""

    # Mesh shader mode selection
    local mesh_flag=""
    echo -e "  ${CYAN}Mesh Shader Mode:${RESET}"
    echo -e "  ${DIM}  1) MastaG (default): DirectMesh v1.4 mesh+task shaders via RADV_DIRECTMESH=1${RESET}"
    echo -e "  ${DIM}     MESH+TASK, barycentrics, DGC and indexed draws. Opt-in per-game.${RESET}"
    echo -e "  ${DIM}  2) Native (lonewolf): Native MESH only on GFX10, no GFX10.3 spoof${RESET}"
    echo -e "  ${DIM}     MESH always available, no TASK shader support. No env var needed.${RESET}"
    echo -e "  ${DIM}  3) MastaG on Mesa main: today's Mesa git + MastaG's current mesa-git series${RESET}"
    echo -e "  ${DIM}     (DirectMesh, FSR4), unpinned; falls back to 1 if it does not build.${RESET}"
    echo ""
    local mesh_choice
    read -rp "  Select mesh shader mode [1-MastaG/2-Native/3-Mesa main] (default 3): " mesh_choice
    mesh_flag=$(gfx1013_mesh_flag "$mesh_choice")
    echo ""

    if ! confirm "Continue with the GFX1013 compute queue fix?"; then
        print_info "Cancelled."
        return 0
    fi

    fixes_repo_sync || return 1

    local fix_dir="$FIXES_REPO_DIR/bc250-audio-fix"
    if [[ ! -d "$fix_dir" ]]; then
        fail_with_log "bc250-audio-fix directory not found in the fixes repository." "GFX1013 Fix — missing directory"
        return 1
    fi

    print_info "Running patch-driver.sh --gfx1013 (fetch-sources.sh && build.sh --gfx1013 && install.sh)..."
    print_info "This clones the matching Valve kernel source tree and can take several minutes."
    
    print_info "Step 1/5: Prefetching kernel headers..."
    audio_fix_prefetch_headers "$fix_dir"
    
    print_info "Step 2/5: Preparing fetch-sources script..."
    audio_fix_patch_fetch_sources "$fix_dir/fetch-sources.sh" || {
        fail_with_log "Could not prepare the GFX1013 fix dependency fetch script." "GFX1013 Fix — fetch-sources compatibility patch"
        return 1
    }
    
    print_info "Step 3/5: Ensuring mkinitcpio preset..."
    audio_fix_ensure_mkinitcpio_preset
    
    print_info "Step 4/5: Setting permissions and resolving kernel commit..."
    chown -R "$REAL_USER":"$REAL_USER" "$fix_dir"
    local fullsha patch_env=""
    fullsha=$(audio_fix_resolve_fullsha || true)
    if [[ -n "$fullsha" ]]; then
        print_info "Resolved kernel commit ${fullsha:0:12}; passing full SHA to patch-driver.sh."
        patch_env="export FULLSHA='$fullsha';"
    else
        print_info "Could not resolve the short kernel commit locally; patch-driver.sh will use its normal source lookup."
    fi
    
    print_info "Step 5/5: Building and installing kernel module (this may take 5-10 minutes)..."
    [ "${BC250_NO_PREBUILT:-0}" = "1" ] && patch_env="${patch_env}export BC250_NO_PREBUILT=1;"
    if ! runuser -u "$REAL_USER" -- bash -c "cd '$fix_dir' && ${patch_env} ./patch-driver.sh --gfx1013"; then
        fail_with_log "GFX1013 compute queue fix build/install failed. The built-in vermagic/ABI guards refuse to install a mismatched module, so your display driver should be unchanged." "GFX1013 Fix — patch-driver.sh"
        return 1
    fi

    print_info "Kernel patches installed. Now building patched Mesa/RADV..."
    local mesa_dir="$FIXES_REPO_DIR/bc250-gfx1013-fix"
    if [[ ! -d "$mesa_dir" ]]; then
        fail_with_log "bc250-gfx1013-fix directory not found in the fixes repository." "GFX1013 Fix — missing Mesa directory"
        return 1
    fi

    if ! gfx1013_try_mesa_prebuilt "$mesa_dir" "$mesh_flag"; then
        # Check for meson, ninja, and the C build toolchain
        print_info "Step 6/7: Checking for meson/ninja build tools and dev headers..."
        if ! gfx1013_ensure_mesa_build_deps; then
            fail_with_log "Failed to prepare Mesa build dependencies. Please check the log above." "GFX1013 Fix — missing build deps"
            return 1
        fi

        print_info "Step 7/7: Building Mesa/RADV (mesh: ${mesh_flag}) (this may take 10-15 minutes)..."
        if ! gfx1013_build_mesa "$mesa_dir" "$mesh_flag"; then
            fail_with_log "Mesa build failed. Kernel patches are installed, but Mesa/RADV patches were not applied. Async compute may not work correctly." "GFX1013 Fix — build-mesa.sh"
            return 1
        fi
    fi

    print_success "GFX1013 compute queue fix installed! Reboot required."
    # Kernel module was replaced — make sure the GRUB recovery entries exist.
    install_recovery_entries auto || true
    print_info "After reboot, async compute queues are enabled on the BC-250 GPU."
    print_info "Patched Mesa installed to /opt/bc250-gfx1013/"
    print_info "${YELLOW}If anything misbehaves:${RESET} use the Revert option, then reboot."
}

run_revert_gfx1013_fix() {
    print_step "R-GFX1013" "Revert GFX1013 Compute Queue Fix"

    local fix_dir="$FIXES_REPO_DIR/bc250-audio-fix"
    if [[ ! -d "$fix_dir" ]]; then
        print_info "Fixes repository not found locally — nothing to revert."
        return 0
    fi

    if ! confirm "This will restore the stock amdgpu.ko module and remove patched Mesa. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    audio_fix_ensure_mkinitcpio_preset

    if ! (cd "$fix_dir" && ./rollback.sh); then
        fail_with_log "Failed to roll back the GFX1013 compute queue fix." "GFX1013 Fix — rollback.sh"
        return 1
    fi

    # Remove patched Mesa installation
    local mesa_dir="/opt/bc250-gfx1013"
    if [[ -d "$mesa_dir" ]]; then
        print_info "Removing patched Mesa from ${mesa_dir}..."
        sudo rm -rf "$mesa_dir"
    fi

    # Remove VK_DRIVER_FILES from /etc/environment
    local env_file="/etc/environment"
    if [[ -f "$env_file" ]] && grep -q "VK_DRIVER_FILES" "$env_file"; then
        print_info "Removing VK_DRIVER_FILES from ${env_file}..."
        sudo sed -i '/VK_DRIVER_FILES/d' "$env_file"
    fi

    # Remove all GRUB params and modprobe configs added by install_combined_fix
    audio_fix_remove_hpd_debounce_grub_param
    audio_fix_remove_cs_legacy_grub_param
    audio_fix_cleanup_legacy_edid

    print_success "Combined fix fully reverted: stock amdgpu.ko + all GRUB/modprobe configs removed. Reboot to apply."
}

install_combined_fix() {
    print_step "COMBO" "Installing Combined Fix (selectable components)"

    require_kernel_version || return 1

    echo -e "  ${YELLOW}⚠  This rebuilds and replaces amdgpu.ko with a kernel-specific patched module.${RESET}"
    echo -e "  ${YELLOW}⚠  A bad build can leave the machine with no display at boot.${RESET}"
    echo -e "  ${DIM}Select which components to include in this build:${RESET}"
    echo ""

    local do_audio=0 do_gfx=0 do_dsc=0 do_vcn=0
    local patch_flags=()

    # Detect kernel major and minor version for version-specific skip logic
    local kver_major kver_minor kver_rest
    kver_major="$(uname -r | cut -d. -f1)"
    kver_rest="$(uname -r | cut -d. -f2-)"
    kver_minor="${kver_rest%%.*}"

    # --- Kernel Patches: Performance & Graphics ---
    local -a checklist_items=(
        "+GFX1013 Compute+Mesa:Async compute queue + FSR4 + mesh/task shaders (Mesa build included)"
        "+GPU Telemetry+Cache:GPU clock readout, utilization, adjustable cache"
        "+SCLK Range (350-2230):Widen GPU clock range for userspace governors"
        "+KFD Flush TLB:Memory coherence fix for compute workloads"
        "+TTM NULL-page Guard:Prevent crashes from NULL page mappings"
    )

    # DSC + HDMI 2.1 PCON is one feature (one amdgpu.bc250_hdmi21 switch); kernel 7.x only.
    # Hidden on 7.3+ until the PCON patch set is ported — Valve reworked its
    # HDMI 2.1 VRR/FRL/ALLM stack there, so the 7.2 patches no longer apply.
    if [[ "$kver_major" -ge 7 ]] && ! { [[ "$kver_major" -eq 7 ]] && [[ "$kver_minor" -ge 3 ]]; }; then
        checklist_items+=("+DSC + HDMI 2.1 PCON (Exp):4K120 4:4:4 via DP->HDMI 2.1; incl. opt-in CH7218 quirk (amdgpu.bc250_ch7218_quirk=1)")
    fi
    if [[ "$kver_major" -eq 7 ]] && [[ "$kver_minor" -ge 3 ]]; then
        print_info "Kernel 7.3 detected: HDMI 2.1 VRR/FRL/ALLM is now handled by Valve's own amdgpu stack. Our DSC/PCON patches are not ported to 7.3 yet and are hidden."
    fi

    # DP Spread Spectrum only needed before kernel 7.2 (upstream since then)
    if [[ "$kver_major" -lt 7 ]] || { [[ "$kver_major" -eq 7 ]] && [[ "$kver_minor" -lt 2 ]]; }; then
        checklist_items+=("+DP Spread Spectrum:Cleaner audio via DP/HDMI (disable spread spectrum)")
    fi

    # VCN 2.0.3 ungate intentionally NOT in the checklist: it wedged boot on
    # real hardware and is runtime-gated behind amdgpu.bc250_vcn_ungate=N
    # (1=register only, 2=+fw/sw no MMIO, 3=full bring-up; GRUB emits all
    # three test entries). Test only via patch-driver.sh --vcn
    # (see .kb/vcn.md).

    echo -e "  ${DIM}Groups: Performance/Graphics | Hardware | Experimental (DP/HDMI Port)${RESET}"
    pick_items "Select patches to include:" "${checklist_items[@]}"

    # Map selected items to patch-driver.sh flags
    local selected_str="${PICK_SELECTED[*]}"

    # Audio sub-patches (require --audio base flag)
    [[ " $selected_str " == *" GPU Telemetry+Cache "* ]] || patch_flags+=(--no-telemetry)
    [[ " $selected_str " == *" DP Spread Spectrum "* ]] || patch_flags+=(--no-ss)

    # If any audio sub-patch is selected, add --audio
    if [[ " $selected_str " == *" GPU Telemetry+Cache "* ]] || \
       [[ " $selected_str " == *" DP Spread Spectrum "* ]]; then
        do_audio=1
        patch_flags=(--audio "${patch_flags[@]}")
    fi

    # Always-applied patches (now individually excludable)
    [[ " $selected_str " == *" TTM NULL-page Guard "* ]] || patch_flags+=(--no-ttm)
    [[ " $selected_str " == *" SCLK Range (350-2230) "* ]] || patch_flags+=(--no-sclk)
    [[ " $selected_str " == *" KFD Flush TLB "* ]] || patch_flags+=(--no-kfd)

    # GFX1013
    if [[ " $selected_str " == *" GFX1013 Compute+Mesa "* ]]; then
        do_gfx=1
        patch_flags+=(--gfx1013)
    fi

    if [[ " $selected_str " == *" DSC + HDMI 2.1 PCON "* ]]; then
        do_dsc=1
        patch_flags+=(--dsc)
    fi

    if [[ $do_audio -eq 0 && $do_gfx -eq 0 && $do_dsc -eq 0 && $do_vcn -eq 0 ]]; then
        print_info "No patches selected. Nothing to do."
        return 0
    fi

    # Only validate build prerequisites if actual kernel/Mesa patches are selected
    if [[ $do_audio -eq 1 || $do_gfx -eq 1 || $do_dsc -eq 1 || $do_vcn -eq 1 ]]; then
        validate_combined_fix_prerequisites "$do_gfx" || return 1
    fi

    local mesh_flag=""
    if [[ $do_gfx -eq 1 ]]; then
        echo -e "  ${CYAN}Mesh Shader Mode:${RESET}"
        echo -e "  ${DIM}  1) MastaG (default): DirectMesh v1.4 mesh+task shaders via RADV_DIRECTMESH=1${RESET}"
        echo -e "  ${DIM}  2) Native (lonewolf): Native MESH only on GFX10, no GFX10.3 spoof${RESET}"
        echo -e "  ${DIM}  3) MastaG on Mesa main (git, unpinned; falls back to 1 if it does not build)${RESET}"
        echo ""
        local mesh_choice
        read -rp "  Select mesh shader mode [1-MastaG/2-Native/3-Mesa main] (default 3): " mesh_choice
        mesh_flag=$(gfx1013_mesh_flag "$mesh_choice")
    fi
    echo ""

    local flags_str="${patch_flags[*]}"
    local confirm_msg="Continue with selected components: ${flags_str:-none}"
    if ! confirm "$confirm_msg?"; then
        print_info "Cancelled."
        return 0
    fi

    # Apply kernel/Mesa patches if any are selected
    if [[ $do_audio -eq 1 || $do_gfx -eq 1 || $do_dsc -eq 1 || $do_vcn -eq 1 ]]; then
        fixes_repo_sync || return 1

        local fix_dir="$FIXES_REPO_DIR/bc250-audio-fix"
        if [[ ! -d "$fix_dir" ]]; then
            fail_with_log "bc250-audio-fix directory not found in the fixes repository." "Combined Fix — missing directory"
            return 1
        fi

        print_info "Running patch-driver.sh ${flags_str} (single kernel build with selected patch sets)..."
        print_info "This clones the matching Valve kernel source tree and can take several minutes."

        audio_fix_prefetch_headers "$fix_dir"
        audio_fix_patch_fetch_sources "$fix_dir/fetch-sources.sh" || {
            fail_with_log "Could not prepare the combined fix dependency fetch script." "Combined Fix — fetch-sources compatibility patch"
            return 1
        }
        audio_fix_ensure_mkinitcpio_preset

        chown -R "$REAL_USER":"$REAL_USER" "$fix_dir"
        local fullsha patch_env=""
        fullsha=$(audio_fix_resolve_fullsha || true)
        if [[ -n "$fullsha" ]]; then
            print_info "Resolved kernel commit ${fullsha:0:12}; passing full SHA to patch-driver.sh."
            patch_env="export FULLSHA='$fullsha';"
        else
            print_info "Could not resolve the short kernel commit locally; patch-driver.sh will use its normal source lookup."
        fi

        [ "${BC250_NO_PREBUILT:-0}" = "1" ] && patch_env="${patch_env}export BC250_NO_PREBUILT=1;"
        if ! runuser -u "$REAL_USER" -- bash -c "cd '$fix_dir' && ${patch_env} ./patch-driver.sh ${flags_str}"; then
            fail_with_log "Combined fix build/install failed. The built-in vermagic/ABI guards refuse to install a mismatched module, so your display driver should be unchanged." "Combined Fix — patch-driver.sh"
            return 1
        fi

        if [[ $do_gfx -eq 1 ]]; then
            print_info "Kernel patches installed. Now building patched Mesa/RADV..."
            local mesa_dir="$FIXES_REPO_DIR/bc250-gfx1013-fix"
            if [[ ! -d "$mesa_dir" ]]; then
                fail_with_log "bc250-gfx1013-fix directory not found in the fixes repository." "Combined Fix — missing Mesa directory"
                return 1
            fi

            if ! gfx1013_try_mesa_prebuilt "$mesa_dir" "$mesh_flag"; then
                print_info "Checking for meson/ninja build tools and dev headers..."
                if ! gfx1013_ensure_mesa_build_deps; then
                    fail_with_log "Failed to prepare Mesa build dependencies. Please check the log above." "Combined Fix — missing build deps"
                    return 1
                fi

                print_info "Building Mesa/RADV (mesh: ${mesh_flag}) (this may take 10-15 minutes)..."
                if ! gfx1013_build_mesa "$mesa_dir" "$mesh_flag"; then
                    fail_with_log "Mesa build failed. Kernel patches are installed, but Mesa/RADV patches were not applied. Async compute may not work correctly." "Combined Fix — build-mesa.sh"
                    return 1
                fi
            fi
        fi

        print_success "Combined fix installed! Reboot required."
        # Kernel module was replaced — make sure the GRUB recovery entries
        # (incl. the pre-install snapshot entry) exist and the menu is on.
        install_recovery_entries auto || true
        [[ $do_gfx -eq 1 ]] && print_info "Patched Mesa installed to /opt/bc250-gfx1013/"
        if [[ $do_vcn -eq 1 ]]; then
            echo ""
            echo -e "  ${YELLOW}VCN ungate is experimental.${RESET} ${DIM}GRUB now has 3 test entries — try in order:${RESET}"
            echo -e "  ${DIM}  reg-only (1) -> probe (2) -> FULL (3); journalctl -k -b | grep -i 'bc-250\\|vcn'${RESET}"
            echo -e "  ${DIM}  first level that wedges = the killer stage (breadcrumbs mark every step)${RESET}"
        fi
        if [[ $do_dsc -eq 1 ]]; then
            echo ""
            echo -e "  ${DIM}DSC + HDMI 2.1 PCON is on by default (amdgpu.bc250_hdmi21=1).${RESET}"
            echo -e "  ${DIM}4K120 4:4:4 needs a DP->HDMI 2.1 adapter; a native DP monitor is unaffected.${RESET}"
            echo -e "  ${DIM}If the display stays dark after reboot, boot with ${RESET}${BOLD}amdgpu.bc250_hdmi21=0${RESET}${DIM} (add it to${RESET}"
            echo -e "  ${DIM}GRUB_CMDLINE_LINUX_DEFAULT in /etc/default/grub, then run update-grub).${RESET}"
            echo -e "  ${DIM}UGREEN/CH7218 adapter black at 4K120 (fine at 4K60) or losing DSC after standby?${RESET}"
            echo -e "  ${DIM}Add ${RESET}${BOLD}amdgpu.bc250_ch7218_quirk=1${RESET}${DIM} the same way — it is opt-in and off by default.${RESET}"
        fi
        print_info "${YELLOW}If anything misbehaves:${RESET} use the Revert options, then reboot."
    fi

    # Kernel 7.x telemetry: the 8-core layout the SMU reports depends on the BIOS.
    # The current community BIOS carries the SMU telemetry patch, so the default
    # (SMU-patched) decode is correct and the legacy one produces garbage — most
    # per-core temperatures read 0. A stock ASRock board (P3.00) and older modded
    # BIOSes are the other way round and need amdgpu.cs_legacy_8core_metrics=1.
    if [[ "$do_audio" -eq 1 && "$kver_major" -ge 7 ]]; then
        local bios_ver
        bios_ver=$(bc250_bios_version)
        if [[ "$bios_ver" == "P3.00" ]]; then
            if audio_fix_cs_legacy_grub_installed; then
                print_info "Stock BIOS ($bios_ver): amdgpu.cs_legacy_8core_metrics=1 already in GRUB — correct for 8-core telemetry."
            else
                echo ""
                echo -e "  ${YELLOW}Stock BIOS detected ($bios_ver) with the kernel 7.x telemetry patch.${RESET}"
                echo -e "  ${DIM}The telemetry patch defaults to the SMU-patched 8-core layout; a stock BIOS${RESET}"
                echo -e "  ${DIM}needs the legacy layout or GPU temperature reads 0 after unlocking 8 cores.${RESET}"
                echo ""
                if confirm "Add amdgpu.cs_legacy_8core_metrics=1 to GRUB (correct for a stock BIOS)?"; then
                    audio_fix_ensure_cs_legacy_grub_param
                else
                    print_info "Skipped. If GPU temperature reads 0 on 8 cores, add amdgpu.cs_legacy_8core_metrics=1 to GRUB manually."
                fi
            fi
        else
            if audio_fix_cs_legacy_grub_installed; then
                echo ""
                echo -e "  ${YELLOW}Modded BIOS detected ($bios_ver) but amdgpu.cs_legacy_8core_metrics=1 is in GRUB.${RESET}"
                echo -e "  ${DIM}If this BIOS carries the SMU telemetry patch (the current community BIOS),${RESET}"
                echo -e "  ${DIM}that legacy decode makes telemetry read 0. It should be removed.${RESET}"
                echo ""
                if confirm "Remove amdgpu.cs_legacy_8core_metrics=1 from GRUB?"; then
                    audio_fix_remove_cs_legacy_grub_param
                else
                    print_info "Kept. Only correct on a BIOS without the SMU telemetry patch."
                fi
            else
                print_info "Modded BIOS ($bios_ver): the default telemetry layout is in use — no GRUB change needed."
            fi
        fi
    fi

    echo ""
    if audio_fix_hpd_debounce_grub_installed; then
        print_info "amdgpu.hdmi_hpd_debounce_delay_ms=1500 is already in GRUB — HPD debounce active."
    elif confirm "Add amdgpu.hdmi_hpd_debounce_delay_ms=1500 to GRUB for HDMI HPD debounce (prevents spurious HPD on TV power cycling)?"; then
        audio_fix_ensure_hpd_debounce_grub_param
    else
        print_info "Skipped HPD debounce param. Add amdgpu.hdmi_hpd_debounce_delay_ms=1500 manually if needed."
    fi
}

# --- AIC8800 USB WiFi/BT dongle drivers -------------------------------------
AIC8800_PROFILE_FILE=/etc/bc250-aic8800-profile

aic8800_installed() {
    [[ -d /sys/module/aic8800_fdrv || -f /etc/modprobe.d/aic8800.conf ]]
}

aic8800_profile() {
    if [[ -r "$AIC8800_PROFILE_FILE" ]]; then
        cat "$AIC8800_PROFILE_FILE"
    else
        printf '%s\n' "d80"
    fi
}

# The vendor Makefile's "steamos-headers" target hardcodes the "jupiter-main"
# repo channel *and* derives pkgver with a single-hyphen-to-dot substitution
# that mishandles flavors like "-drm-exec" (see the shared helpers above for
# details) -- it 404s or fetches the wrong filename on this kernel. Its caller
# (steamdeck-setup.sh) only invokes that target when
# steamos-headers/usr/lib/modules/$KREL/build doesn't already exist, so
# pre-extracting the correct package there makes it skip the broken step
# entirely, with zero changes to the vendor tree.
aic8800_prefetch_headers() {
    local drv="$1" rel hdrpkg tmp
    rel="$(uname -r)"
    [[ -d "$drv/steamos-headers/usr/lib/modules/$rel/build" ]] && return 0
    local ok=0
    tmp=$(mktemp -d)
    while IFS= read -r hdrpkg; do
        bc250_fetch_headers_pkg "$hdrpkg" "$tmp/$hdrpkg" && { ok=1; break; }
    done < <(bc250_headers_pkg_name "$rel")
    if (( ok )); then
        mkdir -p "$drv/steamos-headers"
        tar --zstd -xf "$tmp/$hdrpkg" -C "$drv/steamos-headers"
        chown -R "$REAL_USER":"$REAL_USER" "$drv/steamos-headers" 2>/dev/null || true
        print_info "Headers pre-extracted into $drv/steamos-headers (vendor Makefile's own fetch is unreliable on this kernel flavor)."
    else
        print_info "Could not pre-stage AIC8800 kernel headers from any known repo channel; letting steamdeck-setup.sh try (and report) on its own."
    fi
    rm -rf "$tmp"
}

install_aic8800_wifi() {
    print_step "WIFI" "Installing AIC8800D80 USB WiFi/BT Driver (current profile)"

    require_kernel_version || return 1

    echo -e "  ${DIM}Only needed for an AIC8800D80-based USB WiFi/BT dongle${RESET}"
    echo -e "  ${DIM}(enumerates as a fake 1111:1111 mass-storage device before setup).${RESET}"
    echo ""

    fixes_repo_sync || return 1

    local aic_dir="$FIXES_REPO_DIR/aic8800"
    local drv="$aic_dir/src/USB/driver_fw/drivers/aic8800"
    local fw_source="$aic_dir/src/USB/driver_fw/fw/aic8800D80"

    if [[ ! -f "$drv/Makefile" || ! -d "$fw_source" ]]; then
        fail_with_log "AIC8800 driver source not found in the fixes repository." "AIC8800 WiFi — missing source"
        return 1
    fi

    aic8800_prefetch_headers "$drv"

    print_info "Installing build tools for AIC8800..."
    steamos_writable 'pacman -Sy --noconfirm --needed base-devel' || {
        fail_with_log "Failed to install AIC8800 build dependencies." "AIC8800 WiFi — build deps"
        return 1
    }

    print_info "Building AIC8800 modules..."
    if command -v runuser >/dev/null 2>&1; then
        runuser -u "$REAL_USER" -- make -C "$drv" clean || true
        runuser -u "$REAL_USER" -- make -C "$drv" || {
            fail_with_log "Failed to build AIC8800 modules." "AIC8800 WiFi — build"
            return 1
        }
    else
        make -C "$drv" clean || true
        make -C "$drv" || {
            fail_with_log "Failed to build AIC8800 modules." "AIC8800 WiFi — build"
            return 1
        }
    fi

    print_info "Installing AIC8800 modules, firmware and configuration..."
    local stage
    stage=$(mktemp -d /tmp/aic8800-wifi-XXXXXX)
    mkdir -p "$stage/firmware/aic8800D80"
    cp -a "$fw_source"/. "$stage/firmware/aic8800D80/"

    cat > "$stage/aic8800.conf" <<EOF
options aic_load_fw aic_fw_path=/usr/lib/firmware/aic8800D80
EOF

    cat > "$stage/40-aic8800-modeswitch.rules" <<'EOF'
# AIC8800D80 WiFi dongle: auto-switch from fake mass-storage to WiFi mode
ACTION=="add", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="1111", ATTR{idProduct}=="1111", RUN+="/usr/lib/udev/usb_modeswitch '%b/%k'"
EOF

    cat > "$stage/1111:1111" <<'EOF'
# AIC8800D80 WiFi dongle: fake mass-storage -> WiFi mode
MessageContent="555342431234567800000000000010fd0000000000000000000000000000f2"
ResetUSB=1
EOF

    steamos_writable "make -C \"$drv\" install && depmod -a && mkdir -p /usr/lib/firmware/aic8800D80 && cp -a \"$stage/firmware/aic8800D80\"/. /usr/lib/firmware/aic8800D80/ && cp \"$stage/aic8800.conf\" /etc/modprobe.d/aic8800.conf && cp \"$stage/40-aic8800-modeswitch.rules\" /etc/udev/rules.d/ && cp \"$stage/1111:1111\" /etc/usb_modeswitch.d/1111:1111" || {
        fail_with_log "Failed to install AIC8800 driver to /usr and /etc." "AIC8800 WiFi — install"
        rm -rf "$stage"
        return 1
    }
    rm -rf "$stage"

    udevadm control --reload
    systemctl daemon-reload

    print_info "Loading AIC8800 modules..."
    modprobe -r aic8800_fdrv aic_load_fw 2>/dev/null || true
    modprobe aic_load_fw 2>/dev/null || true
    modprobe aic8800_fdrv 2>/dev/null || true

    if grep -q '1111' /sys/bus/usb/devices/*/idVendor 2>/dev/null \
       && grep -q '1111' /sys/bus/usb/devices/*/idProduct 2>/dev/null; then
        print_info "Switching AIC8800D80 dongle to WiFi mode..."
        usb_modeswitch -v 1111 -p 1111 \
            -M "555342431234567800000000000010fd0000000000000000000000000000f2" -R 2>/dev/null || true
    fi

    steamos_writable "printf '%s\\n' d80 > '$AIC8800_PROFILE_FILE'" || {
        fail_with_log "Failed to record the selected AIC8800 profile." "AIC8800 WiFi — profile marker"
        return 1
    }
    print_success "AIC8800 WiFi/BT driver installed!"
    print_info "Check with: ${CYAN}ip link${RESET} (WiFi) and ${CYAN}bluetoothctl${RESET} (Bluetooth)."
    print_info "${YELLOW}Note:${RESET} rebuild after each SteamOS update — safe to re-run this option any time."
}

install_aic8800_legacy_mcu1() {
    print_step "WIFI-MCU1" "Installing AIC8800DC/DW legacy MCU1 WiFi Driver"

    require_kernel_version || return 1

    echo -e "  ${DIM}For older AIC8800DC/DW adapters that report${RESET}"
    echo -e "  ${DIM}chip_id=7, chip_mcu_id=1 (for example Tenda 2604:0013).${RESET}"
    echo -e "  ${YELLOW}Do not use this profile for chip_mcu_id=0 hardware.${RESET}"
    echo ""

    fixes_repo_sync || return 1

    local aic_dir="$FIXES_REPO_DIR/aic8800-legacy-mcu1"
    local drv="$aic_dir/drivers/aic8800"
    local fw_source="$aic_dir/fw/aic8800DC"
    local expected_main="bfd8ea1d174242e7ec823813b6c5d849"
    local expected_table="7b5fde609392c2e6c2c5874838dda718"

    if [[ ! -f "$drv/Makefile" || ! -d "$fw_source" ]]; then
        fail_with_log "AIC8800 legacy-MCU1 source profile not found in the fixes repository." "AIC8800 legacy MCU1 — missing source"
        return 1
    fi
    # Exact SteamOS headers legitimately contain symlinks. Exclude the generated
    # header staging directory so a failed or repeated install remains retryable.
    if { find "$drv" -path "$drv/steamos-headers" -prune -o -type l -print -quit; \
        find "$fw_source" -type l -print -quit; } | grep -q .; then
        fail_with_log "Refusing to build AIC8800 legacy-MCU1 source containing symlinks." "AIC8800 legacy MCU1 — source validation"
        return 1
    fi
    if [[ "$(md5sum "$fw_source/fmacfw_patch_8800dc_u02.bin" | awk '{print $1}')" != "$expected_main" \
        || "$(md5sum "$fw_source/fmacfw_patch_tbl_8800dc_u02.bin" | awk '{print $1}')" != "$expected_table" ]]; then
        fail_with_log "AIC8800 legacy-MCU1 firmware hashes do not match the validated profile." "AIC8800 legacy MCU1 — firmware validation"
        return 1
    fi

    aic8800_prefetch_headers "$drv"

    local krel kdir mod_dir
    krel="$(uname -r)"
    if [[ -d "/lib/modules/$krel/build" ]]; then
        kdir="/lib/modules/$krel/build"
    else
        kdir="$drv/steamos-headers/usr/lib/modules/$krel/build"
    fi
    if [[ ! -d "$kdir" ]]; then
        fail_with_log "Exact kernel headers are unavailable for $krel." "AIC8800 legacy MCU1 — kernel headers"
        return 1
    fi
    mod_dir="/usr/lib/modules/$krel/updates/aic8800"

    print_info "Installing build tools for AIC8800 legacy MCU1..."
    steamos_writable 'pacman -Sy --noconfirm --needed base-devel util-linux usb_modeswitch' || {
        fail_with_log "Failed to install AIC8800 build dependencies." "AIC8800 legacy MCU1 — build deps"
        return 1
    }

    print_info "Building the pinned legacy-MCU1 modules..."
    if command -v runuser >/dev/null 2>&1; then
        runuser -u "$REAL_USER" -- make -C "$drv" KDIR="$kdir" clean || true
        runuser -u "$REAL_USER" -- make -C "$drv" KDIR="$kdir" || {
            fail_with_log "Failed to build AIC8800 legacy-MCU1 modules." "AIC8800 legacy MCU1 — build"
            return 1
        }
    else
        make -C "$drv" KDIR="$kdir" clean || true
        make -C "$drv" KDIR="$kdir" || {
            fail_with_log "Failed to build AIC8800 legacy-MCU1 modules." "AIC8800 legacy MCU1 — build"
            return 1
        }
    fi

    if [[ "$(modinfo -F vermagic "$drv/aic8800_fdrv/aic8800_fdrv.ko" 2>/dev/null | cut -d' ' -f1)" != "$krel" ]]; then
        fail_with_log "Built AIC8800 module does not match running kernel $krel." "AIC8800 legacy MCU1 — module validation"
        return 1
    fi

    print_info "Installing legacy-MCU1 modules, firmware and mode-switch rules..."
    local stage
    stage=$(mktemp -d /tmp/aic8800-mcu1-XXXXXX)
    mkdir -p "$stage/firmware/aic8800DC"
    cp -a "$fw_source"/. "$stage/firmware/aic8800DC/"

    cat > "$stage/aic8800.conf" <<'EOF'
options aic_load_fw aic_fw_path=/usr/lib/firmware
EOF

    cat > "$stage/40-aic8800-modeswitch.rules" <<'EOF'
# AIC8800DC adapters such as Tenda 2604:0013 initially expose a virtual disk.
KERNEL=="sd*", ATTRS{idVendor}=="a69c", ATTRS{idProduct}=="5721", SYMLINK+="aicudisk", RUN+="/usr/bin/eject /dev/%k"

# AIC8800D80 fallback supported by the same legacy driver tree.
ACTION=="add", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="1111", ATTR{idProduct}=="1111", RUN+="/usr/lib/udev/usb_modeswitch '%b/%k'"
EOF

    cat > "$stage/1111:1111" <<'EOF'
# AIC8800D80 WiFi dongle: fake mass-storage -> WiFi mode
MessageContent="555342431234567800000000000010fd0000000000000000000000000000f2"
ResetUSB=1
EOF

    steamos_writable "mkdir -p \"$mod_dir\" && install -m 644 \"$drv/aic_load_fw/aic_load_fw.ko\" \"$mod_dir/aic_load_fw.ko\" && install -m 644 \"$drv/aic8800_fdrv/aic8800_fdrv.ko\" \"$mod_dir/aic8800_fdrv.ko\" && depmod -a && rm -rf /usr/lib/firmware/aic8800DC && mkdir -p /usr/lib/firmware/aic8800DC && cp -a \"$stage/firmware/aic8800DC\"/. /usr/lib/firmware/aic8800DC/ && cp \"$stage/aic8800.conf\" /etc/modprobe.d/aic8800.conf && cp \"$stage/40-aic8800-modeswitch.rules\" /etc/udev/rules.d/ && cp \"$stage/1111:1111\" /etc/usb_modeswitch.d/1111:1111" || {
        fail_with_log "Failed to install AIC8800 legacy-MCU1 driver to /usr and /etc." "AIC8800 legacy MCU1 — install"
        rm -rf "$stage"
        return 1
    }
    rm -rf "$stage"

    if [[ "$(readlink -f "$(modinfo -n aic8800_fdrv 2>/dev/null)")" != "$mod_dir/aic8800_fdrv.ko" \
        || "$(readlink -f "$(modinfo -n aic_load_fw 2>/dev/null)")" != "$mod_dir/aic_load_fw.ko" ]]; then
        fail_with_log "depmod did not select the newly installed AIC8800 legacy-MCU1 modules." "AIC8800 legacy MCU1 — module resolution"
        return 1
    fi

    steamos_writable "printf '%s\\n' legacy-mcu1 > '$AIC8800_PROFILE_FILE'" || {
        fail_with_log "Failed to record the selected AIC8800 profile." "AIC8800 legacy MCU1 — profile marker"
        return 1
    }
    udevadm control --reload
    udevadm trigger --subsystem-match=block --action=add 2>/dev/null || true

    print_info "Loading AIC8800 legacy-MCU1 modules..."
    modprobe -r aic8800_fdrv aic_load_fw 2>/dev/null || true
    modprobe aic_load_fw 2>/dev/null || true
    modprobe aic8800_fdrv 2>/dev/null || true

    # Reloading the modules removes and recreates wlan0 underneath the active
    # WiFi backend. Restart it so NetworkManager can scan and reconnect without
    # requiring a reboot or a manual service restart.
    if systemctl is-active --quiet iwd.service; then
        print_info "Restarting iwd after the WiFi interface reload..."
        systemctl restart iwd.service || true
    elif systemctl is-active --quiet wpa_supplicant.service; then
        print_info "Restarting wpa_supplicant after the WiFi interface reload..."
        systemctl restart wpa_supplicant.service || true
    fi

    if [[ -e /dev/aicudisk ]]; then
        print_info "Switching AIC8800DC virtual disk to WiFi mode..."
        eject /dev/aicudisk 2>/dev/null || true
    elif grep -q '1111' /sys/bus/usb/devices/*/idVendor 2>/dev/null \
        && grep -q '1111' /sys/bus/usb/devices/*/idProduct 2>/dev/null; then
        print_info "Switching AIC8800D80-compatible dongle to WiFi mode..."
        usb_modeswitch -v 1111 -p 1111 \
            -M "555342431234567800000000000010fd0000000000000000000000000000f2" -R 2>/dev/null || true
    fi

    print_success "AIC8800DC/DW legacy-MCU1 WiFi driver installed!"
    print_info "Cold-unplug the adapter for 10 seconds if it previously timed out while starting firmware."
    print_info "Verify with: ${CYAN}iw dev${RESET} and ${CYAN}nmcli device wifi list${RESET}."
}

run_revert_aic8800_wifi() {
    print_step "R-WIFI" "Revert AIC8800 WiFi/BT Driver"

    if ! aic8800_installed; then
        print_info "AIC8800 driver does not appear to be installed — nothing to revert."
        return 0
    fi

    if ! confirm "This will unload the driver and remove its configuration. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    modprobe -r aic8800_fdrv aic_load_fw 2>/dev/null || true

    local was_steamos=0
    if is_steamos; then
        was_steamos=1
        steamos-readonly disable || true
    fi

    rm -f /etc/modprobe.d/aic8800.conf /etc/udev/rules.d/40-aic8800-modeswitch.rules \
        '/etc/usb_modeswitch.d/1111:1111' "$AIC8800_PROFILE_FILE"
    rm -rf /usr/lib/firmware/aic8800DC
    local mod_dir="/usr/lib/modules/$(uname -r)/updates/aic8800"
    if [[ -d "$mod_dir" ]]; then
        rm -rf "$mod_dir"
        depmod
    fi
    udevadm control --reload 2>/dev/null || true

    if (( was_steamos )); then
        steamos-readonly enable || true
    fi

    print_success "AIC8800 driver configuration removed."
}

# --- Intel BE200 Wi-Fi 7 firmware -------------------------------------------
# The BE200 (Gale Peak) PCIe card is supported by the in-tree iwlwifi driver
# since kernel 6.5, and SteamOS 6.18 ships CONFIG_IWLMLD=m + iwlmld.ko.
# However, some BE200 cards ship with firmware that requires ucode >= -100,
# while SteamOS's linux-firmware only goes up to -96.  The driver prints:
#   iwlwifi: no suitable firmware found!
#   iwlwifi: minimum version required: iwlwifi-gl-c0-fm-c0-100
#   iwlwifi: maximum version supported: iwlwifi-gl-c0-fm-c0-c101
# This installs the missing -100/-101 ucode files from Debian's
# firmware-iwlwifi package.  No kernel module build needed — just firmware.
be200_firmware_installed() {
    [[ -f /usr/lib/firmware/iwlwifi-gl-c0-fm-c0-100.ucode ]] \
    || [[ -f /usr/lib/firmware/iwlwifi-gl-c0-fm-c0-100.ucode.zst ]]
}

install_be200_firmware() {
    print_step "WIFI-BE200" "Installing Intel BE200 Wi-Fi 7 Firmware"
    echo -e "  ${DIM}For Intel BE200/BE201 PCIe Wi-Fi 7 cards that fail with 'no suitable firmware found'${RESET}"
    echo -e "  ${DIM}SteamOS ships ucode up to -96; some BE200 cards require -100 or -101.${RESET}"
    echo ""

    if be200_firmware_installed; then
        print_info "BE200 firmware (-100) is already installed."
        if ! confirm "Reinstall/update anyway?"; then
            print_info "Cancelled."
            return 0
        fi
    fi

    if ! command -v curl >/dev/null 2>&1; then
        fail_with_log "curl is required to download the firmware package." "BE200 WiFi — missing curl"
        return 1
    fi

    local workdir deb_url deb_file
    workdir=$(mktemp -d /tmp/be200-fw-XXXXXX)
    trap 'rm -rf "$workdir"' RETURN

    print_info "Finding latest firmware-iwlwifi package from Debian..."
    # Scrape the Debian pool directory for the newest package version.
    # The URL is not hardcoded — we discover it dynamically.
    deb_url=$(curl -fsSL "https://deb.debian.org/debian/pool/non-free-firmware/f/firmware-nonfree/" 2>/dev/null \
        | grep -o 'firmware-iwlwifi_[^"]*_all\.deb' \
        | sort -V | tail -1)

    if [[ -z "$deb_url" ]]; then
        fail_with_log "Could not find a firmware-iwlwifi package URL from Debian." "BE200 WiFi — package discovery"
        return 1
    fi

    deb_url="https://deb.debian.org/debian/pool/non-free-firmware/f/firmware-nonfree/$deb_url"
    deb_file=$(basename "$deb_url")
    print_info "Downloading $deb_file ..."

    if ! curl -fsSL -o "$workdir/$deb_file" "$deb_url"; then
        fail_with_log "Failed to download $deb_url" "BE200 WiFi — download"
        return 1
    fi

    print_info "Extracting firmware from package..."
    (
        cd "$workdir"
        ar x "$deb_file" 2>/dev/null || { echo "ERROR: ar extraction failed" >&2; exit 1; }
        local data_tar
        data_tar=$(ls data.tar.* 2>/dev/null | head -1) || true
        [[ -n "$data_tar" ]] || { echo "ERROR: no data.tar found" >&2; exit 1; }
        tar -xf "$data_tar" 2>/dev/null || true
    ) || {
        fail_with_log "Failed to extract the Debian package." "BE200 WiFi — extraction"
        return 1
    }

    # The package puts firmware in both ./usr/lib/firmware/ (top-level) and
    # ./usr/lib/firmware/intel/iwlwifi/ (upstream layout).  The kernel loader
    # checks /usr/lib/firmware/ directly, so either path works.
    local fw_src="$workdir/usr/lib/firmware"
    local found=0
    local version
    for version in 100 101; do
        local src="$fw_src/iwlwifi-gl-c0-fm-c0-${version}.ucode"
        if [[ -s "$src" ]]; then
            found=$((found + 1))
        fi
    done

    if [[ $found -eq 0 ]]; then
        fail_with_log "No BE200 firmware files (-100/-101) found in the package." "BE200 WiFi — no firmware in package"
        return 1
    fi

    print_info "Found $found firmware file(s). Installing to /usr/lib/firmware/..."

    local install_cmd="cp -v"
    for version in 100 101; do
        local src="$fw_src/iwlwifi-gl-c0-fm-c0-${version}.ucode"
        [[ -s "$src" ]] && install_cmd="$install_cmd \"$src\" /usr/lib/firmware/"
    done

    steamos_writable "$install_cmd" || {
        fail_with_log "Failed to copy firmware files to /usr/lib/firmware/." "BE200 WiFi — install"
        return 1
    }

    print_info "Reloading iwlwifi module..."
    modprobe -r iwlwifi 2>/dev/null || true
    modprobe iwlwifi 2>/dev/null || true

    print_success "Intel BE200 firmware installed!"
    print_info "Check with: ${CYAN}dmesg | grep iwlwifi${RESET} — should show 'loaded firmware version'"
    print_info "If the card was not detected at boot, a reboot may be needed: ${CYAN}sudo reboot${RESET}"
    print_info "${YELLOW}Note:${RESET} SteamOS updates may overwrite these files — re-run this option if WiFi stops working after an update."
}

run_revert_be200_firmware() {
    print_step "R-WIFI-BE200" "Revert Intel BE200 Wi-Fi 7 Firmware"

    if ! be200_firmware_installed; then
        print_info "BE200 firmware does not appear to be installed — nothing to revert."
        return 0
    fi

    if ! confirm "Remove BE200 firmware files (-100/-101) from /usr/lib/firmware/?"; then
        print_info "Cancelled."
        return 0
    fi

    steamos_writable 'rm -f /usr/lib/firmware/iwlwifi-gl-c0-fm-c0-100.ucode /usr/lib/firmware/iwlwifi-gl-c0-fm-c0-101.ucode /usr/lib/firmware/iwlwifi-gl-c0-fm-c0-100.ucode.zst /usr/lib/firmware/iwlwifi-gl-c0-fm-c0-101.ucode.zst' || {
        fail_with_log "Failed to remove BE200 firmware files." "BE200 WiFi — revert"
        return 1
    }

    modprobe -r iwlwifi 2>/dev/null || true
    modprobe iwlwifi 2>/dev/null || true

    print_success "BE200 firmware files removed."
}

# --- HDMI-CEC / TV Control (bc250-cec.sh) -----------------------------------
# Self-contained upstream TUI (same pattern as bc250-cu-live-manager.sh): TV
# and AVR/receiver control via cecd + CEC-over-DP-AUX tunneling (wake/standby
# following the console, volume, input switching, multi-device etiquette,
# diagnostics). Opens its own guided menu; every action is also a CLI verb
# ("bc250-cec.sh help" for the full list). It manages its own install state
# under $HOME (toggles, systemd user units) plus one root-owned poweroff unit
# it installs itself with its own sudo prompt, so this is just a launcher.
cec_control_installed() {
    [[ -f "$REAL_HOME/.config/cecd/config.d/50-bc250.toml" ]]
}

run_cec_control() {
    print_step "CEC" "HDMI-CEC / TV Control"
    echo -e "  ${DIM}Wraps the upstream bc250-cec.sh — TV/receiver control via cecd + CEC-over-DP-AUX.${RESET}"
    echo -e "  ${DIM}Opens its own guided menu (setup, tv-on/off, receiver follow, diagnostics, etc).${RESET}"
    echo ""

    fixes_repo_sync || return 1

    local cec_script="$FIXES_REPO_DIR/bc250-cec.sh"
    if [[ ! -f "$cec_script" ]]; then
        fail_with_log "bc250-cec.sh not found in the fixes repository." "HDMI-CEC — missing script"
        return 1
    fi
    chmod +x "$cec_script" 2>/dev/null || true

    # Must run as the real (deck) user, not root: cecd lives on the user
    # D-Bus session, and the script itself refuses to run as root (only its
    # own "shutdown-standby install" step escalates, via its own sudo prompt).
    local user_id
    user_id=$(id -u "$REAL_USER")
    runuser --pty -u "$REAL_USER" -- env \
        XDG_RUNTIME_DIR="/run/user/$user_id" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$user_id/bus" \
        bash "$cec_script"
}

# --- CEC Link-Retrain Daemon (MastaG bc250-cec, upstream ad7e79c) ------------
# Companion to bc250-cec.sh, solving a different problem: a CH7218-class
# DP->HDMI adapter never restarts its HDMI output when the TV/AVR behind it
# comes back (power-on or input switch) and never generates a hotplug for the
# kernel to see. This root systemd daemon watches CEC traffic (display power
# poll + active-source events naming our physical address) and retrains the
# DP link via the connector's debugfs link_settings — invisible to
# gamescope/KDE, unlike the old full replug (still selectable via
# RELINK_METHOD=hotplug in /etc/bc250-cec.conf). Detection-only by default:
# never transmits standby/active-source. Waits quietly when no CEC adapter
# exists. Installs to the root fs (wiped by SteamOS updates — reinstall via menu).

CEC_RETRAIN_DIR_NAME="bc250-cec-retrain"

cec_retrain_installed() {
    [[ -f /etc/systemd/system/bc250-cec.service && -f /etc/udev/rules.d/71-bc250-cec-keys.rules ]]
}

install_cec_retrain() {
    print_step "CEC-R" "CEC Link-Retrain Daemon (MastaG bc250-cec)"
    echo -e "  ${DIM}  Retrains the DP link when the TV/AVR behind a DP->HDMI adapter${RESET}"
    echo -e "  ${DIM}  powers back on or switches input to us — fixes 'no signal' without a replug.${RESET}"
    echo ""

    if cec_retrain_installed; then
        # Already installed: bring the daemon/keymap scripts up to the toolkit's
        # copy when they differ (fixes reach existing installs), keep the config.
        local cur_src="$FIXES_REPO_DIR/$CEC_RETRAIN_DIR_NAME" f changed=0
        for f in bc250-cec-daemon.sh bc250-cec-keymap.sh; do
            [[ -f "$cur_src/$f" ]] && ! cmp -s "$cur_src/$f" "/usr/lib/bc250-cec/$f" && changed=1
        done
        if (( changed )); then
            local was=0; is_steamos && { was=1; steamos-readonly disable || { print_error "Could not disable read-only mode."; return 1; }; }
            for f in bc250-cec-daemon.sh bc250-cec-keymap.sh; do
                install -Dm755 "$cur_src/$f" "/usr/lib/bc250-cec/$f" || print_error "Failed to update $f."
            done
            (( was )) && steamos-readonly enable || true
            systemctl restart bc250-cec.service 2>/dev/null || true
            print_success "Daemon updated to the toolkit's version and restarted."
        fi
        print_info "Already installed. Config: /etc/bc250-cec.conf — logs: journalctl -u bc250-cec -f"
        return 0
    fi

    fixes_repo_sync || return 1
    local src_dir="$FIXES_REPO_DIR/$CEC_RETRAIN_DIR_NAME"
    if [[ ! -f "$src_dir/bc250-cec-daemon.sh" || ! -f "$src_dir/bc250-cec.service" || ! -f "$src_dir/bc250-cec-keymap.sh" || ! -f "$src_dir/71-bc250-cec-keys.rules" ]]; then
        fail_with_log "CEC retrain files not found in the fixes repository." "CEC Link-Retrain — missing files"
        return 1
    fi

    # Deps: cec-ctl + ir-keytable (v4l-utils) for the CEC bus work and the
    # remote keymap; python + python-evdev only for the opt-in wake-keypress
    # hook (off by default).
    local missing=()
    { command -v cec-ctl >/dev/null 2>&1 && command -v ir-keytable >/dev/null 2>&1; } || missing+=("v4l-utils")
    command -v python3 >/dev/null 2>&1 || missing+=("python")
    python3 -c "import evdev" 2>/dev/null || missing+=("python-evdev")

    local was=0; is_steamos && { was=1; steamos-readonly disable || { print_error "Could not disable read-only mode."; return 1; }; }
    if (( ${#missing[@]} > 0 )); then
        print_info "Installing missing dependencies: ${missing[*]}"
        if ! run_with_retry "pacman -S --needed --noconfirm ${missing[*]}" "CEC retrain dependencies"; then
            print_error "Failed to install dependencies: ${missing[*]}"
            (( was )) && steamos-readonly enable || true
            return 1
        fi
    fi

    install -Dm755 "$src_dir/bc250-cec-daemon.sh" /usr/lib/bc250-cec/bc250-cec-daemon.sh || {
        print_error "Failed to install daemon script."
        (( was )) && steamos-readonly enable || true
        return 1
    }
    install -Dm755 "$src_dir/bc250-cec-keymap.sh" /usr/lib/bc250-cec/bc250-cec-keymap.sh || {
        print_error "Failed to install remote keymap script."
        (( was )) && steamos-readonly enable || true
        return 1
    }
    install -Dm644 "$src_dir/71-bc250-cec-keys.rules" /etc/udev/rules.d/71-bc250-cec-keys.rules || {
        print_error "Failed to install CEC keys udev rule."
        (( was )) && steamos-readonly enable || true
        return 1
    }
    [[ -f /etc/bc250-cec.conf ]] || install -m644 "$src_dir/bc250-cec.conf" /etc/bc250-cec.conf
    install -m644 "$src_dir/bc250-cec.service" /etc/systemd/system/bc250-cec.service || {
        print_error "Failed to install service unit."
        (( was )) && steamos-readonly enable || true
        return 1
    }
    systemctl daemon-reload
    if ! systemctl enable --now bc250-cec.service 2>&1 | tail -3; then
        print_error "Failed to enable bc250-cec.service"
        (( was )) && steamos-readonly enable || true
        return 1
    fi
    # The udev rule only fires for rc devices that appear later; remap any
    # CEC remote that already exists right now (upstream post_install).
    udevadm control --reload 2>/dev/null || true
    local rc
    for rc in /sys/class/rc/rc*; do
        [[ -e "$rc" ]] && /usr/lib/bc250-cec/bc250-cec-keymap.sh "${rc##*/}" || true
    done
    (( was )) && steamos-readonly enable || true

    print_success "CEC link-retrain daemon installed and running."
    echo -e "  ${DIM}  No CEC adapter attached? It waits quietly — check: cec-ctl --list-devices${RESET}"
    echo -e "  ${DIM}  TV remote keys: OK→Enter, Back→Esc for Steam UI (BC250_CEC_REMOTE_KEYS=0 opts out)${RESET}"
    echo -e "  ${DIM}  Tunables: /etc/bc250-cec.conf — live log: journalctl -u bc250-cec -f${RESET}"
}

revert_cec_retrain() {
    print_step "R-CEC" "Revert CEC Link-Retrain Daemon"

    # Gate on artifact presence, not cec_retrain_installed: a legacy install
    # (service only, no keymap) must still be revertable.
    if [[ ! -f /etc/systemd/system/bc250-cec.service && ! -f /etc/udev/rules.d/71-bc250-cec-keys.rules && ! -d /usr/lib/bc250-cec ]]; then
        print_info "Not installed."
        return 0
    fi
    confirm "Remove the CEC link-retrain daemon?" || { print_info "Cancelled."; return 0; }

    local was=0; is_steamos && { was=1; steamos-readonly disable || return 1; }
    systemctl disable --now bc250-cec.service 2>/dev/null || true
    rm -f /etc/systemd/system/bc250-cec.service /etc/bc250-cec.conf
    rm -f /etc/udev/rules.d/71-bc250-cec-keys.rules
    rm -rf /usr/lib/bc250-cec
    systemctl daemon-reload
    udevadm control --reload 2>/dev/null || true
    (( was )) && steamos-readonly enable || true

    print_success "CEC link-retrain daemon removed."
}

run_cec_menu() {
    while true; do
        print_banner
        print_section "HDMI-CEC"
        echo ""
        local rt_status="not installed"
        cec_retrain_installed && rt_status="installed"
        print_item "C" "TV / Receiver Control"        "Open bc250-cec.sh TUI (wake/standby, amp-follow, multi-device etiquette)"
        print_item "I" "Install Link-Retrain Daemon"  "MastaG bc250-cec — retrains DP link when TV/AVR comes back (status: ${rt_status})"
        print_item "R" "Revert Link-Retrain Daemon"   "Remove the bc250-cec retrain daemon"
        print_item "0" "Back" ""
        echo ""
        echo -e "  ${BOLD}${CYAN}═════════════════════════════════════════════════════════════════════${RESET}"
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" cec_choice

        case "${cec_choice^^}" in
            C) run_cec_control;            press_enter ;;
            I) install_cec_retrain;        press_enter ;;
            R) revert_cec_retrain;         press_enter ;;
            0) return 0 ;;
            *)
                print_error "Invalid selection: '$cec_choice'"
                sleep 1
                ;;
        esac
    done
}

# --- BC-250 Sleep (superkeka/bc250-sleep, pinned like keyboardspecialist v0.41.0) ---
# Steam's Sleep -> ACPI S3 (or hibernation), Power Off -> a power-off a USB gamepad
# can undo. Upstream installs to /etc (keeps its own atomic-update keep file) and
# rebuilds its two kernel modules after SteamOS updates by itself. Its S3 table goes
# into /boot/acpi_override.cpio AND our ACPI master ($ACPI_FIX_CPIO_MASTER), so
# bc250-acpi-heal keeps it; install_acpi_fix re-adds it after rebuilding the master.
# With this toolkit's software core unlock, any power-off (S3, S4, S5) resets the
# core mask: after a sleep the board runs 6c/12t until the next reboot.
SLEEP_RELEASE="v1.2.4"
SLEEP_COMMIT="aacdb903cda6059d15732fd330500ea23ad79329"
SLEEP_SHA256="e3d9fa788460d60bbc47116f116df980fc17c7f965c6d30ab408e00fe754c5b8"
SLEEP_DIR="/etc/bc250-sleep"
SLEEP_DROPIN="/etc/systemd/system/systemd-suspend.service.d/bc250-sleep.conf"
SLEEP_POWEROFF_DROPIN="/etc/systemd/system/systemd-poweroff.service.d/bc250-sleep.conf"
SLEEP_BOOT_UNIT="/etc/systemd/system/bc250-sleep-boot.service"
SLEEP_UPDATE_UNIT="/etc/systemd/system/bc250-sleep-update.service"
SLEEP_KEEP="/etc/atomic-update.conf.d/bc250-sleep.conf"

sleep_present() {
    [[ -e "$SLEEP_DROPIN" || -e "$SLEEP_POWEROFF_DROPIN" || -e "$SLEEP_BOOT_UNIT" \
        || -e "$SLEEP_UPDATE_UNIT" || -e "$SLEEP_KEEP" ]]
}

sleep_installed() {
    [[ -x "$SLEEP_DIR/bc250-sleep" && -f "$SLEEP_DROPIN" && -f "$SLEEP_BOOT_UNIT" ]] \
        && systemctl is-enabled --quiet bc250-sleep-boot.service 2>/dev/null
}

# Re-add the S3 table to the ACPI master + boot archive (after install_acpi_fix rebuilt them).
sleep_acpi_readd() {
    sleep_installed || return 0
    [[ -x "$SLEEP_DIR/bc250-update" ]] || return 0
    print_info "BC-250 Sleep installed: putting its S3 table back into the ACPI override..."
    "$SLEEP_DIR/bc250-update" acpi add || print_warning "Could not re-add the S3 table — run: sudo $SLEEP_DIR/bc250-update"
}

# sleep_run_upstream install|uninstall: pinned source, checksum-verified, upstream install.sh.
sleep_run_upstream() {
    local op="$1" work rc=0
    work="$(mktemp -d /tmp/bc250-sleep-XXXXXX)"
    print_info "Downloading BC-250 Sleep ${SLEEP_RELEASE} (${SLEEP_COMMIT:0:12})..."
    if ! run_with_retry "curl -fL -o \"$work/src.tgz\" \"https://codeload.github.com/superkeka/bc250-sleep/tar.gz/$SLEEP_COMMIT\"" "BC-250 Sleep download"; then
        rm -rf "$work"; return 1
    fi
    if ! echo "$SLEEP_SHA256  $work/src.tgz" | sha256sum -c --quiet -; then
        print_error "BC-250 Sleep: checksum mismatch — not installing."
        rm -rf "$work"; return 1
    fi
    tar -xzf "$work/src.tgz" --no-same-owner -C "$work" || { rm -rf "$work"; return 1; }
    if [[ "$op" == install ]]; then
        # Toolkit fixes on top of the pinned source (external/bc250-steamos/bc250-sleep-patches).
        local p
        for p in "$SCRIPT_DIR"/external/bc250-steamos/bc250-sleep-patches/*.patch; do
            [[ -f "$p" ]] || continue
            if ! patch -d "$work/bc250-sleep-$SLEEP_COMMIT" -p1 -s --forward < "$p"; then
                print_error "BC-250 Sleep: toolkit patch $(basename "$p") does not apply — not installing."
                rm -rf "$work"; return 1
            fi
            print_info "Applied $(basename "$p")"
        done
        bash "$work/bc250-sleep-$SLEEP_COMMIT/install.sh" || rc=$?
    else
        bash "$work/bc250-sleep-$SLEEP_COMMIT/install.sh" --uninstall || rc=$?
    fi
    rm -rf "$work"
    return $rc
}

# S3 with 8 cores needs nvme.poll_queues=1 (upstream nvme-param.sh, /etc/default/grub.d).
# If upstream could not write it, put it on GRUB_CMDLINE_LINUX_DEFAULT like the
# toolkit's other params (removed again by revert_bc250_sleep).
sleep_ensure_nvme_param() {
    (( $(nproc --all) >= 16 )) || core_unlock_persist_installed || return 0
    grep -qs 'nvme\.poll_queues=1' /etc/default/grub.d/*.cfg "$GRUB_DEFAULT" && return 0
    print_info "Adding kernel parameter nvme.poll_queues=1 (S3 with the core unlock)..."
    [[ -x "$SLEEP_DIR/nvme-param.sh" ]] && "$SLEEP_DIR/nvme-param.sh" add
    grep -qs 'nvme\.poll_queues=1' /etc/default/grub.d/*.cfg && return 0
    print_warning "Upstream could not write it — adding it to $GRUB_DEFAULT."
    steamos_writable "sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT=\"\\([^\"]*\\)\"/GRUB_CMDLINE_LINUX_DEFAULT=\"\\1 nvme.poll_queues=1\"/' \"$GRUB_DEFAULT\" && grub_regen" || {
        print_error "Could not add nvme.poll_queues=1 — S3 stays off until it is set."
        return 1
    }
    grep -q 'nvme\.poll_queues=1' "$GRUB_DEFAULT"
}

# A sleep resets the SMU and powers devices down: the CPU overclock (bc250-smu-oc, applied once
# at boot) is lost, the GPU governor stops steering clocks, fan/CEC state may be gone.
# bc250-sleep restarts BC250_RESTART_UNITS after every wake-up (only the enabled ones), so list
# every toolkit service that is safe to re-run. Left out on purpose:
#   bc250-cec-poweroff-standby (its ExecStop turns the TV off), bc250-recovery-revert,
#   bc250-sleep-* (its own), kyty-lodhw (a running game uses its socket).
# bc250-core-unlock re-writes the 8-core mask (6c/12t after S3); nproc --all stays 16, so its
# auto-reboot does not fire, and the next reboot comes up with 8 cores without the extra one.
SLEEP_RESTART_UNITS="bc250-core-unlock.service bc250-smu-oc.service cyan-skillfish-governor-smu.service bc250-cu-live-manager.service bc250-cpufreq.service bc250-ksoftirqd-rt.service bc250-cec.service coolercontrold.service toolkit-steamos-fan.service bc250-acpi-heal.service bc250-game-tune.service"
sleep_ensure_restart_units() {
    local cfg="$SLEEP_DIR/config" cur u add=""
    [[ -f "$cfg" ]] || return 0
    cur=$(sed -n 's/^BC250_RESTART_UNITS="\(.*\)"/\1/p' "$cfg" | tail -1)
    for u in $SLEEP_RESTART_UNITS; do
        [[ " $cur " == *" $u "* ]] || add+=" $u"
    done
    [[ -n "$add" ]] || return 0
    cur="${cur}${add}"; cur="${cur# }"
    if grep -q '^BC250_RESTART_UNITS=' "$cfg"; then
        sed -i "s|^BC250_RESTART_UNITS=.*|BC250_RESTART_UNITS=\"$cur\"|" "$cfg"
    else
        echo "BC250_RESTART_UNITS=\"$cur\"" >> "$cfg"
    fi
    print_info "Services restarted after every wake-up: $cur"
}

install_bc250_sleep() {
    print_step "SLEEP" "BC-250 Sleep (superkeka/bc250-sleep ${SLEEP_RELEASE})"
    echo -e "  ${DIM}  Steam's Sleep -> ACPI S3 (<1 s down, ~5 s up, ~10 W) or hibernation;${RESET}"
    echo -e "  ${DIM}  Power Off -> ~5 W and a USB gamepad (blue USB 3.0 port) switches it on.${RESET}"
    echo -e "  ${DIM}  Needs a P3.00-based BIOS for S3. Builds two kernel modules on the board.${RESET}"
    echo ""
    if [[ "$(cat /sys/class/dmi/id/board_name 2>/dev/null)" != "AMD BC-250" ]]; then
        print_error "This is not an AMD BC-250 board."
        return 1
    fi
    if sleep_installed; then
        confirm "BC-250 Sleep is installed. Reinstall/update it to ${SLEEP_RELEASE}?" || return 0
    fi
    if core_unlock_persist_installed || (( $(nproc --all) >= 16 )); then
        print_warning "CPU core unlock active: after a sleep (S3 or hibernation) the board runs 6c/12t until"
        print_warning "the next reboot — the unlock mask resets on every power-off. Kyty games get slower that boot."
        print_warning "Installing also adds nvme.poll_queues=1 to the kernel command line (needed for S3 with 8 cores)."
        confirm "Continue?" || return 0
    fi
    if ! sleep_run_upstream install; then
        fail_with_log "BC-250 Sleep installer failed (log: /var/lib/bc250-sleep/update.log)." "BC-250 Sleep — install"
        return 1
    fi
    if ! sleep_installed; then
        fail_with_log "BC-250 Sleep installation is incomplete." "BC-250 Sleep — verify"
        return 1
    fi
    sleep_ensure_nvme_param || true
    sleep_ensure_restart_units
    # Upstream's default is S3. With the software core unlock a hibernation also comes back with
    # 6 cores (the mask resets on power-off) and upstream saw a hibernation hang in that state.
    if core_unlock_persist_installed && [[ "$("$SLEEP_DIR/bc250-sleep" mode 2>/dev/null)" == hibernate ]]; then
        "$SLEEP_DIR/bc250-sleep" mode s3 >/dev/null 2>&1 || true
    fi
    print_success "BC-250 Sleep installed. REBOOT once (S3 table, BIOS option, kernel parameter)."
    echo -e "  ${DIM}  Status: sudo $SLEEP_DIR/bc250-sleep status — log: /var/lib/bc250-sleep/sleep.log${RESET}"
}

revert_bc250_sleep() {
    print_step "R-SLEEP" "Revert BC-250 Sleep"
    if ! sleep_present; then
        print_info "Not installed."
        return 0
    fi
    [[ "${1:-}" == auto ]] || confirm "Remove BC-250 Sleep (restore the stock sleep and power-off)?" || { print_info "Cancelled."; return 0; }
    if ! sleep_run_upstream uninstall; then
        # Offline fallback: what upstream --uninstall removes, without its source.
        print_warning "Upstream uninstaller unavailable — removing the integration directly."
        systemctl disable bc250-sleep-boot.service bc250-sleep-update.service 2>/dev/null || true
        [[ -x "$SLEEP_DIR/bc250-update" ]] && "$SLEEP_DIR/bc250-update" acpi remove || true
        [[ -x "$SLEEP_DIR/nvme-param.sh" ]] && "$SLEEP_DIR/nvme-param.sh" remove >/dev/null || true
        rm -f "$SLEEP_BOOT_UNIT" "$SLEEP_UPDATE_UNIT" "$SLEEP_DROPIN" "$SLEEP_POWEROFF_DROPIN" "$SLEEP_KEEP"
        rmmod bc250_pm 2>/dev/null || true; rmmod gfxcsb 2>/dev/null || true
        systemctl daemon-reload
    fi
    if grep -q 'nvme\.poll_queues=1' "$GRUB_DEFAULT" 2>/dev/null; then
        steamos_writable "sed -i 's/ nvme\.poll_queues=1//g' \"$GRUB_DEFAULT\" && grub_regen" || true
    fi
    if sleep_present; then
        print_error "BC-250 Sleep removal is incomplete."
        return 1
    fi
    print_success "BC-250 Sleep removed (config $SLEEP_DIR and log /var/lib/bc250-sleep kept). Reboot to finish."
}

run_sleep_menu() {
    while true; do
        print_banner
        print_section "BC-250 Sleep (superkeka/bc250-sleep ${SLEEP_RELEASE})"
        echo ""
        local st="not installed" mode="-" off="-"
        if sleep_installed; then
            st="installed"
            mode="$("$SLEEP_DIR/bc250-sleep" mode 2>/dev/null | tail -1)"
            off="$("$SLEEP_DIR/bc250-sleep" shutdown 2>/dev/null | tail -1)"
        elif sleep_present; then
            st="incomplete"
        fi
        echo -e "  Status: ${CYAN}${st}${RESET}   Sleep button: ${CYAN}${mode}${RESET}   Power off: ${CYAN}${off}${RESET}"
        echo ""
        print_item "I" "Install / Update"       "Pinned ${SLEEP_RELEASE}, checksum-verified; reboot once after"
        print_item "S" "Status"                 "What this boot can do (S3, hibernation, wake)"
        print_item "3" "Sleep button: S3"       "Fast (~5 s wake). With core unlock: 6c/12t until reboot"
        print_item "H" "Sleep button: Hibernate" "Slow (~1 min). With the software core unlock it also comes back 6c/12t"
        print_item "W" "Power off: USB wake"    "~5 W, a USB gamepad switches the board on (fresh boot)"
        print_item "D" "Power off: default"     "The system's own power-off"
        print_item "U" "Rebuild modules"        "After a kernel/SteamOS update, if the automatic rebuild failed"
        print_item "R" "Revert"                 "Restore the stock sleep and power-off"
        print_item "0" "Back" ""
        echo ""
        echo -e "  ${BOLD}${CYAN}═════════════════════════════════════════════════════════════════════${RESET}"
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" sleep_choice
        case "${sleep_choice^^}" in
            I) install_bc250_sleep; press_enter ;;
            R) revert_bc250_sleep; press_enter ;;
            S|3|H|W|D|U)
                if ! sleep_installed; then print_error "Install BC-250 Sleep first."; press_enter; continue; fi
                case "${sleep_choice^^}" in
                    S) sleep_ensure_restart_units; "$SLEEP_DIR/bc250-sleep" status ;;
                    3) "$SLEEP_DIR/bc250-sleep" mode s3 ;;
                    H) "$SLEEP_DIR/bc250-sleep" mode hibernate ;;
                    W) "$SLEEP_DIR/bc250-sleep" shutdown wake ;;
                    D) "$SLEEP_DIR/bc250-sleep" shutdown default ;;
                    U) "$SLEEP_DIR/bc250-update" ;;
                esac
                press_enter ;;
            0) return 0 ;;
            *) print_error "Invalid selection: '$sleep_choice'"; sleep 1 ;;
        esac
    done
}

# ==============================================================================
# OVERCLOCK / PERFORMANCE PROFILES
# ==============================================================================

CPU_DEST="/etc/bc250-smu-oc.conf"
GPU_DEST="/etc/cyan-skillfish-governor-smu/config.toml"
CPU_SERVICE="bc250-smu-oc.service"
GPU_SERVICE="cyan-skillfish-governor-smu.service"

CPU_TMPFILE="$(mktemp /tmp/cpu_profile.XXXXXX)"
GPU_TMPFILE="$(mktemp /tmp/gpu_profile.XXXXXX)"
trap 'rm -f "$CPU_TMPFILE" "$GPU_TMPFILE"' EXIT

write_cpu_undervolt_3_5ghz() { cat > "$CPU_TMPFILE" <<'EOF'
[overclock]
frequency = 3500
scale = -22
max_temperature = 80
EOF
}

write_cpu_overclock_3_85ghz() { cat > "$CPU_TMPFILE" <<'EOF'
[overclock]
frequency = 3850
scale = -30
max_temperature = 90
EOF
}

write_cpu_overclock_4ghz() { cat > "$CPU_TMPFILE" <<'EOF'
[overclock]
frequency = 4000
scale = -37
max_temperature = 90
EOF
}

write_gpu_overclock_1500mhz() { cat > "$GPU_TMPFILE" <<'EOF'
[dbus]
enabled = true
[timing.intervals]
sample = 250
adjust = 100_000
[gpu-usage]
fix-metrics = true
method = "busy-flag"
flush-every = 10
[gpu]
set-method = "smu"
[frequency-range]
min = 500
max = 1500
[timing.ramp-rates]
normal = 1
burst = 50
[timing]
burst-samples = 60
down-events = 5
[frequency-thresholds]
adjust = 10
[load-target]
upper = 0.65
lower = 0.50
[temperature]
throttling = 80
throttling_recovery = 75
[[safe-points]]
frequency = 500
voltage = 700
[[safe-points]]
frequency = 1000
voltage = 800
[[safe-points]]
frequency = 1175
voltage = 850
[[safe-points]]
frequency = 1500
voltage = 900
EOF
}

write_gpu_overclock_1600mhz() { cat > "$GPU_TMPFILE" <<'EOF'
[dbus]
enabled = true
[timing.intervals]
sample = 250
adjust = 100_000
[gpu-usage]
fix-metrics = true
method = "busy-flag"
flush-every = 10
[gpu]
set-method = "smu"
[frequency-range]
min = 500
max = 1600
[timing.ramp-rates]
normal = 1
burst = 50
[timing]
burst-samples = 60
down-events = 5
[frequency-thresholds]
adjust = 10
[load-target]
upper = 0.65
lower = 0.50
[temperature]
throttling = 80
throttling_recovery = 75
[[safe-points]]
frequency = 500
voltage = 700
[[safe-points]]
frequency = 1000
voltage = 800
[[safe-points]]
frequency = 1175
voltage = 850
[[safe-points]]
frequency = 1500
voltage = 900
[[safe-points]]
frequency = 1600
voltage = 910
EOF
}

write_gpu_overclock_1600mhz_undervolt() { cat > "$GPU_TMPFILE" <<'EOF'
[dbus]
enabled = true
[timing.intervals]
sample = 250
adjust = 100_000
[gpu-usage]
fix-metrics = true
method = "busy-flag"
flush-every = 10
[gpu]
set-method = "smu"
[frequency-range]
min = 500
max = 1600
[timing.ramp-rates]
normal = 1
burst = 50
[timing]
burst-samples = 60
down-events = 5
[frequency-thresholds]
adjust = 10
[load-target]
upper = 0.65
lower = 0.50
[temperature]
throttling = 80
throttling_recovery = 75
[[safe-points]]
frequency = 500
voltage = 700
[[safe-points]]
frequency = 1000
voltage = 750
[[safe-points]]
frequency = 1175
voltage = 788
[[safe-points]]
frequency = 1500
voltage = 848
[[safe-points]]
frequency = 1600
voltage = 856
EOF
}

write_gpu_overclock_1750mhz() { cat > "$GPU_TMPFILE" <<'EOF'
[dbus]
enabled = true
[timing.intervals]
sample = 250
adjust = 100_000
[gpu-usage]
fix-metrics = true
method = "busy-flag"
flush-every = 10
[gpu]
set-method = "smu"
[frequency-range]
min = 500
max = 1750
[timing.ramp-rates]
normal = 1
burst = 50
[timing]
burst-samples = 60
down-events = 5
[frequency-thresholds]
adjust = 10
[load-target]
upper = 0.65
lower = 0.50
[temperature]
throttling = 80
throttling_recovery = 75
[[safe-points]]
frequency = 500
voltage = 700
[[safe-points]]
frequency = 1000
voltage = 800
[[safe-points]]
frequency = 1175
voltage = 850
[[safe-points]]
frequency = 1500
voltage = 900
[[safe-points]]
frequency = 1600
voltage = 910
[[safe-points]]
frequency = 1700
voltage = 920
[[safe-points]]
frequency = 1750
voltage = 925
EOF
}

write_gpu_overclock_1850mhz() { cat > "$GPU_TMPFILE" <<'EOF'
[dbus]
enabled = true
[timing.intervals]
sample = 250
adjust = 100_000
[gpu-usage]
fix-metrics = true
method = "busy-flag"
flush-every = 10
[gpu]
set-method = "smu"
[frequency-range]
min = 500
max = 1850
[timing.ramp-rates]
normal = 1
burst = 50
[timing]
burst-samples = 60
down-events = 5
[frequency-thresholds]
adjust = 10
[load-target]
upper = 0.65
lower = 0.50
[temperature]
throttling = 80
throttling_recovery = 75
[[safe-points]]
frequency = 500
voltage = 700
[[safe-points]]
frequency = 1000
voltage = 800
[[safe-points]]
frequency = 1175
voltage = 850
[[safe-points]]
frequency = 1500
voltage = 900
[[safe-points]]
frequency = 1600
voltage = 910
[[safe-points]]
frequency = 1700
voltage = 920
[[safe-points]]
frequency = 1850
voltage = 930
EOF
}

write_gpu_overclock_2000mhz() { cat > "$GPU_TMPFILE" <<'EOF'
[dbus]
enabled = true
[timing.intervals]
sample = 250
adjust = 100_000
[gpu-usage]
fix-metrics = true
method = "busy-flag"
flush-every = 10
[gpu]
set-method = "smu"
[frequency-range]
min = 500
max = 2000
[timing.ramp-rates]
normal = 1
burst = 50
[timing]
burst-samples = 60
down-events = 5
[frequency-thresholds]
adjust = 10
[load-target]
upper = 0.65
lower = 0.50
[temperature]
throttling = 80
throttling_recovery = 75
[[safe-points]]
frequency = 500
voltage = 700
[[safe-points]]
frequency = 1000
voltage = 800
[[safe-points]]
frequency = 1175
voltage = 850
[[safe-points]]
frequency = 1500
voltage = 900
[[safe-points]]
frequency = 1600
voltage = 910
[[safe-points]]
frequency = 1700
voltage = 920
[[safe-points]]
frequency = 1850
voltage = 930
[[safe-points]]
frequency = 2000
voltage = 960
EOF
}

write_gpu_overclock_2100mhz() { cat > "$GPU_TMPFILE" <<'EOF'
[dbus]
enabled = true
[timing.intervals]
sample = 250
adjust = 100_000
[gpu-usage]
fix-metrics = true
method = "busy-flag"
flush-every = 10
[gpu]
set-method = "smu"
[frequency-range]
min = 500
max = 2100
[timing.ramp-rates]
normal = 1
burst = 50
[timing]
burst-samples = 60
down-events = 5
[frequency-thresholds]
adjust = 10
[load-target]
upper = 0.65
lower = 0.50
[temperature]
throttling = 80
throttling_recovery = 75
[[safe-points]]
frequency = 500
voltage = 700
[[safe-points]]
frequency = 1000
voltage = 800
[[safe-points]]
frequency = 1175
voltage = 850
[[safe-points]]
frequency = 1500
voltage = 900
[[safe-points]]
frequency = 1600
voltage = 910
[[safe-points]]
frequency = 1700
voltage = 920
[[safe-points]]
frequency = 1850
voltage = 930
[[safe-points]]
frequency = 2000
voltage = 960
[[safe-points]]
frequency = 2050
voltage = 980
[[safe-points]]
frequency = 2100
voltage = 1000
EOF
}

write_gpu_overclock_2300mhz() { cat > "$GPU_TMPFILE" <<'EOF'
[dbus]
enabled = true
[timing.intervals]
sample = 250
adjust = 100_000
[gpu-usage]
fix-metrics = true
method = "busy-flag"
flush-every = 10
[gpu]
set-method = "smu"
[frequency-range]
min = 500
max = 2300
[timing.ramp-rates]
normal = 1
burst = 50
[timing]
burst-samples = 60
down-events = 5
[frequency-thresholds]
adjust = 10
[load-target]
upper = 0.65
lower = 0.50
[temperature]
throttling = 90
throttling_recovery = 85
[[safe-points]]
frequency = 500
voltage = 700
[[safe-points]]
frequency = 1000
voltage = 800
[[safe-points]]
frequency = 1175
voltage = 850
[[safe-points]]
frequency = 1500
voltage = 900
[[safe-points]]
frequency = 1600
voltage = 910
[[safe-points]]
frequency = 1700
voltage = 920
[[safe-points]]
frequency = 1850
voltage = 930
[[safe-points]]
frequency = 2000
voltage = 960
[[safe-points]]
frequency = 2050
voltage = 980
[[safe-points]]
frequency = 2100
voltage = 1000
[[safe-points]]
frequency = 2125
voltage = 1020
[[safe-points]]
frequency = 2150
voltage = 1035
[[safe-points]]
frequency = 2200
voltage = 1050
[[safe-points]]
frequency = 2250
voltage = 1050
[[safe-points]]
frequency = 2300
voltage = 1075
EOF
}

write_gpu_overclock_2350mhz() { cat > "$GPU_TMPFILE" <<'EOF'
[dbus]
enabled = true
[timing.intervals]
sample = 250
adjust = 100_000
[gpu-usage]
fix-metrics = true
method = "busy-flag"
flush-every = 10
[gpu]
set-method = "smu"
[frequency-range]
min = 500
max = 2350
[timing.ramp-rates]
normal = 1
burst = 50
[timing]
burst-samples = 60
down-events = 5
[frequency-thresholds]
adjust = 10
[load-target]
upper = 0.65
lower = 0.50
[temperature]
throttling = 90
throttling_recovery = 85
[[safe-points]]
frequency = 500
voltage = 700
[[safe-points]]
frequency = 1000
voltage = 800
[[safe-points]]
frequency = 1175
voltage = 850
[[safe-points]]
frequency = 1500
voltage = 900
[[safe-points]]
frequency = 1600
voltage = 910
[[safe-points]]
frequency = 1700
voltage = 920
[[safe-points]]
frequency = 1850
voltage = 930
[[safe-points]]
frequency = 2000
voltage = 960
[[safe-points]]
frequency = 2050
voltage = 980
[[safe-points]]
frequency = 2100
voltage = 1000
[[safe-points]]
frequency = 2125
voltage = 1020
[[safe-points]]
frequency = 2150
voltage = 1035
[[safe-points]]
frequency = 2200
voltage = 1050
[[safe-points]]
frequency = 2250
voltage = 1050
[[safe-points]]
frequency = 2300
voltage = 1075
[[safe-points]]
frequency = 2350
voltage = 1100
EOF
}

install_cpu() {
    cp "$CPU_TMPFILE" "$CPU_DEST"
    systemctl daemon-reload
    systemctl restart "$CPU_SERVICE"
    if systemctl is-active --quiet "$CPU_SERVICE"; then
        print_info "CPU service is running."
    else
        print_error "CPU service failed to start! Check: journalctl -u $CPU_SERVICE"
    fi
}

install_gpu() {
    if [[ -f "${1:-}" ]]; then
        cp "$1" "$GPU_DEST"
    fi
    # Safety net: dbus.enabled must be true for the governor's D-Bus
    # interface to come up (community-reported default was left unset).
    if [[ -f "$GPU_DEST" ]] && ! grep -q '^\[dbus\]' "$GPU_DEST"; then
        printf '[dbus]\nenabled = true\n' | cat - "$GPU_DEST" > "${GPU_DEST}.tmp" && mv "${GPU_DEST}.tmp" "$GPU_DEST"
    fi
    gpu_governor_restart
}

oc_edit_cpu_config_nano() {
    print_step "03-E" "Opening CPU Config in nano"
    if [[ ! -f "$CPU_DEST" ]]; then
        print_error "Configuration file not found at $CPU_DEST"
        return 1
    fi
    # nano is a full-screen program; stdout is a pipe (into tee, for the run
    # log) at this point, which breaks ncurses' keypad/cursor addressing and
    # makes arrow keys fail to navigate. Talk to the real terminal directly.
    nano "$CPU_DEST" < /dev/tty > /dev/tty 2>&1 || true
    if confirm "Would you like to restart the CPU service to apply changes?"; then
        systemctl daemon-reload
        systemctl restart "$CPU_SERVICE"
        if systemctl is-active --quiet "$CPU_SERVICE"; then
            print_success "CPU service restarted successfully."
        else
            print_error "CPU service failed to start! Check: journalctl -u $CPU_SERVICE"
        fi
    fi
}

oc_edit_gpu_config_nano() {
    print_step "03-E" "Opening GPU Config in nano"
    if [[ ! -f "$GPU_DEST" ]]; then
        print_error "Configuration file not found at $GPU_DEST"
        return 1
    fi
    # See the comment in oc_edit_cpu_config_nano: force the real TTY so
    # ncurses keypad/cursor addressing (arrow-key navigation) works.
    nano "$GPU_DEST" < /dev/tty > /dev/tty 2>&1 || true
    if confirm "Would you like to restart the GPU service to apply changes?"; then
        gpu_governor_restart "GPU service restarted successfully."
    fi
}

oc_run_bc250_detect() {
    print_step "03-D" "Run bc250-detect (auto-tune CPU undervolt)"
    echo -e "  ${DIM}Stress-tests the CPU at increasing frequency steps to find the lowest stable${RESET}"
    echo -e "  ${DIM}SMU voltage-curve scale ('scale' in overclock.conf) for your target frequency/voltage.${RESET}"
    echo -e "  ${YELLOW}⚠  Re-run this after enabling/disabling CPU Core Unlock (Install Manual 9) — the${RESET}"
    echo -e "  ${YELLOW}⚠  extra 2 cores change the CPU's power/thermal profile, so a scale tuned for 6c/12t${RESET}"
    echo -e "  ${YELLOW}⚠  may no longer be the safest/optimal undervolt for 8c/16t (or vice-versa).${RESET}"
    echo -e "  ${YELLOW}⚠  This runs a real stress test (several minutes) and pushes CPU voltage/frequency${RESET}"
    echo -e "  ${YELLOW}⚠  toward your limits. Monitor temperatures; abort (Ctrl+C) if anything looks wrong.${RESET}"
    echo ""

    export PATH="$BC250_PIPX_BIN_DIR:$PATH:/root/.local/bin:${REAL_HOME:-/root}/.local/bin"
    command -v pipx &>/dev/null && eval "$(pipx ensurepath --shell 2>/dev/null || true)" || true
    if ! command -v bc250-detect &>/dev/null; then
        fail_with_log "bc250-detect not found in PATH. Install the CPU Governor first (Install Manual 1)." "bc250-detect — missing"
        return 1
    fi
    if ! command -v stress &>/dev/null; then
        fail_with_log "'stress' not found in PATH — bc250-detect needs it to load the CPU. Install the CPU Governor first (Install Manual 1)." "bc250-detect — missing stress"
        return 1
    fi
    if ! stress --version &>/dev/null; then
        fail_with_log "'stress' is installed but not runnable (exec format error — corrupt package?). Reinstall it: sudo pacman -S stress" "bc250-detect — broken stress binary"
        return 1
    fi

    local cpu_dir="$EXTERNAL_DIR/bc250_smu_oc"
    if [[ ! -d "$cpu_dir" ]]; then
        fail_with_log "Vendored bc250_smu_oc repository not found at $cpu_dir." "bc250-detect — missing vendored repo"
        return 1
    fi

    local d_freq d_vid d_temp
    read -rp "$(echo -e "  ${BOLD}${WHITE}Target CPU frequency in MHz [3500]:${RESET} ")" d_freq
    d_freq="${d_freq:-3500}"
    read -rp "$(echo -e "  ${BOLD}${WHITE}CPU core voltage limit in mV [1000]:${RESET} ")" d_vid
    d_vid="${d_vid:-1000}"
    read -rp "$(echo -e "  ${BOLD}${WHITE}CPU/GPU temperature limit in °C [90]:${RESET} ")" d_temp
    d_temp="${d_temp:-90}"

    if ! [[ "$d_freq" =~ ^[0-9]+$ && "$d_vid" =~ ^[0-9]+$ && "$d_temp" =~ ^[0-9]+$ ]]; then
        print_error "Frequency, voltage and temperature must all be plain numbers."
        return 1
    fi

    if ! confirm "Run bc250-detect at ${d_freq}MHz / ${d_vid}mV / ${d_temp}°C now?"; then
        print_info "Cancelled."
        return 0
    fi

    cd "$cpu_dir" || return 1
    print_info "Running bc250-detect..."
    bc250-detect --frequency "$d_freq" --vid "$d_vid" --temp "$d_temp" --keep || {
        fail_with_log "bc250-detect failed or was interrupted — see output above." "bc250-detect"
        cd - >/dev/null || true
        return 1
    }
    print_success "bc250-detect finished. New settings saved to $cpu_dir/overclock.conf."

    if confirm "Apply this new profile now and (re)install the CPU governor service?"; then
        bc250-apply --install overclock.conf || {
            fail_with_log "bc250-apply failed." "bc250-detect — apply"
            cd - >/dev/null || true
            return 1
        }
        cd - >/dev/null || true
        systemctl daemon-reload 2>/dev/null || true
        systemctl enable --now bc250-smu-oc.service || {
            fail_with_log "Failed to enable/restart the CPU governor service." "bc250-detect — enable service"
            return 1
        }
        print_success "CPU governor updated with the new bc250-detect profile."
    else
        cd - >/dev/null || true
        print_info "Not applied. Edit $cpu_dir/overclock.conf and run 'bc250-apply --install overclock.conf' yourself, or re-run this option (D) later."
    fi
}

oc_active_profile() {
    local cpu_freq="" gpu_freq="" cpu_temp="" label=""
    if [[ -f "$CPU_DEST" ]]; then
        cpu_freq=$(awk -F'= ' '/^frequency/{print $2}' "$CPU_DEST" 2>/dev/null | tr -d ' ')
        cpu_temp=$(awk -F'= ' '/^max_temperature/{print $2}' "$CPU_DEST" 2>/dev/null | tr -d ' ')
    fi
    if [[ -f "$GPU_DEST" ]]; then
        gpu_freq=$(awk -F'= ' '/^frequency/{print $2}' "$GPU_DEST" 2>/dev/null | tr -d ' ' | tail -1)
    fi
    if [[ -n "$cpu_freq" && -n "$gpu_freq" ]]; then
        label="CPU ${cpu_freq}MHz / GPU ${gpu_freq}MHz"
        [[ -n "$cpu_temp" ]] && label+=" / max ${cpu_temp}°C"
        echo "$label"
    else
        echo "Unknown (configs not found)"
    fi
}

oc_match_preset() {
    local cpu_freq gpu_freq gpu_volt
    [[ ! -f "$CPU_DEST" || ! -f "$GPU_DEST" ]] && echo "Unknown" && return
    cpu_freq=$(awk -F'= ' '/^frequency/{print $2}' "$CPU_DEST" 2>/dev/null | tr -d ' ')
    gpu_freq=$(awk -F'= ' '/^frequency/{print $2}' "$GPU_DEST" 2>/dev/null | tr -d ' ' | tail -1)
    gpu_volt=$(awk -F'= ' '/^voltage/{print $2}' "$GPU_DEST" 2>/dev/null | tr -d ' ' | tail -1)

    local preset_cpu_freqs=(3500 3500 3500 3500 3500 3500 3500 3850 4000)
    local preset_gpu_freqs=(1500 1600 1600 1750 1850 2000 2100 2100 2350)
    local preset_gpu_volts=("" 910 856 "" "" "" "" "" "")

    for i in "${!PRESET_NAMES[@]}"; do
        if [[ "$cpu_freq" == "${preset_cpu_freqs[$i]}" && "$gpu_freq" == "${preset_gpu_freqs[$i]}" ]]; then
            if [[ -n "${preset_gpu_volts[$i]}" && "$gpu_volt" != "${preset_gpu_volts[$i]}" ]]; then
                continue
            fi
            echo "${PRESET_NAMES[$i]}"
            return
        fi
    done
    echo "Custom"
}

PRESET_NAMES=("Stock" "Mild" "Mild (undervolt)" "Moderate" "Strong" "Aggressive" "Extreme I ⚠" "Extreme II ⚠" "Extreme III ⚠")
PRESET_DESCS=(
    "CPU 3.5GHz, GPU 1500MHz — 80°C"
    "CPU 3.5GHz, GPU 1600MHz — 80°C"
    "CPU 3.5GHz, GPU 1600MHz undervolt — 80°C"
    "CPU 3.5GHz, GPU 1750MHz — 80°C"
    "CPU 3.5GHz, GPU 1850MHz — 80°C"
    "CPU 3.5GHz, GPU 2000MHz — 80°C"
    "CPU 3.5GHz, GPU 2100MHz — 80°C"
    "CPU 3.85GHz, GPU 2100MHz — 80°C"
    "CPU 4GHz, GPU 2350MHz — 90°C"
)
PRESET_CPU_WRITERS=(write_cpu_undervolt_3_5ghz write_cpu_undervolt_3_5ghz write_cpu_undervolt_3_5ghz write_cpu_undervolt_3_5ghz write_cpu_undervolt_3_5ghz write_cpu_undervolt_3_5ghz write_cpu_undervolt_3_5ghz write_cpu_overclock_3_85ghz write_cpu_overclock_4ghz)
PRESET_GPU_WRITERS=(write_gpu_overclock_1500mhz write_gpu_overclock_1600mhz write_gpu_overclock_1600mhz_undervolt write_gpu_overclock_1750mhz write_gpu_overclock_1850mhz write_gpu_overclock_2000mhz write_gpu_overclock_2100mhz write_gpu_overclock_2100mhz write_gpu_overclock_2350mhz)
PRESET_HIGH_RISK_THRESHOLD=6

CPU_NAMES=("Undervolt 3.5 GHz (stock)" "Overclock 3.85 GHz" "Overclock 4 GHz")
CPU_DESCS=("3500 MHz, scale -22, max 80°C" "3850 MHz, scale -30, max 90°C" "4000 MHz, scale -37, max 90°C")
CPU_WRITERS=(write_cpu_undervolt_3_5ghz write_cpu_overclock_3_85ghz write_cpu_overclock_4ghz)

GPU_NAMES=("1500 MHz" "1600 MHz" "1750 MHz" "1850 MHz" "2000 MHz" "2100 MHz ⚠" "2300 MHz ⚠" "2350 MHz ⚠")
GPU_DESCS=(
    "throttle 80°C — conservative"
    "throttle 80°C — moderate-low"
    "throttle 80°C — moderate"
    "throttle 80°C — moderate-high"
    "throttle 80°C — standard ceiling"
    "throttle 80°C — HIGH RISK"
    "throttle 90°C — HIGH RISK"
    "throttle 90°C — HIGH RISK"
)
GPU_WRITERS=(write_gpu_overclock_1500mhz write_gpu_overclock_1600mhz write_gpu_overclock_1750mhz write_gpu_overclock_1850mhz write_gpu_overclock_2000mhz write_gpu_overclock_2100mhz write_gpu_overclock_2300mhz write_gpu_overclock_2350mhz)
GPU_HIGH_RISK_THRESHOLD=5

oc_warn_high_risk() {
    echo ""
    echo -e "  ${BOLD}${RED}⚠  WARNING: HIGH-RISK OVERCLOCK PROFILE${RESET}"
    echo ""
    echo -e "  ${WHITE}Unlocking additional compute units (38-40 CU) significantly increases"
    echo -e "  power draw. Combined with high GPU frequencies, this can exceed the"
    echo -e "  safe capacity of your power delivery hardware. The 8-pin connector"
    echo -e "  and its wiring are particularly vulnerable — overloading them can"
    echo -e "  cause the connector to melt or the wires to overheat, resulting in"
    echo -e "  permanent damage or fire risk."
    echo ""
    echo -e "  Only proceed if you have verified your PSU, cabling, and cooling"
    echo -e "  can handle the increased load of your CU configuration.${RESET}"
    echo ""
    echo -e "  ${DIM}Type ${RESET}${BOLD}${YELLOW}OC${RESET}${DIM} to accept full responsibility and proceed, or press Enter to cancel.${RESET}"
    echo ""
    read -rp "  → " ack
    if [[ "$ack" == "OC" ]]; then
        return 0
    else
        print_info "Cancelled."
        return 1
    fi
}

oc_print_summary() {
    local cpu_name="$1" cpu_desc="$2" gpu_name="$3" gpu_desc="$4"
    local custom_temp="${5:-}"
    echo ""
    echo -e "  ${BOLD}${WHITE}Summary:${RESET}"
    echo -e "  ${CYAN}CPU${RESET}  ${cpu_name} — ${cpu_desc}"
    echo -e "  ${CYAN}GPU${RESET}  ${gpu_name} — ${gpu_desc}"
    [[ -n "$custom_temp" ]] && echo -e "  ${CYAN}TMP${RESET}  Temperature override: ${custom_temp}°C (CPU max & GPU throttle)"
    echo ""
}

oc_apply_preset() {
    local idx=$(( $1 - 1 ))
    local name="${PRESET_NAMES[$idx]}"
    local desc="${PRESET_DESCS[$idx]}"

    echo ""
    echo -e "  ${BOLD}${WHITE}Selected:${RESET} ${name} — ${desc}"
    echo ""

    if (( idx >= PRESET_HIGH_RISK_THRESHOLD )); then
        oc_warn_high_risk || return 0
    fi

    if ! confirm "Apply this preset?"; then
        print_info "Cancelled."
        return 0
    fi

    echo ""
    print_info "Writing and installing CPU config..."
    "${PRESET_CPU_WRITERS[$idx]}"
    install_cpu

    print_info "Writing and installing GPU config..."
    "${PRESET_GPU_WRITERS[$idx]}"
    install_gpu "$GPU_TMPFILE"

    echo ""
    print_success "Preset '${name}' applied!"
    echo -e "  ${CYAN}CPU${RESET}  $(awk -F'= ' '/^frequency/{print $2}' "$CPU_DEST" | tr -d ' ')MHz"
    echo -e "  ${CYAN}GPU${RESET}  $(awk -F'= ' '/^frequency/{print $2}' "$GPU_DEST" | tr -d ' ' | tail -1)MHz"
    echo -e "  ${CYAN}TMP${RESET}  $(awk -F'= ' '/^max_temperature/{print $2}' "$CPU_DEST" | tr -d ' ')°C"
    echo ""
}

oc_prompt_temperature() {
    local default="$1"
    while true; do
        read -rp "$(echo -e "  ${WHITE}Max temperature °C (60-100, default ${default}, 0=cancel):${RESET} ")" t
        [[ "$t" =~ ^[0-9]+$ ]] || { echo "  Invalid input."; continue; }
        [[ "$t" -eq 0 ]] && return 1
        (( t >= 60 && t <= 100 )) || { echo "  Out of range (60-100)."; continue; }
        TEMP_RESULT="$t"
        return 0
    done
}

oc_apply_custom() {
    echo ""
    print_section "CPU Profiles"
    for i in "${!CPU_NAMES[@]}"; do
        print_item "$((i+1))" "${CPU_NAMES[$i]}" "${CPU_DESCS[$i]}"
    done
    echo ""
    read -rp "$(echo -e "  ${BOLD}${WHITE}Select CPU profile (0=cancel):${RESET} ")" cpu_choice
    [[ "$cpu_choice" =~ ^[0-9]+$ ]] || { print_error "Invalid input."; return 1; }
    [[ "$cpu_choice" -eq 0 ]] && { print_info "Cancelled."; return 0; }
    (( cpu_choice >= 1 && cpu_choice <= ${#CPU_NAMES[@]} )) || { print_error "Invalid selection."; return 1; }

    echo ""
    print_section "GPU Profiles"
    for i in "${!GPU_NAMES[@]}"; do
        print_item "$((i+1))" "${GPU_NAMES[$i]}" "${GPU_DESCS[$i]}"
    done
    echo ""
    read -rp "$(echo -e "  ${BOLD}${WHITE}Select GPU profile (0=cancel):${RESET} ")" gpu_choice
    [[ "$gpu_choice" =~ ^[0-9]+$ ]] || { print_error "Invalid input."; return 1; }
    [[ "$gpu_choice" -eq 0 ]] && { print_info "Cancelled."; return 0; }
    (( gpu_choice >= 1 && gpu_choice <= ${#GPU_NAMES[@]} )) || { print_error "Invalid selection."; return 1; }

    local cpu_idx=$(( cpu_choice - 1 )) gpu_idx=$(( gpu_choice - 1 ))
    local custom_temp=""

    if (( gpu_idx >= GPU_HIGH_RISK_THRESHOLD )); then
        oc_warn_high_risk || return 0
    fi

    echo ""
    read -rp "$(echo -e "  ${WHITE}Override temperature limit? [y/N]:${RESET} ")" yn
    if [[ "$yn" =~ ^[Yy]$ ]]; then
        local default_temp=80
        (( gpu_idx >= 2 )) && default_temp=90
        oc_prompt_temperature "$default_temp" || { print_info "Cancelled."; return 0; }
        custom_temp="$TEMP_RESULT"
    fi

    oc_print_summary \
        "${CPU_NAMES[$cpu_idx]}" "${CPU_DESCS[$cpu_idx]}" \
        "${GPU_NAMES[$gpu_idx]}" "${GPU_DESCS[$gpu_idx]}" \
        "$custom_temp"

    if ! confirm "Apply this custom profile?"; then
        print_info "Cancelled."
        return 0
    fi

    echo ""
    print_info "Writing and installing CPU config..."
    "${CPU_WRITERS[$cpu_idx]}"
    [[ -n "$custom_temp" ]] && sed -i "s/^max_temperature = .*/max_temperature = ${custom_temp}/" "$CPU_TMPFILE"
    install_cpu

    print_info "Writing and installing GPU config..."
    "${GPU_WRITERS[$gpu_idx]}"
    if [[ -n "$custom_temp" ]]; then
        local recovery=$(( custom_temp - 5 ))
        sed -i "s/^throttling = .*/throttling = ${custom_temp}/" "$GPU_TMPFILE"
        sed -i "s/^throttling_recovery = .*/throttling_recovery = ${recovery}/" "$GPU_TMPFILE"
    fi
    install_gpu "$GPU_TMPFILE"

    echo ""
    print_success "Custom profile applied!"
    echo -e "  ${CYAN}CPU${RESET}  $(awk -F'= ' '/^frequency/{print $2}' "$CPU_DEST" | tr -d ' ')MHz  /  max $(awk -F'= ' '/^max_temperature/{print $2}' "$CPU_DEST" | tr -d ' ')°C"
    echo -e "  ${CYAN}GPU${RESET}  $(awk -F'= ' '/^frequency/{print $2}' "$GPU_DEST" | tr -d ' ' | tail -1)MHz  /  throttle $(awk -F'= ' '/^throttling /{print $2}' "$GPU_DEST" | tr -d ' ')°C"
    echo ""
}

run_overclock_menu() {
    while true; do
        print_banner
        print_section "Performance Profile Menu"
        echo -e "  ${DIM}Active: $(oc_match_preset) — $(oc_active_profile)${RESET}"
        echo ""
        print_section "Standard Profiles"
        for i in "${!PRESET_NAMES[@]}"; do
            (( i >= PRESET_HIGH_RISK_THRESHOLD )) && continue
            print_item "$((i+1))" "${PRESET_NAMES[$i]}" "${PRESET_DESCS[$i]}"
        done
        echo ""
        print_section "High-Risk Profiles  ⚠  Requires OC acknowledgement"
        for i in "${!PRESET_NAMES[@]}"; do
            (( i < PRESET_HIGH_RISK_THRESHOLD )) && continue
            print_item "$((i+1))" "${PRESET_NAMES[$i]}" "${PRESET_DESCS[$i]}"
        done
        echo ""
        print_section "Advanced"
        print_item "C" "Custom"          "Mix & match CPU and GPU profiles"
        print_item "E" "Edit GPU Config" "Manually edit GPU config with nano"
        print_item "F" "Edit CPU Config" "Manually edit CPU config with nano"
        print_item "D" "Run bc250-detect" "Auto-tune CPU undervolt (re-run after CPU Core Unlock)"
        print_item "0" "Back"            ""
        echo ""
        echo -e "  ${BOLD}${CYAN}═════════════════════════════════════════════════════════════════════${RESET}"
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" oc_choice

        case "${oc_choice^^}" in
            C) oc_apply_custom;         press_enter ;;
            E) oc_edit_gpu_config_nano; press_enter ;;
            F) oc_edit_cpu_config_nano; press_enter ;;
            D) oc_run_bc250_detect;     press_enter ;;
            0) return 0 ;;
            *)
                if [[ "$oc_choice" =~ ^[0-9]+$ ]] && (( oc_choice >= 1 && oc_choice <= ${#PRESET_NAMES[@]} )); then
                    oc_apply_preset "$oc_choice"
                    press_enter
                else
                    print_error "Invalid selection: '$oc_choice'"
                    sleep 1
                fi
                ;;
        esac
    done
}

# ==============================================================================
# STATUS
# ==============================================================================

run_status() {
    print_banner
    print_section "System Status"

    local CPU_CONF="/etc/bc250-smu-oc.conf"
    local GPU_CONF="/etc/cyan-skillfish-governor-smu/config.toml"

    echo -e "  ${BOLD}${YELLOW}Kernel${RESET}            $(uname -r)"
    echo ""

    print_section "Overclock"
    echo -e "  ${DIM}Active: $(oc_match_preset) — $(oc_active_profile)${RESET}"
    echo ""

    if [[ -f "$CPU_CONF" ]]; then
        local cpu_freq cpu_scale cpu_temp
        cpu_freq=$(awk -F'= ' '/^frequency/{print $2}' "$CPU_CONF" | tr -d ' ')
        cpu_scale=$(awk -F'= ' '/^scale/{print $2}' "$CPU_CONF" | tr -d ' ')
        cpu_temp=$(awk -F'= ' '/^max_temperature/{print $2}' "$CPU_CONF" | tr -d ' ')
        echo -e "  ${CYAN}CPU Profile${RESET}       ${cpu_freq}MHz  scale ${cpu_scale}  max ${cpu_temp}°C"
    else
        echo -e "  ${CYAN}CPU Profile${RESET}       ${DIM}config not found${RESET}"
    fi

    if [[ -f "$GPU_CONF" ]]; then
        local gpu_freq gpu_throttle
        gpu_freq=$(awk -F'= ' '/^frequency/{print $2}' "$GPU_CONF" | tr -d ' ' | tail -1)
        gpu_throttle=$(awk -F'= ' '/^throttling /{print $2}' "$GPU_CONF" | tr -d ' ')
        echo -e "  ${CYAN}GPU Profile${RESET}       ${gpu_freq}MHz  throttle ${gpu_throttle}°C"
    else
        echo -e "  ${CYAN}GPU Profile${RESET}       ${DIM}config not found${RESET}"
    fi

    local cpu_svc_enabled cpu_svc_result gpu_svc_state
    cpu_svc_enabled=$(systemctl is-enabled bc250-smu-oc.service 2>/dev/null || echo "disabled")
    cpu_svc_result=$(systemctl show bc250-smu-oc.service --property=ExecMainStatus --value 2>/dev/null || echo "unknown")
    gpu_svc_state=$(systemctl is-active cyan-skillfish-governor-smu.service 2>/dev/null || echo "unknown")

    local cpu_icon gpu_icon cpu_label
    if [[ "$cpu_svc_enabled" == "enabled" && "$cpu_svc_result" == "0" ]]; then
        cpu_icon="$ICON_OK"; cpu_label="${GREEN}enabled (applied successfully)${RESET}"
    elif [[ "$cpu_svc_enabled" == "enabled" ]]; then
        cpu_icon="$ICON_WARN"; cpu_label="${YELLOW}enabled (exit code: ${cpu_svc_result})${RESET}"
    else
        cpu_icon="$ICON_WARN"; cpu_label="${YELLOW}disabled${RESET}"
    fi
    if [[ "$gpu_svc_state" == "active" ]]; then gpu_icon="$ICON_OK"; else gpu_icon="$ICON_WARN"; fi
    echo -e "  ${CYAN}CPU Service${RESET}       ${cpu_icon} ${cpu_label}"
    echo -e "  ${CYAN}GPU Service${RESET}       ${gpu_icon} $([[ "$gpu_svc_state" == "active" ]] && echo -e "${GREEN}${gpu_svc_state}${RESET}" || echo -e "${YELLOW}${gpu_svc_state}${RESET}")"

    if mitigations_currently_off; then
        echo -e "  ${CYAN}CPU Mitigations${RESET}   ${ICON_OK} ${GREEN}disabled${RESET} (mitigations=off set in GRUB)"
    else
        echo -e "  ${CYAN}CPU Mitigations${RESET}   ${ICON_WARN} ${YELLOW}enabled${RESET} (default — disable for max performance)"
    fi

    if core_unlock_persist_installed; then
        if core_unlock_cores_active; then
            echo -e "  ${CYAN}CPU Core Unlock${RESET}   ${ICON_OK} ${GREEN}8c/16t active${RESET} ($(nproc --all) threads, boot service enabled)"
        else
            local core_unlock_auto_hint="reboot to pick up all 8 cores"
            [[ -f "$CORE_UNLOCK_CONF" ]] && grep -q '^AUTO_REBOOT=yes' "$CORE_UNLOCK_CONF" 2>/dev/null \
                && core_unlock_auto_hint="auto-reboot enabled, should self-correct shortly"
            echo -e "  ${CYAN}CPU Core Unlock${RESET}   ${ICON_WARN} ${YELLOW}boot service enabled, still 6c/12t${RESET} ($core_unlock_auto_hint)"
        fi
    else
        if core_unlock_cores_active; then
            echo -e "  ${CYAN}CPU Core Unlock${RESET}   ${YELLOW}boot service removed, but 8c/16t still active${RESET} ($(nproc --all) threads — mask persists until a real cold power-off)"
        else
            echo -e "  ${CYAN}CPU Core Unlock${RESET}   ${DIM}not installed (6c/12t, SteamOS default)${RESET}"
        fi
    fi

    if ram_split_installed; then
        local uma_now
        uma_now=$(ram_split_current_uma 2>/dev/null) || uma_now=""
        echo -e "  ${CYAN}RAM/VRAM Split${RESET}    ${ICON_OK} ${GREEN}UMA_SIZE=${uma_now:-?}MB${RESET}, ttm.pages_limit ceiling active"
    else
        echo -e "  ${CYAN}RAM/VRAM Split${RESET}    ${DIM}not installed (stock ${RAM_SPLIT_STOCK_UMA_MB}MB split, SteamOS default)${RESET}"
    fi

    echo ""
    print_section "Swap & ZRAM/ZSWAP"

    local swap_mb; swap_mb=$(swapfile_size_mb)
    if (( swap_mb > SWAPFILE_STOCK_SIZE_MB )); then
        echo -e "  ${CYAN}Swapfile${RESET}          ${ICON_OK} ${GREEN}$(( swap_mb / 1024 ))G${RESET} at $SWAPFILE_PATH"
    else
        echo -e "  ${CYAN}Swapfile${RESET}          ${DIM}${swap_mb}M (SteamOS default) at $SWAPFILE_PATH${RESET}"
    fi

    if zram_currently_disabled && zswap_currently_on; then
        echo -e "  ${CYAN}ZRAM/ZSWAP${RESET}        ${ICON_OK} ${GREEN}ZRAM off / ZSWAP on${RESET} (lz4)"
    elif zram_currently_disabled; then
        echo -e "  ${CYAN}ZRAM/ZSWAP${RESET}        ${ICON_WARN} ${YELLOW}ZRAM off / ZSWAP configured but inactive${RESET}"
    else
        echo -e "  ${CYAN}ZRAM/ZSWAP${RESET}        ${DIM}ZRAM on / ZSWAP off (SteamOS default)${RESET}"
    fi

    echo ""
    print_section "Sensors & Fan Control"

    local sens_driver sens_icon sens_color
    sens_driver="$(sensors_active_driver)"
    case "$sens_driver" in
        nct6687) sens_icon="$ICON_OK";   sens_color="$GREEN";  sens_driver="nct6687 (loaded — full PWM control)" ;;
        nct6683) sens_icon="$ICON_WARN"; sens_color="$YELLOW"; sens_driver="nct6683 (loaded — read-only)" ;;
        *)       sens_icon="$ICON_WARN"; sens_color="$YELLOW"; sens_driver="not loaded" ;;
    esac
    echo -e "  ${CYAN}Sensor Driver${RESET}     ${sens_icon} ${sens_color}${sens_driver}${RESET}"

    local cc_svc_state cc_icon cc_color
    cc_svc_state=$(systemctl is-active coolercontrold.service 2>/dev/null || echo "not installed")
    if [[ "$cc_svc_state" == "active" ]]; then cc_icon="$ICON_OK"; cc_color="$GREEN"; else cc_icon="$ICON_WARN"; cc_color="$YELLOW"; fi
    echo -e "  ${CYAN}CoolerControl${RESET}     ${cc_icon} ${cc_color}${cc_svc_state}${RESET}"

    local olh_svc_state olh_icon olh_color
    olh_svc_state=$(systemctl is-active openlinkhub.service 2>/dev/null || echo "not installed")
    if [[ "$olh_svc_state" == "active" ]]; then olh_icon="$ICON_OK"; olh_color="$GREEN"; else olh_icon="$ICON_WARN"; olh_color="$YELLOW"; fi
    echo -e "  ${CYAN}OpenLinkHub${RESET}       ${olh_icon} ${olh_color}${olh_svc_state}${RESET}"

    local xbox_icon xbox_color xbox_label
    xbox_label="$(xbox_adapter_status_label)"
    case "$xbox_label" in
        loaded) xbox_icon="$ICON_OK"; xbox_color="$GREEN" ;;
        "installed (not loaded)") xbox_icon="$ICON_WARN"; xbox_color="$YELLOW" ;;
        *) xbox_icon="$DIM"; xbox_color="$DIM" ;;
    esac
    echo -e "  ${CYAN}Xbox Wireless Adapter${RESET} ${xbox_icon} ${xbox_color}${xbox_label}${RESET}"

    echo ""
    print_section "Community Fixes"

    local acpi_icon acpi_color acpi_label
    if acpi_fix_installed; then
        if compgen -G /sys/devices/system/cpu/cpu0/cpufreq >/dev/null; then
            acpi_icon="$ICON_OK"; acpi_color="$GREEN"; acpi_label="active (C/P-states present)"
        else
            acpi_icon="$ICON_WARN"; acpi_color="$YELLOW"; acpi_label="installed — reboot pending"
        fi
    else
        acpi_icon="$DIM"; acpi_color="$DIM"; acpi_label="not installed"
    fi
    echo -e "  ${CYAN}ACPI Fix${RESET}          ${acpi_icon} ${acpi_color}${acpi_label}${RESET}"

    local audio_icon audio_color audio_label resolved_amdgpu
    resolved_amdgpu=$(modinfo -F filename amdgpu 2>/dev/null || echo "")
    if [[ "$resolved_amdgpu" == *"/updates/"* ]]; then
        audio_icon="$ICON_OK"; audio_color="$GREEN"; audio_label="patched module active"
    else
        audio_icon="$DIM"; audio_color="$DIM"; audio_label="stock amdgpu.ko"
    fi
    echo -e "  ${CYAN}DP Audio/Video Fix${RESET} ${audio_icon} ${audio_color}${audio_label}${RESET}"

    # Kernel side: VK_DRIVER_FILES pointing at bc250-gfx1013 is the marker
    # written by the gfx1013 install (audio-only fixes don't set it).
    local gfx1013_icon gfx1013_color gfx1013_label gfx1013_mesa_ok=0 gfx1013_kernel_ok=0
    compgen -G "/opt/bc250-gfx1013/*/share/vulkan/icd.d/radeon_icd.x86_64.json" >/dev/null 2>&1 && gfx1013_mesa_ok=1
    grep -q "VK_DRIVER_FILES=.*bc250-gfx1013" /etc/environment 2>/dev/null && gfx1013_kernel_ok=1
    if (( gfx1013_kernel_ok && gfx1013_mesa_ok )); then
        if [[ "$resolved_amdgpu" == *"/updates/"* ]]; then
            gfx1013_icon="$ICON_OK"; gfx1013_color="$GREEN"; gfx1013_label="kernel + Mesa/RADV active"
        else
            gfx1013_icon="$ICON_WARN"; gfx1013_color="$YELLOW"; gfx1013_label="installed — reboot pending"
        fi
    elif (( gfx1013_kernel_ok || gfx1013_mesa_ok )); then
        gfx1013_icon="$ICON_WARN"; gfx1013_color="$YELLOW"; gfx1013_label="incomplete (kernel or Mesa half missing)"
    else
        gfx1013_icon="$DIM"; gfx1013_color="$DIM"; gfx1013_label="not installed"
    fi
    local gfx1013_src; gfx1013_src=$(cat /opt/bc250-gfx1013/*/BC250_MESA_SOURCE 2>/dev/null | tail -n1)
    [[ -n "$gfx1013_src" ]] && gfx1013_label="$gfx1013_label (Mesa: ${gfx1013_src})"
    echo -e "  ${CYAN}GFX1013 Compute Fix${RESET} ${gfx1013_icon} ${gfx1013_color}${gfx1013_label}${RESET}"
    hdr10plus_installed && echo -e "  ${CYAN}HDR10+ Game Mode${RESET} $(hdr10plus_status_label)"
    game_tune_installed && echo -e "  ${CYAN}Game Tune${RESET} $(game_tune_state)"

    local wifi_icon wifi_color wifi_label
    if aic8800_installed; then
        wifi_icon="$ICON_OK"; wifi_color="$GREEN"
        if [[ "$(aic8800_profile)" == "legacy-mcu1" ]]; then
            wifi_label="installed (DC/DW legacy MCU1)"
        else
            wifi_label="installed (D80 current)"
        fi
    else
        wifi_icon="$DIM"; wifi_color="$DIM"; wifi_label="not installed"
    fi
    echo -e "  ${CYAN}AIC8800 WiFi Driver${RESET} ${wifi_icon} ${wifi_color}${wifi_label}${RESET}"

    local ds5_icon ds5_color ds5_label resolved_hp
    resolved_hp=$(modinfo -F filename hid_playstation 2>/dev/null || echo "")
    if ds5_bridge_fix_installed; then
        if [[ "$resolved_hp" == *"/updates/"* ]]; then
            ds5_icon="$ICON_OK"; ds5_color="$GREEN"; ds5_label="patched module active"
        else
            ds5_icon="$ICON_WARN"; ds5_color="$YELLOW"; ds5_label="installed — reboot pending"
        fi
    else
        ds5_icon="$DIM"; ds5_color="$DIM"; ds5_label="not installed"
    fi
    echo -e "  ${CYAN}DS5 Bridge Fix${RESET}     ${ds5_icon} ${ds5_color}${ds5_label}${RESET}"

    local chord_icon chord_color chord_label
    if ds5_chord_vdf_patched 2>/dev/null; then
        chord_icon="$ICON_OK"; chord_color="$GREEN"; chord_label="patched (QAM enabled)"
    else
        chord_icon="$DIM"; chord_color="$DIM"; chord_label="not patched"
    fi
    echo -e "  ${CYAN}DS5 Chord Config${RESET}  ${chord_icon} ${chord_color}${chord_label}${RESET}"

    local cec_icon cec_color cec_label
    if cec_control_installed; then
        cec_icon="$ICON_OK"; cec_color="$GREEN"; cec_label="configured"
    else
        cec_icon="$DIM"; cec_color="$DIM"; cec_label="not configured"
    fi
    echo -e "  ${CYAN}HDMI-CEC / TV Control${RESET} ${cec_icon} ${cec_color}${cec_label}${RESET}"

    echo ""
    print_section "Audio"

    local ac3_icon ac3_color ac3_label
    if ac3_surround_installed; then
        local uid ac3_active
        uid=$(id -u "$REAL_USER")
        ac3_active=$(sudo -u "$REAL_USER" env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" bash "$AC3_USER_SCRIPT" detect 2>/dev/null | grep "^AC3_ACTIVE=" | cut -d= -f2) || ac3_active=""
        if [[ "$ac3_active" == "yes" ]]; then
            ac3_icon="$ICON_OK"; ac3_color="$GREEN"; ac3_label="installed — AC-3 profile active"
        else
            ac3_icon="$ICON_WARN"; ac3_color="$YELLOW"; ac3_label="installed — profile not active (stereo)"
        fi
    else
        ac3_icon="$DIM"; ac3_color="$DIM"; ac3_label="not installed"
    fi
    echo -e "  ${CYAN}AC-3 Surround${RESET}      ${ac3_icon} ${ac3_color}${ac3_label}${RESET}"

    local dual_icon dual_color dual_label
    if dual_audio_installed; then
        dual_icon="$ICON_OK"; dual_color="$GREEN"; dual_label="installed (v0.15+v0.17)"
    else
        dual_icon="$DIM"; dual_color="$DIM"; dual_label="not installed"
    fi
    echo -e "  ${CYAN}Dual-Output Audio${RESET} ${dual_icon} ${dual_color}${dual_label}${RESET}"

    echo ""
    echo -e "  ${BOLD}${CYAN}═════════════════════════════════════════════════════════════════════${RESET}"
}

# ==============================================================================
# MAIN MENU
# ==============================================================================

install_all_progress_init() { : > "$INSTALL_ALL_PROGRESS"; }
install_all_progress_done() { echo "$1" >> "$INSTALL_ALL_PROGRESS"; }
install_all_progress_is_done() { [[ -f "$INSTALL_ALL_PROGRESS" ]] && grep -Fxq "$1" "$INSTALL_ALL_PROGRESS"; }
install_all_progress_clear() { rm -f "$INSTALL_ALL_PROGRESS"; }

run_install_all_step() {
    local step_num="$1"; shift
    local total_steps="$1"; shift
    local description="$1"; shift
    local step_function="$1"; shift

    if install_all_progress_is_done "$step_function"; then
        print_info "Skipping already completed step: $step_function"
        return 0
    fi

    print_step "$(printf "%02d" $step_num)" "[$step_num/$total_steps] $description"
    "$step_function" "$@" || { print_error "Step $step_function failed — saved progress so you can resume later."; return 1; }
    install_all_progress_done "$step_function"
    echo ""
}

run_install_all() {
    print_step "00" "Install All — Recovery Entries + Swap/ZSWAP + Mitigations + ACPI + RAM/VRAM + Sensor PWM + CoolerControl + Core Unlock + Validation + CPU/GPU Governor + CU Live Manager + Combined Fix + AC-3 Surround + VA-API Video"
    if [[ -f "$INSTALL_ALL_PROGRESS" ]]; then
        if confirm "A previous Install All did not finish. Continue from where it stopped?"; then
            print_info "Resuming previous Install All..."
        else
            print_info "Starting a fresh Install All."
            install_all_progress_init
        fi
    else
        install_all_progress_init
    fi

    run_grub_boot_fix
    run_install_all_step 1 16 "Installing GRUB Recovery Entries" install_recovery_entries auto || true
    run_install_all_step 2 16 "Configuring Swap" run_configure_swap auto || return 1
    run_install_all_step 3 16 "Enabling ZSWAP/Disabling ZRAM" run_zram_zswap_toggle auto || return 1
    run_install_all_step 4 16 "Disabling CPU Mitigations" run_disable_mitigations auto || return 1
    run_install_all_step 5 16 "Installing ACPI Fix" install_acpi_fix || return 1
    run_install_all_step 6 16 "Installing RAM/VRAM Split" install_ram_split auto || return 1
    run_install_all_step 7 16 "Ensuring Sensor PWM Driver" ensure_sensors_pwm_installed || return 1
    run_install_all_step 8 16 "Ensuring CoolerControl Installation" ensure_coolercontrol_installed || return 1
    run_install_all_step 9 16 "Installing Core Unlock" install_core_unlock auto || true
    run_install_all_step 10 16 "Validating Core Unlock" validate_core_unlock || true
    run_install_all_step 11 16 "Installing CPU Governor" run_cpu_governor || true
    run_install_all_step 12 16 "Installing GPU Governor" run_gpu_governor || true
    run_install_all_step 13 16 "Installing CU Live Manager" run_cu_live_manager || return 1
    run_install_all_step 14 16 "Installing Combined Fix" install_combined_fix || return 1
    run_install_all_step 15 16 "Installing AC-3 Surround" install_ac3_surround auto || return 1
    run_install_all_step 16 16 "Installing VA-API Video Driver" install_vaapi_driver auto || true

    install_all_progress_clear
    print_success "Install All completed!"
}

run_revert_all() {
    print_step "00-U" "Revert All — CPU/GPU Governor + Mitigations + Swap/ZSWAP + ACPI + Combined Fix + AC-3 + Core Unlock + RAM/VRAM"
    run_revert_cpu_governor
    echo ""
    run_revert_gpu_governor
    echo ""
    run_revert_mitigations auto
    echo ""
    run_revert_swap auto
    echo ""
    run_revert_zram_zswap auto
    echo ""
    revert_bc250_sleep auto
    echo ""
    run_revert_acpi_fix
    echo ""
    run_revert_ac3_surround
    echo ""
    run_revert_vaapi_driver
    echo ""
    run_revert_dual_audio
    echo ""
    run_revert_ds5_bridge_fix
    echo ""
    run_revert_ds5_chord_vdf
    echo ""
    run_revert_core_unlock
    echo ""
    run_revert_ram_split
    echo ""
    run_revert_gfx1013_fix
    echo ""
    revert_hdr10plus_gamescope
    echo ""
    revert_game_tune
    echo ""
    run_revert_aic8800_wifi
    echo ""
    uninstall_recovery_entries

    # Purge leftovers of the removed persistence feature on older installs.
    systemctl disable --now bc250-toolkit-persist.service 2>/dev/null || true
    rm -f /etc/systemd/system/bc250-toolkit-persist.service           /etc/systemd/system/multi-user.target.wants/bc250-toolkit-persist.service           /usr/local/bin/bc250-toolkit-reattach.sh           /etc/atomic-update.conf.d/bc250-toolkit.conf           "$PERSIST_STATE_DIR"/installed-components           "$PERSIST_STATE_DIR"/bc250-toolkit-keep.conf           "$PERSIST_STATE_DIR"/bc250-toolkit-reattach.sh           "$PERSIST_STATE_DIR"/bc250-toolkit-persist.service 2>/dev/null
    rm -rf "$PERSIST_STATE_DIR"/aur-packages "$PERSIST_STATE_DIR"/config-snapshots 2>/dev/null
    systemctl daemon-reload 2>/dev/null || true
}

run_install_manual() {
    while true; do
        print_banner
        print_section "Install / Revert Manual"
        echo -e "  ${DIM}Same components as Install All / Revert All — pick them one at a time.${RESET}"
        echo ""
        print_item "1"  "Install CPU Governor"          "bc250-smu-oc CPU overclock service"
        print_item "1R" "Revert CPU Governor"           "Remove bc250-smu-oc"
        print_item "2"  "Install GPU Governor"          "cyan-skillfish GPU governor service"
        print_item "2R" "Revert GPU Governor"           "Remove cyan-skillfish-governor-smu"
        print_item "3"  "Disable CPU Mitigations"        "Add mitigations=off to GRUB"
        print_item "3R" "Re-enable CPU Mitigations"      "Remove mitigations=off from GRUB"
        print_item "4"  "Configure Swap"                "Resize swapfile, set vm.swappiness"
        print_item "4R" "Revert Swap to Default"         "Back to stock ${SWAPFILE_STOCK_SIZE_MB}M / swappiness=60"
        print_item "5"  "Disable ZRAM & Enable ZSWAP"    "lz4, 25% pool — needs reboot"
        print_item "5R" "Revert ZRAM/ZSWAP to Default"   "Back to stock ZRAM — needs reboot"
        print_item "6"  "Install ACPI Fix"               "CPU C-/P-states"
        print_item "6R" "Revert ACPI Fix"                 "Remove ACPI fix"
        print_item "7"  "CU Unlock Live"                 "Open bc250-cu-live-manager.sh (WGP/CU live manager)"
        print_item "8"  "CPU Core Unlock"                "⚠  EXPERIMENTAL: 6c/12t -> 8c/16t, needs reboot"
        print_item "8R" "Revert CPU Core Unlock"          "Remove boot-time re-apply service"
        print_item "9"  "Install RAM/VRAM Split"        "UMA_SIZE=512 + ttm.pages_limit dynamic ceiling"
        print_item "9R" "Revert RAM/VRAM Split"         "Restore stock ${RAM_SPLIT_STOCK_UMA_MB}MB split"
        print_item "10"  "Install Combined Audio+GFX1013" "⚠  Single kernel build (recommended): DP audio + async compute + Mesa/RADV + FSR4 + mesh/task"
        print_item "10R" "Revert Combined Fix"           "Restore stock amdgpu.ko + remove patched Mesa"
        print_item "11"  "Install AC-3 Surround Encoding"  "HDMI/DP Dolby Digital 5.1 via eARC — zero latency, native a52 encoding"
        print_item "11R" "Revert AC-3 Surround Encoding"   "Restore HDMI stereo profile"
        print_item "12"  "Install Dual-Output Audio"       "WirePlumber-native AC3 + HDMI with hotplug guard (MastaG v0.15+v0.17) — requires WP 0.5.17"
        print_item "12R" "Revert Dual-Output Audio"        "Remove dual-output audio, restore stock WirePlumber"
        print_item "13"  "Install FSR4 Proton (MastaG)"     "Pre-built Proton + OptiScaler + FSR4 + fakenvapi — 3 variants (GE/Native/SLR)"
        print_item "13R" "Revert FSR4 Proton"              "Remove FSR4 Proton compatibility tool"
        print_item "14"  "Install VA-API Video Driver"     "H.264/HEVC encode+decode via Vulkan compute (VCN fused off) — Sunshine/Steam Link/mpv/FFmpeg"
        print_item "14R" "Revert VA-API Video Driver"      "Remove bc250 VA-API driver + env config"
        print_item "0"  "Back" ""
        echo ""
        echo -e "  ${BOLD}${CYAN}═════════════════════════════════════════════════════════════════════${RESET}"
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" manual_choice

        case "${manual_choice^^}" in
            1)  run_cpu_governor;        press_enter ;;
            1R) run_revert_cpu_governor; press_enter ;;
            2)  run_gpu_governor;        press_enter ;;
            2R) run_revert_gpu_governor; press_enter ;;
            3)  run_disable_mitigations; press_enter ;;
            3R) run_revert_mitigations;  press_enter ;;
            4)  run_configure_swap;      press_enter ;;
            4R) run_revert_swap;         press_enter ;;
            5)  run_zram_zswap_toggle;   press_enter ;;
            5R) run_revert_zram_zswap;   press_enter ;;
            6)  install_acpi_fix;        press_enter ;;
            6R) run_revert_acpi_fix;     press_enter ;;
            7)  run_cu_live_manager;     press_enter ;;
            8)  install_core_unlock;     press_enter ;;
            8R) run_revert_core_unlock;  press_enter ;;
            9)  install_ram_split;       press_enter ;;
            9R) run_revert_ram_split;   press_enter ;;
            10) install_combined_fix;    press_enter ;;
            10R) run_revert_gfx1013_fix; press_enter ;;
            11) install_ac3_surround;      press_enter ;;
            11R) run_revert_ac3_surround;  press_enter ;;
            12) install_dual_audio;        press_enter ;;
            12R) run_revert_dual_audio;   press_enter ;;
            13) install_fsr4_proton;      press_enter ;;
            13R) revert_fsr4_proton;     press_enter ;;
            14) install_vaapi_driver;     press_enter ;;
            14R) run_revert_vaapi_driver; press_enter ;;
            0)  return 0 ;;
            *)
                print_error "Invalid selection: '$manual_choice'"
                sleep 1
                ;;
        esac
    done
}

run_swap_menu() {
    while true; do
        print_banner
        print_section "Swap & ZRAM/ZSWAP"
        echo -e "  ${DIM}Adapted from redbeard1083/bc250-toolkit — swapfile size/swappiness, ZRAM -> ZSWAP${RESET}"
        echo ""
        echo -e "  ${CYAN}Swapfile${RESET}   $SWAPFILE_PATH — $(( $(swapfile_size_mb) )) MB"
        echo -e "  ${CYAN}ZRAM${RESET}       $(zram_currently_disabled && echo "disabled (systemd.zram=0 in GRUB)" || echo "enabled (SteamOS default)")"
        echo -e "  ${CYAN}ZSWAP${RESET}      $(zswap_currently_on && echo "enabled in GRUB" || echo "disabled (SteamOS default)")"
        echo ""
        print_item "1" "Configure Swap"            "Resize $SWAPFILE_PATH and set vm.swappiness"
        print_item "2" "Disable ZRAM & Enable ZSWAP" "lz4, 25% pool — needs reboot"
        echo ""
        print_item "3" "Revert Swap to Default"     "Back to stock ${SWAPFILE_STOCK_SIZE_MB}M / swappiness=60"
        print_item "4" "Revert ZRAM/ZSWAP to Default" "Back to stock ZRAM — needs reboot"
        print_item "0" "Back" ""
        echo ""
        echo -e "  ${BOLD}${CYAN}═════════════════════════════════════════════════════════════════════${RESET}"
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" swap_choice

        case "$swap_choice" in
            1) run_configure_swap;      press_enter ;;
            2) run_zram_zswap_toggle;   press_enter ;;
            3) run_revert_swap;         press_enter ;;
            4) run_revert_zram_zswap;   press_enter ;;
            0) return 0 ;;
            *)
                print_error "Invalid selection: '$swap_choice'"
                sleep 1
                ;;
        esac
    done
}

run_cu_live_manager() {
    print_step "CU" "Launching BC-250 CU/WGP Live Manager"
    if [[ ! -f "$CU_LIVE_MANAGER" ]]; then
        print_error "bc250-cu-live-manager.sh not found at $CU_LIVE_MANAGER"
        return 1
    fi
    ( bash "$CU_LIVE_MANAGER" )
    return 0
}

run_aic8800_menu() {
    while true; do
        print_banner
        print_section "AIC8800 WiFi/BT Driver"
        echo ""
        print_item "I" "Install current AIC8800 driver" "For AIC8800D80 MCU0 USB WiFi/BT dongles"
        print_item "L" "Install legacy MCU1 driver"     "For older AIC8800DC/DW chip_mcu_id=1 dongles"
        print_item "R" "Revert AIC8800 driver"          "Remove either AIC8800 profile"
        print_item "0" "Back"                           ""
        echo ""
        echo -e "  ${BOLD}${CYAN}═════════════════════════════════════════════════════════════════════${RESET}"
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" aic_choice

        case "${aic_choice^^}" in
            I) install_aic8800_wifi;        press_enter ;;
            L) install_aic8800_legacy_mcu1; press_enter ;;
            R) run_revert_aic8800_wifi;     press_enter ;;
            0) return 0 ;;
            *)
                print_error "Invalid selection: '$aic_choice'"
                sleep 1
                ;;
        esac
    done
}

run_be200_menu() {
    while true; do
        print_banner
        print_section "BE200 Wi-Fi 7 Firmware"
        echo ""
        print_item "I" "Install BE200 Firmware" "For Intel BE200/BE201 PCIe Wi-Fi 7 cards missing -100/-101 ucode"
        print_item "R" "Revert BE200 Firmware"  "Remove BE200 firmware files"
        print_item "0" "Back"                   ""
        echo ""
        echo -e "  ${BOLD}${CYAN}═════════════════════════════════════════════════════════════════════${RESET}"
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" be200_choice

        case "${be200_choice^^}" in
            I) install_be200_firmware;    press_enter ;;
            R) run_revert_be200_firmware; press_enter ;;
            0) return 0 ;;
            *)
                print_error "Invalid selection: '$be200_choice'"
                sleep 1
                ;;
        esac
    done
}

# ==============================================================================
# OPENLINKHUB (Corsair iCUE LINK Hub control)
# ==============================================================================

openlinkhub_installed() {
    systemctl list-unit-files openlinkhub.service &>/dev/null || \
        pacman -Qq openlinkhub-git &>/dev/null
}

openlinkhub_status_label() {
    if systemctl is-active openlinkhub.service &>/dev/null; then
        echo "running"
    elif openlinkhub_installed; then
        echo "installed (not running)"
    else
        echo "not installed"
    fi
}

install_openlinkhub() {
    print_step "OLH" "Installing OpenLinkHub (Corsair iCUE LINK Hub control)"

    if openlinkhub_installed; then
        if ! confirm "OpenLinkHub is already installed. Reinstall it?"; then
            print_info "Keeping existing installation — ensuring service is enabled..."
            systemctl enable --now openlinkhub.service || {
                fail_with_log "Failed to enable openlinkhub service." "OpenLinkHub — enable service"
                return 1
            }
            print_success "OpenLinkHub service is enabled and running!"
            print_info "Web UI: ${CYAN}http://localhost:27003${RESET}"
            return 0
        fi
        systemctl stop openlinkhub.service 2>/dev/null || true
        systemctl disable openlinkhub.service 2>/dev/null || true
    fi

    print_info "Installing openlinkhub-git via AUR helper..."
    steamos_writable 'aur_install openlinkhub-git' || {
        fail_with_log "Failed to install openlinkhub-git." "OpenLinkHub Install — aur_install"
        return 1
    }

    print_info "Enabling and starting openlinkhub service..."
    systemctl enable --now openlinkhub.service || {
        fail_with_log "Failed to enable openlinkhub service." "OpenLinkHub Install — enable service"
        return 1
    }

    print_success "OpenLinkHub installed and running!"
    print_info "Web UI: ${CYAN}http://localhost:27003${RESET}"
    print_info "${YELLOW}Tip:${RESET} For Steam Gaming Mode control, install the Decky plugin 'bc250-commander-control'."
}

run_revert_openlinkhub() {
    print_step "R-OLH" "Revert OpenLinkHub"

    if ! openlinkhub_installed; then
        print_info "OpenLinkHub does not appear to be installed — nothing to revert."
        return 0
    fi

    if ! confirm "This will stop, disable, and remove OpenLinkHub. Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    systemctl stop openlinkhub.service 2>/dev/null || true
    systemctl disable openlinkhub.service 2>/dev/null || true
    steamos_writable 'aur_remove openlinkhub-git' || true

    print_success "OpenLinkHub removed successfully."
}

install_toolkit_steamos_control_plugin() {
    print_step "DSC" "Toolkit SteamOS Control Decky Plugin"

    local plugin_dir="$SCRIPT_DIR/extras/toolkit-steamos-control"
    if [[ ! -f "$plugin_dir/install.sh" ]]; then
        fail_with_log "Toolkit SteamOS Control plugin files are missing." "Decky Plugin Install"
        return 1
    fi
    print_info "Installing prebuilt Toolkit SteamOS Control for Decky..."
    sudo -u "$REAL_USER" -H bash "$plugin_dir/install.sh" || {
        fail_with_log "Decky plugin installation failed." "Decky Plugin Install"
        return 1
    }
    print_success "Toolkit SteamOS Control installed. Open Decky's Quick Access Menu to use it."
}

install_fsr4_launch_options_plugin() {
    print_step "FSR4-LO" "BC-250 FSR4 Launch Options Decky Plugin"

    local plugin_dir="$SCRIPT_DIR/extras/bc250-fsr4-launch-options"
    if [[ ! -f "$plugin_dir/install.sh" ]]; then
        fail_with_log "BC-250 FSR4 Launch Options plugin files are missing." "Decky Plugin Install"
        return 1
    fi
    print_info "Installing prebuilt BC-250 FSR4 Launch Options for Decky..."
    sudo -u "$REAL_USER" -H bash "$plugin_dir/install.sh" || {
        fail_with_log "Decky plugin installation failed." "Decky Plugin Install"
        return 1
    }
    print_success "BC-250 FSR4 Launch Options installed. Open Decky's Quick Access Menu to use it."
}

# ==============================================================================
# EMULATORS
# ==============================================================================

KYTY_REPO="MastaG/KytyPS5-Native"          # 'bc250' branch nightlies (releases/latest)
KYTY_FORK_REPO="rpf16rj/KytyPS5-Native"    # toolkit owner's fork: 'bc250-toolkit' = MastaG's bc250 + toolkit changes
KYTY_ASSET="KytyPS5-Native-x86_64.AppImage"
KYTY_DIR="${REAL_HOME}/Applications/kytyps5-native"
KYTY_LEGACY_DIR="${REAL_HOME}/Applications/kytyps5-beta"   # dmorazasanchez beta (<= v1.12.0)
KYTY_HELPER_SVC="kyty-lodhw.service"
KYTY_TTM_PAGES=3670016                     # 14 GiB GTT
KYTY_AMDGPU_PARAMS="amdgpu.sched_policy=2 amdgpu.vm_update_mode=0 amdgpu.cwsr_enable=0"
KYTY_CMDLINE_STATE="/var/lib/bc250/kyty-cmdline.prev"
KYTY_SOFTIRQ_UNIT="/etc/systemd/system/bc250-ksoftirqd-rt.service"
KYTY_COMPACT_CONF="/etc/sysctl.d/90-bc250-kyty-compact.conf"
# bc250-kyty-tune (toolkit v1.15.0, Kyty only): superseded by bc250-game-tune (Extras → T),
# whose install replaces it; Revert KytyPS5 still cleans it up.
KYTY_TUNE_OLD_UNIT="/etc/systemd/system/bc250-kyty-tune.service"
KYTY_TUNE_OLD_BIN="/etc/bc250/bc250-kyty-tune"
KYTY_TUNE_OLD_CONF="/etc/bc250-kyty-tune.conf"
LICHII_REPO="lethevimlet/lichii-bc250"
LICHII_DIR="${REAL_HOME}/Applications/lichii-bc250"
LICHII_INSTALL_URL="https://raw.githubusercontent.com/${LICHII_REPO}/main/tools/bc250/bc250-install.sh"
LICHII_UNINSTALL_URL="https://raw.githubusercontent.com/${LICHII_REPO}/main/tools/bc250/bc250-uninstall.sh"

lichii_installed() {
    # eden-cli is a symlink (lichii/eden-cli -> usr/bin/eden-cli) — test -x follows it.
    [[ -x "$LICHII_DIR/lichii/eden-cli" ]] || \
        find "$LICHII_DIR" -maxdepth 3 \( -type f -o -type l \) -name 'eden*' 2>/dev/null | grep -q .
}

kyty_appimage() {
    [[ -x "$KYTY_DIR/$KYTY_ASSET" ]] && echo "$KYTY_DIR/$KYTY_ASSET"
    return 0
}

kyty_installed() {
    [[ -n "$(kyty_appimage)" ]] && [[ -f "/etc/systemd/system/${KYTY_HELPER_SVC}" ]]
}

# Root runs the AppImage itself (root cannot read a user's FUSE mount);
# SUDO_USER tells MastaG's install-helper.sh which account joins `render`.
# Falls back to extract-and-run where FUSE is unavailable to root.
kyty_root() {
    SUDO_USER="$REAL_USER" "$1" "${@:2}" || SUDO_USER="$REAL_USER" APPIMAGE_EXTRACT_AND_RUN=1 "$1" "${@:2}"
}

# GRUB_CMDLINE_LINUX_DEFAULT edits — same mechanism as RAM/VRAM Split.
# The pre-install ttm.pages_limit value is saved so revert puts it back.
kyty_cmdline_apply() {
    local prev
    prev=$(grep -oE 'ttm\.pages_limit=[0-9]+' "$GRUB_DEFAULT" | head -1 | cut -d= -f2)
    mkdir -p "$(dirname "$KYTY_CMDLINE_STATE")"
    [[ -f "$KYTY_CMDLINE_STATE" ]] || printf 'ttm=%s\n' "${prev:-none}" > "$KYTY_CMDLINE_STATE"
    steamos_writable "
        cp \"$GRUB_DEFAULT\" \"$GRUB_DEFAULT.bak-kyty\"
        sed -i -E 's/ ?amdgpu\\.(sched_policy|vm_update_mode|cwsr_enable)=-?[0-9]+//g' \"$GRUB_DEFAULT\"
        sed -i -E 's/ ?ttm\\.pages_limit=[0-9]+//g' \"$GRUB_DEFAULT\"
        sed -i 's/GRUB_CMDLINE_LINUX_DEFAULT=\"\\([^\"]*\\)\"/GRUB_CMDLINE_LINUX_DEFAULT=\"\\1 ttm.pages_limit=$KYTY_TTM_PAGES $KYTY_AMDGPU_PARAMS\"/' \"$GRUB_DEFAULT\"
        grub_regen
    "
}

kyty_cmdline_revert() {
    [[ -f "$KYTY_CMDLINE_STATE" ]] || return 0
    local prev; prev=$(sed -n 's/^ttm=//p' "$KYTY_CMDLINE_STATE")
    local restore=""
    [[ "$prev" =~ ^[0-9]+$ ]] && restore=" ttm.pages_limit=$prev"
    steamos_writable "
        sed -i -E 's/ ?amdgpu\\.(sched_policy|vm_update_mode|cwsr_enable)=-?[0-9]+//g' \"$GRUB_DEFAULT\"
        sed -i -E 's/ ?ttm\\.pages_limit=[0-9]+//g' \"$GRUB_DEFAULT\"
        sed -i 's/GRUB_CMDLINE_LINUX_DEFAULT=\"\\([^\"]*\\)\"/GRUB_CMDLINE_LINUX_DEFAULT=\"\\1$restore\"/' \"$GRUB_DEFAULT\"
        grub_regen
    " && rm -f "$KYTY_CMDLINE_STATE"
}

# Old dmorazasanchez beta (toolkit <= v1.12.0) — upstream --prepare-system artifacts.
kyty_legacy_cleanup() {
    [[ -d /var/lib/kyty-beta-system || -f /etc/modprobe.d/kytyps5-native.conf ]] || \
        [[ -d "$KYTY_LEGACY_DIR" ]] || return 0
    print_info "Removing the old KytyPS5 Beta (dmorazasanchez) install..."
    local old; old=$(find "$KYTY_LEGACY_DIR" -maxdepth 1 -name 'KytyPS5-*.AppImage' 2>/dev/null | sort -V | tail -n1)
    if [[ -n "$old" ]]; then
        "$old" --prepare-system --revert || print_error "Old beta --revert reported errors."
    fi
    systemctl disable --now "$KYTY_HELPER_SVC" 2>/dev/null || true
    rm -f "/etc/systemd/system/${KYTY_HELPER_SVC}" \
          /etc/modprobe.d/kytyps5-native.conf /etc/default/grub.d/kytyps5-native.cfg
    rm -rf /var/lib/kyty-beta-system "$KYTY_LEGACY_DIR"
    systemctl daemon-reload
}

# Which GitHub repo the AppImage comes from: MastaG's nightlies or the fork. The choice is
# kept in $KYTY_DIR/SOURCE (an update keeps it; Enter picks the current one).
kyty_source() { cat "$KYTY_DIR/SOURCE" 2>/dev/null || echo "$KYTY_REPO"; }

kyty_pick_source() {
    local cur; cur=$(kyty_source)
    local def=1; [[ "$cur" == "$KYTY_FORK_REPO" ]] && def=2
    echo -e "  ${CYAN}Source:${RESET}"
    echo -e "  ${DIM}  1) ${KYTY_REPO} — 'bc250' nightly AppImage${RESET}"
    echo -e "  ${DIM}  2) ${KYTY_FORK_REPO} — fork's 'bc250-toolkit' AppImage (MastaG's bc250 + toolkit fixes)${RESET}"
    local c; read -rp "  Select source [1/2] (default ${def}): " c
    case "${c:-$def}" in
        2) KYTY_SRC_REPO="$KYTY_FORK_REPO" ;;
        *) KYTY_SRC_REPO="$KYTY_REPO" ;;
    esac
    print_info "Using ${KYTY_SRC_REPO}."
}

install_kyty() {
    print_step "KYTY" "Install KytyPS5-Native (BC-250 AppImage — PS5 emulator)"
    echo -e "  ${DIM}  KytyPS5-Native for the BC-250: asset streaming, Steam shortcuts, DualSense${RESET}"
    echo -e "  ${DIM}  You provide your own decrypted game dumps; no game data/firmware is included${RESET}"
    echo ""
    local KYTY_SRC_REPO
    kyty_pick_source
    echo ""

    if modinfo amdgpu 2>/dev/null | grep -q bc250_gfx_queues; then
        print_success "Patched amdgpu detected (bc250_gfx_queues) — kernel prerequisites OK."
    else
        print_error "Patched amdgpu not detected (no bc250_gfx_queues module param)."
        print_info  "KytyPS5 needs this toolkit's Combined Fix / GFX1013 kernel patches for async compute."
        confirm "Continue anyway?" || return 0
    fi
    local vram; vram=$(cat /sys/class/drm/card*/device/mem_info_vram_total 2>/dev/null | head -1)
    (( ${vram:-0} > 0 && ${vram:-0} <= 536870912 )) || \
        print_info "VRAM is not 512 MB — larger games need it (RAM/VRAM Split: menu 2 → option 9)."

    kyty_legacy_cleanup

    local meta tag app_url sha_url img
    if meta=$(curl -fsSL "https://api.github.com/repos/${KYTY_SRC_REPO}/releases/latest" 2>/dev/null); then
        read -r tag app_url sha_url < <(python3 -c '
import json,sys
r=json.load(sys.stdin); a={x["name"]:x["browser_download_url"] for x in r["assets"]}
n=sys.argv[1]; print(r["tag_name"], a.get(n,"-"), a.get(n+".sha256","-"))' "$KYTY_ASSET" <<<"$meta" 2>/dev/null) || true
    else
        # API refused (403 = 60 req/h anonymous rate limit): the web redirect
        # of /releases/latest names the tag without using the API.
        tag=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/${KYTY_SRC_REPO}/releases/latest" 2>/dev/null)
        tag=${tag##*/tag/}
        [[ -n "$tag" && "$tag" != http* ]] || {
            fail_with_log "Could not query the KytyPS5-Native releases of ${KYTY_SRC_REPO} (no release published yet, GitHub unreachable or rate-limited — try again in an hour)." "KytyPS5"; return 1; }
        app_url="https://github.com/${KYTY_SRC_REPO}/releases/download/${tag}/${KYTY_ASSET}"
        sha_url="${app_url}.sha256"
        print_info "GitHub API rate-limited — using the release page (${tag})."
    fi
    [[ -n "$app_url" && "$app_url" != "-" ]] || { fail_with_log "No ${KYTY_ASSET} in release ${tag:-unknown}." "KytyPS5"; return 1; }
    img="$KYTY_DIR/$KYTY_ASSET"

    runuser -u "$REAL_USER" -- mkdir -p "$KYTY_DIR" || {
        fail_with_log "Could not create ${KYTY_DIR}." "KytyPS5"; return 1; }
    # /home is shared by both A/B slots: after a slot switch the AppImage is
    # already current and only the per-slot parts (GRUB params, helper) are missing.
    if [[ -x "$img" && "$(cat "$KYTY_DIR/RELEASE" 2>/dev/null)" == "$tag" && "$(kyty_source)" == "$KYTY_SRC_REPO" ]]; then
        print_success "AppImage ${tag} already installed — skipping download."
    else
        print_info "Downloading ${tag} (~320 MB)..."
        runuser -u "$REAL_USER" -- curl -fL --retry 3 --progress-bar -o "$img.part" "$app_url" || {
            rm -f "$img.part"; fail_with_log "AppImage download failed." "KytyPS5"; return 1; }
        if [[ "$sha_url" != "-" ]]; then
            local want got
            want=$(curl -fsSL "$sha_url" | awk '{print $1; exit}')
            got=$(sha256sum "$img.part" | awk '{print $1}')
            [[ -n "$want" && "$want" == "$got" ]] || {
                rm -f "$img.part"; fail_with_log "SHA-256 verification failed for the AppImage." "KytyPS5"; return 1; }
            print_success "SHA-256 verified."
        fi
        mv -f "$img.part" "$img"; chmod +x "$img"; chown "$REAL_USER:$REAL_USER" "$img"
        echo "$tag" > "$KYTY_DIR/RELEASE"; chown "$REAL_USER:$REAL_USER" "$KYTY_DIR/RELEASE"
        echo "$KYTY_SRC_REPO" > "$KYTY_DIR/SOURCE"; chown "$REAL_USER:$REAL_USER" "$KYTY_DIR/SOURCE"
    fi

    echo ""
    print_info "Kernel command line for KytyPS5 (GRUB, applies to ALL games):"
    echo -e "    ttm.pages_limit=${KYTY_TTM_PAGES}  ${DIM}(14 GiB GTT; RAM/VRAM Split uses 12 GiB — restored on revert)${RESET}"
    echo -e "    ${KYTY_AMDGPU_PARAMS}  ${DIM}(async compute on KFD queues)${RESET}"
    if confirm "Apply these kernel parameters?"; then
        kyty_cmdline_apply || { fail_with_log "Failed to update GRUB for KytyPS5." "KytyPS5 — grub"; return 1; }
    else
        print_info "Skipped — large games stall while loading and async-compute games are unplayable without them."
    fi

    print_info "Installing the kyty-lodhw GPU helper (upstream --install-helper: service, 'render' group, zswap shrinker off)..."
    kyty_root "$img" --install-helper || { fail_with_log "--install-helper failed." "KytyPS5"; return 1; }
    runuser -u "$REAL_USER" -- env HOME="$REAL_HOME" XDG_RUNTIME_DIR="/run/user/$(id -u "$REAL_USER")" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u "$REAL_USER")/bus" APPIMAGE="$img" "$img" --install-desktop >/dev/null 2>&1 || \
        print_info "Desktop entry step skipped."
    runuser -u "$REAL_USER" -- mkdir -p "$REAL_HOME/Games/PS5"
    kyty_user_copy "$img"
    kyty_game_env_defaults "$img"
    if confirm "Run ksoftirqd above the game's real-time threads (fewer live VM flush timeouts / exit 65/70)?"; then
        kyty_softirq_apply && print_success "ksoftirqd: $(kyty_softirq_state) (bc250-ksoftirqd-rt.service)." || \
            print_error "bc250-ksoftirqd-rt.service failed — check: journalctl -u bc250-ksoftirqd-rt"
    fi
    if confirm "Keep memory compaction off the game's locked pages (no GPU stall when a migration evicts its queues)?"; then
        kyty_compact_apply && print_success "vm.compact_unevictable_allowed = $(kyty_compact_state) (${KYTY_COMPACT_CONF##*/})." || \
            print_error "Could not set vm.compact_unevictable_allowed — check ${KYTY_COMPACT_CONF}"
    fi
    if [[ "$KYTY_SRC_REPO" == "$KYTY_FORK_REPO" ]]; then
        print_info "Fork build: installing/updating bc250-game-tune (settings only while a game runs, Kyty's extras with it)..."
        game_tune_apply && print_success "bc250-game-tune.service: $(game_tune_state) (settings: ${GAME_TUNE_CONF})." || \
            print_error "bc250-game-tune failed — check: journalctl -u bc250-game-tune"
    fi

    print_success "KytyPS5-Native ${tag} installed. REBOOT (kernel params + render group)."
    print_info "Put each game in its own folder under ~/Games/PS5, then use 'Sync PS5 games to Steam'."
    print_info "In Steam: turn Steam Input OFF for each PS5 shortcut (motion/haptics/speaker need it)."
}

kyty_sync_shortcuts() {
    print_step "KYTY" "Add PS5 games to Steam (upstream --add-shortcuts)"
    local img; img=$(kyty_appimage)
    [[ -n "$img" ]] || { print_error "KytyPS5-Native is not installed."; return 1; }
    # Any folder works (SD card, second drive, ...); each game in its own
    # subfolder or as a .zar. Upstream --prune only drops shortcuts whose game
    # is missing INSIDE the folder synced, so several folders can coexist.
    local dir default="$REAL_HOME/Games/PS5"
    echo -e "  ${DIM}  Each game in its own subfolder (or a .zar) of the folder you choose.${RESET}"
    read -erp "  Games folder [Enter = ${default/#$REAL_HOME/\~}]: " dir
    dir="${dir:-$default}"
    dir="${dir/#\~/$REAL_HOME}"
    dir="${dir%/}"
    [[ -d "$dir" ]] || { print_error "Folder not found: $dir"; return 1; }
    runuser -u "$REAL_USER" -- test -r "$dir" -a -x "$dir" || {
        print_error "$REAL_USER cannot read $dir (check permissions / mount)."; return 1; }
    print_info "Steam is stopped while shortcuts are written and started again afterwards."
    runuser -u "$REAL_USER" -- env HOME="$REAL_HOME" XDG_RUNTIME_DIR="/run/user/$(id -u "$REAL_USER")" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u "$REAL_USER")/bus" APPIMAGE="$img" "$img" --add-shortcuts "$dir" --prune
    kyty_user_copy "$img"
    kyty_game_env_defaults "$img" "$dir"
}

# MastaG bc250-fixes 1-5: Kyty runs game threads at real-time priority and
# ksoftirqd (normal priority) waits behind them, so GPU page-table updates finish
# late (live VM flush timeouts, exit 65/70). FIFO 99 puts softirqs above them.
kyty_softirq_installed() {
    [[ -f "$KYTY_SOFTIRQ_UNIT" ]] && systemctl is-enabled --quiet "${KYTY_SOFTIRQ_UNIT##*/}" 2>/dev/null
}

kyty_softirq_apply() {
    cat > "$KYTY_SOFTIRQ_UNIT" <<'EOF'
[Unit]
Description=ksoftirqd above real-time game threads (FIFO 99), so GPU fences signal in time

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'for p in $(pgrep -x "ksoftirqd/[0-9]+"); do chrt -f -p 99 "$p"; done'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable "${KYTY_SOFTIRQ_UNIT##*/}" >/dev/null 2>&1 && systemctl restart "${KYTY_SOFTIRQ_UNIT##*/}"
}

kyty_softirq_revert() {
    [[ -f "$KYTY_SOFTIRQ_UNIT" ]] || return 0
    systemctl disable --now "${KYTY_SOFTIRQ_UNIT##*/}" 2>/dev/null || true
    rm -f "$KYTY_SOFTIRQ_UNIT"
    systemctl daemon-reload
}

# MastaG bc250-fixes (88c3f93): Kyty locks the guest ranges the GPU reads through
# userptr buffers. Compaction migrates locked pages too unless
# vm.compact_unevictable_allowed is 0, and a migration evicts the title's KFD queues
# while a gfx job waits on them (a GPU stall with no fault). 0 = locked pages stay put.
kyty_compact_installed() { [[ -f "$KYTY_COMPACT_CONF" ]]; }

kyty_compact_apply() {
    cat > "$KYTY_COMPACT_CONF" <<'EOF'
# Written by the BC-250 toolkit (KytyPS5-Native): compaction leaves mlocked pages
# alone, so the game's GPU-mapped memory is never migrated under its KFD queues.
vm.compact_unevictable_allowed = 0
EOF
    sysctl -q -p "$KYTY_COMPACT_CONF"
}

kyty_compact_revert() {
    [[ -f "$KYTY_COMPACT_CONF" ]] || return 0
    rm -f "$KYTY_COMPACT_CONF"
    sysctl -q -w vm.compact_unevictable_allowed=1 || true
}

kyty_compact_state() { cat /proc/sys/vm/compact_unevictable_allowed 2>/dev/null || echo "?"; }

# The Kyty-only bc250-kyty-tune of v1.15.0 (now bc250-game-tune, Extras → T).
kyty_tune_legacy_revert() {
    [[ -f "$KYTY_TUNE_OLD_UNIT" || -f "$KYTY_TUNE_OLD_BIN" || -f "$KYTY_TUNE_OLD_CONF" ]] || return 0
    systemctl disable --now "${KYTY_TUNE_OLD_UNIT##*/}" 2>/dev/null || true   # ExecStopPost restores the values
    rm -f "$KYTY_TUNE_OLD_UNIT" "$KYTY_TUNE_OLD_BIN" "$KYTY_TUNE_OLD_CONF"
    rmdir /etc/bc250 2>/dev/null || true
    systemctl daemon-reload
}

kyty_softirq_state() {
    local c; c=$(ps -o cls=,rtprio= -C ksoftirqd/0 2>/dev/null | awk '{print $1, $2; exit}')
    [[ "$c" == "FF 99" ]] && echo "FIFO 99" || echo "normal (${c:-?})"
}

# The Proton upstream's HLX (Helix FSR4/DLSS) helper should use. Upstream only
# looks at the CachyOS package path (/usr/share/steam/...) or Steam's
# "Proton 11.0"; the toolkit installs proton-cachyos-native-bc250 per user.
kyty_hlx_proton() {
    local p="$STEAM_COMPAT_DIR/proton-cachyos-native-bc250/files"
    [[ -x "$p/bin/wine" ]] && echo "$p"
    return 0
}

# Upstream copies its program to ~/.local/share/KytyPS5-Native/appimage on the
# first run of a new version. The nightly ships kytyps5-setup-helix-dlss.sh
# without +x, which breaks --setup-helix-dlss and makes the first-start DLSS
# setup skip silently — fix the mode on that copy (re-done after updates).
# PS5 Pro shortcuts: a "(PS5 Pro)" twin of each KytyPS5-Native shortcut whose game has the
# PS5 Pro bit, launched with --ps5-pro=<PSSR upscaler> (the fork's kytyps5-run.sh turns it into
# Kyty's experimental --trinity). The originals are left as they are; remove drops only the twins.
KYTY_PRO_PY="$SCRIPT_DIR/external/bc250-steamos/bc250-kyty-pro/kyty-pro-shortcuts.py"

kyty_pro_shortcuts() {
    print_step "KYTY" "PS5 Pro shortcuts (experimental PS5 Pro mode)"
    local img; img=$(kyty_appimage)
    [[ -n "$img" ]] || { print_error "KytyPS5-Native is not installed."; return 1; }
    [[ "$(kyty_source)" == "$KYTY_FORK_REPO" ]] || print_warning "--ps5-pro needs the ${KYTY_FORK_REPO%%/*} fork's AppImage; MastaG's nightly ignores it."
    if pgrep -x steam >/dev/null; then
        print_error "Steam is running — it rewrites shortcuts.vdf from memory."
        print_info  "Fully quit Steam (Desktop Mode: Steam → Exit), then re-run this option."
        return 0
    fi
    local vdf; vdf=$(ls -1 "$REAL_HOME"/.local/share/Steam/userdata/*/config/shortcuts.vdf 2>/dev/null | head -n1 || true)
    [[ -n "$vdf" ]] || { print_info "No shortcuts.vdf — add the games first (Sync PS5 games to Steam)."; return 0; }
    echo -e "  ${DIM}  PS5 Pro mode is experimental: the game renders its Pro path, heavier on the GPU.${RESET}"
    echo -e "  ${DIM}  PSSR upscaler: 1) Linear (default)  2) FSR  3) DLSS  r) remove the PS5 Pro shortcuts${RESET}"
    local c pssr=Linear args=()
    read -rp "  Choice [Enter = 1]: " c
    case "$c" in
        2) pssr=FSR ;;
        3) pssr=DLSS ;;
        r|R) args=(--remove) ;;
    esac
    [[ ${#args[@]} -gt 0 ]] || args=(--pssr "$pssr" --emu "$REAL_HOME/.local/share/KytyPS5-Native/appimage/kyty_emulator")
    [[ -x "$REAL_HOME/.local/share/KytyPS5-Native/appimage/kyty_emulator" ]] || kyty_user_copy "$img"
    print_info "Reading each game's param.json (a large .zar can take a minute)..."
    runuser -u "$REAL_USER" -- env HOME="$REAL_HOME" python3 -I "$KYTY_PRO_PY" --vdf "$vdf" "${args[@]}" || {
        print_error "Steam shortcut writer failed."; return 1; }
    print_success "Done. Start Steam again; the twins show as \"<game> (PS5 Pro)\" under Non-Steam games."
}

kyty_user_copy() {
    local img=$1
    local copy="$REAL_HOME/.local/share/KytyPS5-Native/appimage"
    runuser -u "$REAL_USER" -- env HOME="$REAL_HOME" "$img" --emulator --help >/dev/null 2>&1 || true
    [[ -f "$copy/kytyps5-setup-helix-dlss.sh" ]] && chmod +x "$copy/kytyps5-setup-helix-dlss.sh"
    return 0
}

# Per-game env file (~/.config/KytyPS5-Native/env/<title id>). Steam launch
# options can't carry env vars: kytyps5-run.sh re-execs through systemd-run,
# which passes only HOME and DISPLAY, then reads this file. Only the SteamOS
# adaptation is written: KYTY_HLX_PROTON, since Kyty looks for Proton only in
# /usr/share/steam (read-only on SteamOS). Everything else stays MastaG's
# default. A key already in the file is kept (user edits win).
kyty_game_env_defaults() {
    local img=$1 gamesdir=${2:-$REAL_HOME/Games/PS5} proton game param title f added=0
    proton=$(kyty_hlx_proton)
    local envdir="$REAL_HOME/.config/KytyPS5-Native/env"
    runuser -u "$REAL_USER" -- mkdir -p "$envdir"
    shopt -s nullglob
    for game in "$gamesdir"/*; do
        if [[ -d "$game" ]]; then
            param=$(cat "$game/sce_sys/param.json" 2>/dev/null)
        elif [[ "$game" == *.zar || "$game" == *.ZAR ]]; then
            param=$(runuser -u "$REAL_USER" -- env HOME="$REAL_HOME" "$img" --emulator --zar-cat "$game" sce_sys/param.json 2>/dev/null)
        else
            continue
        fi
        title=$(grep -o '"titleId" *: *"[^"]*"' <<<"$param" | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
        title=${title:-$(basename "$game" .zar)}
        f="$envdir/$title"
        local -a want=()
        [[ -n "$proton" ]] && want+=("KYTY_HLX_PROTON=$proton")
        local kv
        for kv in "${want[@]}"; do
            grep -qE "^[[:space:]]*${kv%%=*}=" "$f" 2>/dev/null && continue
            [[ -f "$f" ]] || printf '# %s — read by kytyps5-run.sh (Steam launch-option env vars are dropped)\n' \
                "$(basename "$game")" > "$f"
            printf '%s\n' "$kv" >> "$f"
            added=$((added + 1))
        done
        [[ -f "$f" ]] && chown "$REAL_USER:$REAL_USER" "$f"
    done
    shopt -u nullglob
    chown "$REAL_USER:$REAL_USER" "$envdir"
    if (( added )); then
        print_success "Per-game settings written to ~/.config/KytyPS5-Native/env (Helix Proton)."
    fi
    [[ -n "$proton" ]] || print_info "proton-cachyos-native-bc250 not installed — Helix (HLX FSR4/DLSS) needs it (Proton menu)."
}

kyty_setup_helix_dlss() {
    print_step "KYTY" "Helix DLSS setup (one time — builds HLX DLSS from NVIDIA's DLL)"
    local img; img=$(kyty_appimage)
    [[ -n "$img" ]] || { print_error "KytyPS5-Native is not installed."; return 1; }
    local proton; proton=$(kyty_hlx_proton)
    [[ -n "$proton" ]] || { print_error "Needs proton-cachyos-native-bc250 (install it from the Proton menu first)."; return 1; }
    kyty_user_copy "$img"
    local script="$REAL_HOME/.local/share/KytyPS5-Native/appimage/kytyps5-setup-helix-dlss.sh"
    [[ -f "$script" ]] || { print_error "This KytyPS5 build has no Helix DLSS setup."; return 1; }
    echo -e "  ${DIM}  HelixSR's setup downloads NVIDIA's DLSS DLL (NVIDIA license) and may fetch a${RESET}"
    echo -e "  ${DIM}  portable Python (~67 MB). Takes several minutes. FSR4 works without this step.${RESET}"
    echo -e "  ${DIM}  At the end it lists your Steam PC games (HelixSR for Proton games) — just press${RESET}"
    echo -e "  ${DIM}  Enter to skip; PS5 games don't need it.${RESET}"
    confirm "Run the Helix DLSS setup now?" || return 0
    runuser -u "$REAL_USER" -- env HOME="$REAL_HOME" KYTY_HLX_PROTON="$proton" bash "$script" || {
        fail_with_log "Helix DLSS setup failed — log: ~/.local/share/KytyPS5-Native/hlx/logs/" "KytyPS5 — Helix"; return 1; }
    print_success "HLX DLSS ready — pick it in the game's PS-button menu."
}

run_kyty_status() {
    print_step "KYTY" "KytyPS5-Native status"
    local img; img=$(kyty_appimage)
    [[ -n "$img" ]] || { print_info "No AppImage in ${KYTY_DIR}."; return 0; }
    echo "  Release: $(cat "$KYTY_DIR/RELEASE" 2>/dev/null || echo unknown) ($(kyty_source))"
    echo "  Cmdline: $(grep -oE 'ttm\.pages_limit=[0-9]+|amdgpu\.(sched_policy|vm_update_mode|cwsr_enable)=-?[0-9]+' /proc/cmdline | tr '\n' ' ')"
    echo "  ksoftirqd: $(kyty_softirq_state)$(kyty_softirq_installed && echo " (bc250-ksoftirqd-rt.service)")"
    echo "  Compaction of locked pages: $(kyty_compact_state)$(kyty_compact_installed && echo " (${KYTY_COMPACT_CONF##*/})")"
    echo "  Game tune (Extras → T): $(game_tune_state)"
    echo ""
    runuser -u "$REAL_USER" -- env HOME="$REAL_HOME" XDG_RUNTIME_DIR="/run/user/$(id -u "$REAL_USER")" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u "$REAL_USER")/bus" "$img" --doctor || true
}

revert_kyty() {
    print_step "KYTY" "Revert KytyPS5-Native"
    confirm "Removes the GPU helper, the zswap tweak, the ksoftirqd service, the compaction sysctl, the kernel parameters and the AppImage (saves are kept). Proceed?" || return 0
    local img; img=$(kyty_appimage)
    if [[ -n "$img" ]]; then
        kyty_root "$img" --remove-helper || print_error "Upstream --remove-helper reported errors."
    else
        systemctl disable --now "$KYTY_HELPER_SVC" 2>/dev/null || true
        rm -f "/etc/systemd/system/${KYTY_HELPER_SVC}" /etc/tmpfiles.d/kytyps5-zswap.conf
        rm -rf /var/lib/kyty-lodhw
        systemctl daemon-reload
    fi
    kyty_cmdline_revert || print_error "Could not restore GRUB — check ${GRUB_DEFAULT}.bak-kyty"
    kyty_softirq_revert
    kyty_compact_revert
    kyty_tune_legacy_revert
    kyty_legacy_cleanup
    rm -f "$REAL_HOME/.local/share/applications/kytyps5-native-appimage.desktop" \
          "$REAL_HOME/.local/share/icons/hicolor/scalable/apps/kytyps5-native-appimage.svg"
    rm -rf "$KYTY_DIR"
    print_info "Saves/settings kept at ~/.local/share/KytyPS5-Native and ~/.config/KytyPS5-Native."
    print_info "Your account stays in the 'render' group; Steam shortcuts are left (remove in Steam)."
    print_success "KytyPS5 reverted — REBOOT to restore the previous kernel parameters."
}

install_lichii() {
    print_step "LICHII" "Install Lichii BC-250 (Zelda: Ocarina of Time — Switch 2 native)"
    echo -e "  ${DIM}  lethevimlet fork — prebuilt eden-cli tuned for GFX1013 (~100 MB)${RESET}"
    echo -e "  ${DIM}  Requires your own game dump, keys and firmware — none included${RESET}"
    echo ""
    if lichii_installed; then
        print_info "Lichii already present in ${LICHII_DIR}."
        confirm "Reinstall/update via the upstream installer?" || return 0
    fi
    print_info "Lichii assumes a 512MB UMA carve-out — our RAM/VRAM Split default (menu 2 → option 9)."
    local script="$REAL_HOME/.cache/lichii-bc250-install.sh"
    mkdir -p "$REAL_HOME/.cache" && chown "$REAL_USER:$REAL_USER" "$REAL_HOME/.cache"
    runuser -u "$REAL_USER" -- curl -fsSL -o "$script" "$LICHII_INSTALL_URL" || {
        fail_with_log "Could not download the upstream installer." "Lichii"; return 1; }
    chmod +x "$script"; chown "$REAL_USER:$REAL_USER" "$script"
    runuser -u "$REAL_USER" -- bash "$script" || { fail_with_log "Lichii installer failed." "Lichii"; return 1; }
    # The upstream wrapper defaults to running inside a distrobox container whose
    # stock Fedora Mesa has no gfx1013 patches — radv can't bind the BC-250 there
    # and Vulkan init fails (no WSI surfaces). Force native mode: the package is
    # self-contained and uses the host's patched RADV.
    if [[ -f "$LICHII_DIR/lichii-bc250" ]]; then
        runuser -u "$REAL_USER" -- sed -i 's/^INSTALL_MODE=.*/INSTALL_MODE="native"/' "$LICHII_DIR/lichii-bc250"
        print_info "Wrapper set to native mode (uses the host's patched RADV — the distrobox image can't see gfx1013)."
    fi
    print_success "Lichii installed to ${LICHII_DIR}."
    print_info "The first game boot stays black 3–5 min while shader pipelines build."
}

lichii_game_shortcut() {
    print_step "LICHII" "Create a game shortcut (Linux menu + Steam)"
    if ! lichii_installed; then
        print_error "Lichii not installed — run option 5 first."
        return 1
    fi

    # ROM path: .nup file or loose dump directory. read -e gives tab completion.
    local rom
    read -erp "  ROM path (.nup file or dump folder): " rom
    rom="${rom/#\~/$REAL_HOME}"
    rom="${rom%/}"
    if [[ -f "$rom" ]]; then
        [[ "$rom" == *.nup || "$rom" == *.NUP || "$rom" == *.npdm || "$rom" == main ]] || \
            print_info "Not a .nup file — eden-cli accepts loose dumps and NUP archives; continuing anyway."
    elif [[ -d "$rom" ]]; then
        # Loose dumps ship <dir>/exefs/{main,main.npdm,rtld,...} + <dir>/romfs/ — often
        # nested one level deep (base/, update/, dlc/ from the dump tool). The loader
        # rejects the bare directory ("Failed to obtain loader"); point it at the
        # main.npdm entry instead.
        local npdm=""
        if   [[ -f "$rom/exefs/main.npdm" ]];      then npdm="$rom/exefs/main.npdm"
        elif [[ -f "$rom/base/exefs/main.npdm" ]]; then npdm="$rom/base/exefs/main.npdm"
        else
            for cand in "$rom"/*/exefs/main.npdm; do
                [[ -f "$cand" ]] && { npdm="$cand"; break; }
            done
        fi
        if [[ -z "$npdm" ]]; then
            print_error "No exefs/main.npdm found under $rom — is this an extracted game dump?"
            print_info  "Expected layout: <dir>/exefs/main.npdm + <dir>/romfs/ (or <dir>/base/exefs/...)"
            return 1
        fi
        rom="$npdm"
        print_info "Folder dump → using ${npdm}"
    else
        print_error "No such file or folder: $rom"
        return 1
    fi
    rom=$(realpath "$rom")

    local name default_name
    if [[ "$rom" == */exefs/main.npdm ]]; then
        # <dump>/[base/]exefs/main.npdm → use the top dump folder as the name
        default_name=$(basename "$(dirname "$(dirname "$rom")")")
        [[ "$default_name" == base || "$default_name" == update ]] && \
            default_name=$(basename "$(dirname "$(dirname "$(dirname "$rom")")")")
    else
        default_name=$(basename "$rom" | sed 's/\.[Nn][Uu][Pp]$//')
    fi
    [[ -n "$default_name" ]] || default_name="Lichii Game"
    read -rp "  Shortcut name [${default_name}]: " name
    name="${name:-$default_name}"

    local apps_dir="$REAL_HOME/.local/share/applications"
    local slug; slug=$(echo "$name" | tr '[:upper:] ' '[:lower:]-' | tr -cd 'a-z0-9-')
    slug="${slug:-game}"   # non-ASCII names would slugify to nothing

    # Game profile — the upstream wrapper's env is tuned for Ocarina of Time
    # (VSYNC_HZ/SWAP_INTERVAL/VI2_MAX_RESOLUTION_MODE are OoT-specific knobs).
    echo "  Game profile:"
    print_item "1" "Ocarina of Time"  "upstream-tuned wrapper env"
    print_item "2" "Mario Kart World" "mkw_30fps patch + frame-gen → 60, native mesh option"
    print_item "3" "Generic"          "safe BC-250 knobs only — no OoT-specific tuning"
    local prof_sel profile directmesh=0
    read -rp "  Profile [1]: " prof_sel
    case "${prof_sel:-1}" in
        2) profile=mkw ;;
        3) profile=generic ;;
        *) profile=oot ;;
    esac
    if [[ "$profile" != oot ]]; then
        confirm "Enable native mesh shaders (RADV_DIRECTMESH=1)? Recommended for MKW — the emulated path skips indirect mesh draws; experimental, may hang." && directmesh=1
    fi

    local exe="$LICHII_DIR/lichii-bc250" ini="$LICHII_DIR/oot.ini" launch_opts
    if [[ "$profile" == oot ]]; then
        launch_opts="-f"
        [[ -f "$ini" ]] && launch_opts+=" -c \"$ini\""
        launch_opts+=" -g \"$rom\""
    else
        ini="$LICHII_DIR/${slug}.ini"
        if [[ -f "$LICHII_DIR/oot.ini" ]]; then
            runuser -u "$REAL_USER" -- cp "$LICHII_DIR/oot.ini" "$ini"
        else
            runuser -u "$REAL_USER" -- touch "$ini"
        fi
        if [[ "$profile" == mkw ]]; then
            # Force MKW's native 30 fps mode — the game's own paced path; the
            # frame-gen settings inherited from oot.ini then double it to ~60.
            if grep -q '^mkw_30fps=' "$ini"; then
                sed -i 's/^mkw_30fps=.*/mkw_30fps=true/' "$ini"
            elif grep -q '^\[Renderer\]' "$ini"; then
                sed -i '/^\[Renderer\]/a mkw_30fps=true\nmkw_30fps\\default=false' "$ini"
            else
                printf '[Renderer]\nmkw_30fps=true\nmkw_30fps\\default=false\n' >> "$ini"
            fi
            chown "$REAL_USER:$REAL_USER" "$ini" 2>/dev/null || true
        fi
        # Per-game launcher — eden-cli directly (native), env per profile.
        # Safe-for-all-games BC-250 knobs; the OoT-specific trio stays out
        # unless the profile needs it (mkw_30fps uses the same 30 Hz recipe).
        exe="$LICHII_DIR/lichii-${slug}"
        {
            echo '#!/usr/bin/env bash'
            echo "# Lichii per-game launcher — profile: ${profile} (generated by bc250-toolkit)"
            echo 'unset LD_PRELOAD'
            echo 'export EDEN_NX2_TC_EXPECTED_MIB=1536 EDEN_NX2_TC_CRITICAL_MIB=2048'
            echo 'export EDEN_NX2_SPLIT=2 EDEN_NX2_FENCE_BATCH=1 EDEN_NX2_FRAMES_AHEAD=2'
            echo 'export EDEN_NX2_PRELOAD_ALL_PIPELINES=0 EDEN_NX2_PIPELINE_WORKERS=4'
            echo 'export EDEN_NX2_PIPELINE_DRIVER_THREADS=2 EDEN_NX2_IR_POOL_CAP_MIB=64'
            if [[ "$profile" == mkw ]]; then
                echo 'export EDEN_NX2_VSYNC_HZ=30 EDEN_NX2_SWAP_INTERVAL=2 EDEN_VI2_MAX_RESOLUTION_MODE=1'
                echo 'export EDEN_NX2_MESH_ARENA_MIB=64   # MKW is mesh-heavier than OoT (default 16)'
            fi
            if [[ "$directmesh" == 1 ]]; then
                echo 'export RADV_DIRECTMESH=1'
                echo 'unset EDEN_NX2_FORCE_MESH_FALLBACK   # presence-check var — any value would force the emulated path'
            fi
            echo "exec \"$LICHII_DIR/lichii/eden-cli\" -f -c \"$ini\" -g \"$rom\""
        } | runuser -u "$REAL_USER" -- tee "$exe" >/dev/null
        runuser -u "$REAL_USER" -- chmod 755 "$exe"
        launch_opts=""
    fi
    local desk="$apps_dir/lichii-${slug}.desktop"
    runuser -u "$REAL_USER" -- mkdir -p "$apps_dir"
    runuser -u "$REAL_USER" -- tee "$desk" >/dev/null <<EOF
[Desktop Entry]
Type=Application
Name=${name}
Exec="${exe}" ${launch_opts}
Terminal=false
Categories=Game;
Comment=Lichii BC-250 [${profile}] — ${rom}
EOF
    [[ -f "$desk" ]] && print_success "Linux menu entry: ${desk}"
    runuser -u "$REAL_USER" -- update-desktop-database "$apps_dir" 2>/dev/null || true

    # 2) Steam non-Steam shortcut — Steam must be fully closed (it rewrites
    #    shortcuts.vdf from memory otherwise).
    if pgrep -x steam >/dev/null; then
        print_error "Steam is running — it rewrites shortcuts.vdf from memory."
        print_info  "Fully quit Steam (System → Exit Steam, not just the window), then re-run this option."
        print_info  "The Linux menu entry above is already created."
        return 0
    fi
    local vdf; vdf=$(ls -1 "$REAL_HOME"/.local/share/Steam/userdata/*/config/shortcuts.vdf 2>/dev/null | head -n1 || true)
    if [[ -z "$vdf" ]]; then
        print_info "No shortcuts.vdf — launch Steam once, quit it, then re-run this option."
        return 0
    fi
    local py="$LICHII_DIR/lichii/tools/add_steam_shortcut.py"
    [[ -f "$py" ]] || py="$LICHII_DIR/lichii/tools/bc250/add_steam_shortcut.py"
    if [[ ! -f "$py" ]]; then
        print_error "add_steam_shortcut.py not found in the installed package — create the Steam shortcut manually."
        return 1
    fi
    runuser -u "$REAL_USER" -- python3 "$py" \
        --vdf "$vdf" --name "$name" \
        --exe "$exe" --launch-options "$launch_opts" || {
        print_error "Steam shortcut writer failed."
        return 1
    }
    print_success "Steam shortcut added — it appears under Non-Steam games (also in Game Mode)."
    print_info "First launch: black screen for 3–5 min while shader pipelines build — normal."
}

revert_lichii() {
    print_step "LICHII" "Revert Lichii BC-250"
    lichii_installed || [[ -d "$LICHII_DIR" ]] || { print_info "Lichii not installed — nothing to revert."; return 0; }
    confirm "Remove Lichii from ${LICHII_DIR}? (Saves/user data under ~/.local/share/eden are kept.) Proceed?" || return 0
    local script="$REAL_HOME/.cache/lichii-bc250-uninstall.sh"
    if runuser -u "$REAL_USER" -- curl -fsSL -o "$script" "$LICHII_UNINSTALL_URL"; then
        chmod +x "$script"; chown "$REAL_USER:$REAL_USER" "$script"
        runuser -u "$REAL_USER" -- bash "$script" --yes || runuser -u "$REAL_USER" -- bash "$script" || \
            print_error "Upstream uninstaller reported errors."
    else
        print_info "Upstream uninstaller unavailable — removing ${LICHII_DIR} directly."
        rm -rf "$LICHII_DIR"
    fi
    # Drop the per-game launchers/profiles we generated — otherwise they linger
    # as dead entries pointing at the removed install.
    rm -f "$REAL_HOME"/.local/share/applications/lichii-*.desktop \
          "$LICHII_DIR"/lichii-* 2>/dev/null || true
    print_info "Steam non-Steam entries for Lichii games are stored in shortcuts.vdf — remove them in Steam if any remain."
    print_success "Lichii reverted."
}

install_emudeck() {
    print_step "EMUDECK" "EmuDeck installer (generic emulators)"
    echo -e "  ${DIM}  Downloads the official installer to the Desktop — you run it yourself.${RESET}"
    local dest="$REAL_HOME/Desktop/EmuDeck.desktop"
    mkdir -p "$REAL_HOME/Desktop" && chown "$REAL_USER:$REAL_USER" "$REAL_HOME/Desktop"
    runuser -u "$REAL_USER" -- curl -fsSL -o "$dest" "https://www.emudeck.com/EmuDeck.desktop" || {
        fail_with_log "EmuDeck installer download failed." "EmuDeck"; return 1; }
    chmod +x "$dest"; chown "$REAL_USER:$REAL_USER" "$dest"
    print_success "EmuDeck installer saved to the Desktop — double-click it in Desktop Mode."
}

run_emulators_menu() {
    while true; do
        print_banner
        print_section "Emulators"
        echo -e "  ${DIM}BC-250-tuned emulators + the generic EmuDeck suite. Games/firmware are never included.${RESET}"
        echo ""
        print_item "1" "KytyPS5-Native"             "PS5 emulator (MastaG nightly or ${KYTY_FORK_REPO%%/*} fork) — status: $(kyty_installed && echo "installed, $(kyty_source)" || echo "not installed")"
        print_item "2" "Sync PS5 games to Steam"     "~/Games/PS5 or a folder you choose → Steam shortcuts with artwork"
        print_item "3" "KytyPS5 Status"              "Release, kernel params, upstream --doctor"
        print_item "4" "Revert KytyPS5"              "Remove helper + kernel params + AppImage (keeps saves)"
        print_item "5" "Lichii BC-250"               "Zelda OoT Switch 2 native — status: $(lichii_installed && echo installed || echo "not installed")"
        print_item "6" "Lichii Game Shortcut"        "ROM path (.nup/folder) → Linux menu + Steam shortcut"
        print_item "7" "Revert Lichii"               "Remove Lichii via upstream uninstaller"
        print_item "8" "EmuDeck Installer"           "Download official installer to Desktop (all other emulators)"
        print_item "9" "KytyPS5 Helix DLSS setup"    "One-time HLX DLSS build (FSR4 needs no setup)"
        print_item "P" "KytyPS5 PS5 Pro shortcuts"   "\"(PS5 Pro)\" Steam shortcuts for Pro-capable games (experimental)"
        print_item "0" "Back" ""
        echo ""
        echo -e "  ${BOLD}${CYAN}═════════════════════════════════════════════════════════════════════${RESET}"
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" emu_choice

        case "$emu_choice" in
            1) install_kyty;          press_enter ;;
            2) kyty_sync_shortcuts;   press_enter ;;
            3) run_kyty_status;       press_enter ;;
            4) revert_kyty;           press_enter ;;
            5) install_lichii;        press_enter ;;
            6) lichii_game_shortcut;  press_enter ;;
            7) revert_lichii;         press_enter ;;
            8) install_emudeck;       press_enter ;;
            9) kyty_setup_helix_dlss; press_enter ;;
            p|P) kyty_pro_shortcuts;  press_enter ;;
            0) return 0 ;;
            *)
                print_error "Invalid selection: '$emu_choice'"
                sleep 1
                ;;
        esac
    done
}

# ==============================================================================
# HDR10+ FOR GAME MODE (experimental)
# ==============================================================================
# Kernel patch 0020 (Combined Fix) carries a per-frame HDR10+ VSIF from the
# connector property BC250_HDR10PLUS_VSIF; this builds SteamOS's own gamescope
# version + van-i0's patch that measures each frame and fills that property.
# /usr/local is on the A/B rootfs here, so everything lives in /var/lib/bc250
# (survives updates) and is reached through a PATH entry in the user's
# environment.d. The `gamescope` wrapper picks the patched binary only while
# its BUILT_FOR matches the installed gamescope package and the kernel has the
# property; otherwise it runs /usr/bin/gamescope. Revert = delete two paths.
HDR10P_DIR="/var/lib/bc250/hdr10plus"
HDR10P_SRC_DIR="$SCRIPT_DIR/external/bc250-steamos/bc250-hdr10plus"
HDR10P_KPARAM="/sys/module/amdgpu/parameters/bc250_hdr10plus_vsif"
hdr10plus_env_file() { echo "$REAL_HOME/.config/environment.d/90-bc250-hdr10plus.conf"; }

hdr10plus_installed() { [[ -x "$HDR10P_DIR/gamescope" && -f "$(hdr10plus_env_file)" ]]; }

hdr10plus_status_label() {
    hdr10plus_installed || { echo "not installed"; return; }
    local want have
    want=$(cat "$HDR10P_DIR/BUILT_FOR" 2>/dev/null)
    have=$(pacman -Q gamescope 2>/dev/null | awk '{print $2}')
    if [[ ! -e "$HDR10P_KPARAM" ]]; then
        echo "inactive — kernel lacks the HDR10+ patch (install the Combined Fix)"
    elif [[ "$want" != "$have" ]]; then
        echo "inactive — built for gamescope ${want:-?}, system has ${have:-?} (reinstall to rebuild)"
    else
        echo "active (gamescope $have + HDR10+)"
    fi
}

install_hdr10plus_gamescope() {
    print_step "HDR10+" "HDR10+ for Game Mode (experimental)"
    if [[ ! -e "$HDR10P_KPARAM" ]]; then
        print_error "The running kernel has no HDR10+ support (amdgpu bc250_hdr10plus_vsif missing)."
        print_info "Install/update the Combined Fix (Install / Revert Manual → 10) and reboot first."
        return 1
    fi
    pacman -Q gamescope >/dev/null 2>&1 || { print_error "gamescope package not found."; return 1; }
    command -v podman >/dev/null 2>&1 || { print_error "podman not found (ships with SteamOS 3.9)."; return 1; }
    print_info "Builds SteamOS's gamescope $(pacman -Q gamescope | awk '{print $2}') + the HDR10+ patch in a podman"
    print_info "container using SteamOS's own repos (first run downloads ~1 GB, ~10 min)."

    local uid; uid=$(id -u "$REAL_USER")
    local out="$REAL_HOME/.cache/bc250-hdr10plus/out"
    if ! runuser -u "$REAL_USER" -- env XDG_RUNTIME_DIR="/run/user/$uid" HOME="$REAL_HOME" \
            bash -c "cd '$HDR10P_SRC_DIR' && ./build-gamescope.sh --out '$out'"; then
        print_error "Build failed — nothing was installed."
        return 1
    fi

    install -d -m 0755 "$HDR10P_DIR" "$HDR10P_DIR/bin"
    install -m 0755 "$out/gamescope" "$HDR10P_DIR/gamescope"
    install -m 0644 "$out/BUILT_FOR" "$HDR10P_DIR/BUILT_FOR"
    # Same capability Valve's binary has (realtime/nice for the compositor).
    setcap cap_sys_nice=eip "$HDR10P_DIR/gamescope" || print_warning "setcap failed — gamescope runs without cap_sys_nice."
    cat > "$HDR10P_DIR/bin/gamescope" <<EOF
#!/bin/bash
# BC-250 toolkit: HDR10+ gamescope selector. Runs the patched build only while
# it matches the installed gamescope package and the kernel has HDR10+ support.
d=$HDR10P_DIR
want=\$(cat "\$d/BUILT_FOR" 2>/dev/null)
have=\$(pacman -Q gamescope 2>/dev/null); have=\${have#* }
if [[ -n \$want && \$want == "\$have" && -x \$d/gamescope && -e $HDR10P_KPARAM ]]; then
    export GAMESCOPE_HDR10PLUS_DYNAMIC=\${GAMESCOPE_HDR10PLUS_DYNAMIC:-1}
    exec "\$d/gamescope" "\$@"
fi
echo "bc250-hdr10plus: using /usr/bin/gamescope (patched build is for '\${want:-?}', system has '\${have:-?}')" >&2
exec /usr/bin/gamescope "\$@"
EOF
    chmod 0755 "$HDR10P_DIR/bin/gamescope"

    local envf; envf=$(hdr10plus_env_file)
    runuser -u "$REAL_USER" -- mkdir -p "$(dirname "$envf")"
    printf '# BC-250 toolkit: HDR10+ gamescope (remove this file to go back to stock)\nPATH=%s:$PATH\n' \
        "$HDR10P_DIR/bin" > "$envf"
    chown "$REAL_USER:" "$envf"

    print_success "Installed: $(hdr10plus_status_label)"
    print_info "Takes effect the next time Game Mode starts (switch to Desktop and back, or reboot)."
    print_info "Turn HDR on in Steam; an HDR10+ TV should show HDR10+ instead of HDR."
    print_info "If Game Mode ever fails to start: from Desktop/SSH delete $envf"
}

revert_hdr10plus_gamescope() {
    local envf; envf=$(hdr10plus_env_file)
    [[ -e "$envf" || -d "$HDR10P_DIR" ]] || { print_info "HDR10+ gamescope not installed."; return 0; }
    rm -f "$envf"
    rm -rf "$HDR10P_DIR"
    print_success "HDR10+ gamescope removed — Valve's gamescope runs from the next Game Mode start."
}

run_hdr10plus_menu() {
    while true; do
        print_banner
        print_section "HDR10+ for Game Mode (experimental)"
        echo -e "  Status: $(hdr10plus_status_label)"
        echo -e "  ${DIM}Per-frame HDR10+ metadata from gamescope (van-i0 patch) over the Combined Fix kernel.${RESET}"
        echo -e "  ${DIM}Needs an HDR10+ TV and HDR enabled in Steam. Falls back to stock gamescope on its own${RESET}"
        echo -e "  ${DIM}after a SteamOS update until rebuilt.${RESET}"
        echo ""
        print_item "1" "Install / Rebuild" "Build SteamOS's gamescope version + HDR10+ patch and enable it"
        print_item "2" "Revert"            "Back to Valve's gamescope"
        print_item "0" "Back" ""
        echo ""
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" h_choice
        case "$h_choice" in
            1) install_hdr10plus_gamescope; press_enter ;;
            2) revert_hdr10plus_gamescope;  press_enter ;;
            0) return 0 ;;
            *) print_error "Invalid selection: '$h_choice'"; sleep 1 ;;
        esac
    done
}

# ==============================================================================
# LED BAR → WLED (rpf16rj/steamos-led-wled)
# ==============================================================================
# Mirrors Steam's LED bar to a WLED controller (UDP realtime): boot/sleep/wake
# animations, the PS5-style orange rest glow while asleep, blue→white while a
# KytyPS5-Native game runs. Upstream's interactive install.sh builds the
# leds-valve-shim module, installs the server to /opt and writes
# /etc/steamos-led-wled.conf. Updating only swaps the server files and keeps
# that config (install.sh would regenerate it from its prompts).
LED_WLED_REPO="rpf16rj/steamos-led-wled"
LED_WLED_DIR="/opt/steamos-led-wled"
LED_WLED_CONF="/etc/steamos-led-wled.conf"
LED_WLED_SVC="steamos-led-wled.service"

led_wled_installed() { [[ -f "$LED_WLED_DIR/led_server.py" && -f /etc/systemd/system/$LED_WLED_SVC ]]; }

led_wled_status_label() {
    led_wled_installed || { echo "not installed"; return; }
    local v; v=$(cat "$LED_WLED_DIR/VERSION" 2>/dev/null)
    echo "${v:+v$v, }service $(systemctl is-active "$LED_WLED_SVC" 2>/dev/null)"
}

# Downloads the newest tagged version (master if there is no tag) into $1;
# prints the version it got.
led_wled_fetch() {
    local work="$1" tag url
    tag=$(curl -fsSL "https://api.github.com/repos/${LED_WLED_REPO}/tags?per_page=1" 2>/dev/null \
          | python3 -c 'import json,sys; t=json.load(sys.stdin); print(t[0]["name"] if t else "")' 2>/dev/null)
    if [[ -n "$tag" ]]; then
        url="https://github.com/${LED_WLED_REPO}/archive/refs/tags/${tag}.tar.gz"
    else
        url="https://github.com/${LED_WLED_REPO}/archive/refs/heads/master.tar.gz"
    fi
    run_with_retry "curl -fsSL -o \"$work/led.tar.gz\" \"$url\"" "LED bridge download" >/dev/null || return 1
    tar -xzf "$work/led.tar.gz" -C "$work" --strip-components=1 || return 1
    [[ -f "$work/install.sh" && -f "$work/server/led_server.py" ]] || return 1
    tr -d '[:space:]' < "$work/VERSION" 2>/dev/null || echo "${tag:-master}"
}

install_led_wled() {
    print_step "LED" "LED bar → WLED bridge (${LED_WLED_REPO})"
    echo -e "  ${DIM}  Needs a WLED controller (ESP8266/ESP32) on the network; the installer finds it or asks for its IP.${RESET}"
    local work ver
    work=$(mktemp -d /tmp/bc250-led-XXXXXX)
    if ! ver=$(led_wled_fetch "$work"); then
        rm -rf "$work"; fail_with_log "Could not download ${LED_WLED_REPO}." "LED bridge — download"; return 1
    fi

    if led_wled_installed && ! confirm "Already installed ($(led_wled_status_label)). Run the full installer again (asks the WLED settings again and rewrites ${LED_WLED_CONF})? No = update the server only, keep the config"; then
        print_info "Updating the LED server to v${ver} (config kept)..."
        install -m755 "$work/server/led_server.py" "$LED_WLED_DIR/led_server.py" &&
            install -m755 "$work/server/steam_effects.py" "$LED_WLED_DIR/steam_effects.py" || {
            rm -rf "$work"; print_error "Failed to update the server files."; return 1; }
    else
        print_info "Running the upstream installer v${ver} (interactive)..."
        if ! (cd "$work" && bash ./install.sh); then
            rm -rf "$work"; fail_with_log "The LED installer failed." "LED bridge — install.sh"; return 1
        fi
    fi
    echo "$ver" > "$LED_WLED_DIR/VERSION"
    systemctl restart "$LED_WLED_SVC" 2>/dev/null || true
    rm -rf "$work"
    print_success "LED bridge: $(led_wled_status_label)"
    print_info "Config: ${LED_WLED_CONF} — log: journalctl -u ${LED_WLED_SVC} -f"
    print_info "Overlays can be toggled in Game Mode with the Toolkit SteamOS Control Decky plugin (Extras → Z)."
}

revert_led_wled() {
    print_step "R-LED" "Remove the LED bar → WLED bridge"
    led_wled_installed || [[ -e "$LED_WLED_DIR" ]] || { print_info "LED bridge not installed."; return 0; }
    confirm "Removes the service, the kernel module and ${LED_WLED_DIR} (and its config). Proceed?" || return 0
    local work ver
    work=$(mktemp -d /tmp/bc250-led-XXXXXX)
    if ver=$(led_wled_fetch "$work") && [[ -f "$work/uninstall.sh" ]]; then
        (cd "$work" && bash ./uninstall.sh) || print_warning "uninstall.sh reported an error."
    else
        print_warning "Could not download the uninstaller; removing the service and files directly."
        systemctl disable --now "$LED_WLED_SVC" 2>/dev/null || true
        rm -f "/etc/systemd/system/$LED_WLED_SVC"; systemctl daemon-reload
    fi
    rm -rf "$work" "$LED_WLED_DIR"
    print_success "LED bridge removed."
}

run_led_wled_menu() {
    while true; do
        print_banner
        print_section "LED Bar → WLED"
        echo -e "  Status: $(led_wled_status_label)"
        echo -e "  ${DIM}Steam's LED bar on a WLED strip: boot/sleep/wake animations, orange rest glow while asleep,${RESET}"
        echo -e "  ${DIM}blue→white while a PS5 game runs. Needs a WLED controller on the network.${RESET}"
        echo ""
        print_item "1" "Install / Update" "Install, or update the server keeping your WLED settings"
        print_item "2" "Remove"           "Service, kernel module and files"
        print_item "0" "Back" ""
        echo ""
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" l_choice
        case "$l_choice" in
            1) install_led_wled; press_enter ;;
            2) revert_led_wled;  press_enter ;;
            0) return 0 ;;
            *) print_error "Invalid selection: '$l_choice'"; sleep 1 ;;
        esac
    done
}

# ==============================================================================
# GAME TUNE (bc250-game-tune — spec system-game-tune)
# ==============================================================================
# While any game runs (anything Steam starts — Steam games and non-Steam shortcuts — plus
# the conf's GAMES list): governor performance, swappiness 10, faster khugepaged, proactive
# compaction; with KytyPS5-Native also 2 MiB shmem pages, the amdgpu IRQ on CPUs 13-15 and
# the optional huge-fault path. Every value is restored when the last game exits.
# Files in /etc (survive SteamOS updates): script, unit, conf.
GAME_TUNE_SRC="$SCRIPT_DIR/external/bc250-steamos/bc250-game-tune/bc250-game-tune"
GAME_TUNE_BIN="/etc/bc250/bc250-game-tune"
GAME_TUNE_UNIT="/etc/systemd/system/bc250-game-tune.service"
GAME_TUNE_CONF="/etc/bc250-game-tune.conf"

game_tune_installed() {
    [[ -f "$GAME_TUNE_UNIT" ]] && systemctl is-enabled --quiet "${GAME_TUNE_UNIT##*/}" 2>/dev/null
}

game_tune_state() {
    game_tune_installed || { echo "not installed"; return 0; }
    systemctl is-active --quiet "${GAME_TUNE_UNIT##*/}" && echo "on (applied while a game runs)" || echo "installed, not running"
}

# The script's own install: replaces bc250-kyty-tune (carrying its conf over), keeps an
# existing conf, (re)starts the service.
game_tune_apply() {
    [[ -f "$GAME_TUNE_SRC" ]] || { print_error "Missing ${GAME_TUNE_SRC}"; return 1; }
    bash "$GAME_TUNE_SRC" install || return 1
    # BC-250 Sleep restarts it after a wake: swap the old unit name in its list
    [[ -f "$SLEEP_DIR/config" ]] && sed -i 's/bc250-kyty-tune\.service/bc250-game-tune.service/' "$SLEEP_DIR/config"
    return 0
}

install_game_tune() {
    print_step "TUNE" "Game tune (bc250-game-tune)"
    echo -e "  ${DIM}  Only while a game runs: CPU governor performance, swappiness 10, faster huge-page${RESET}"
    echo -e "  ${DIM}  collapse, proactive memory compaction. KytyPS5-Native also gets 2 MiB pages for its${RESET}"
    echo -e "  ${DIM}  guest memory, the GPU interrupt and kernel workqueues on CPUs 13-15, no deep C-states,${RESET}"
    echo -e "  ${DIM}  its own threads limited to 4 of 16 L3 ways (resctrl; the game keeps the whole L3),${RESET}"
    echo -e "  ${DIM}  and no proactive page migration (moved pages stall it: exit 70). All values return when${RESET}"
    echo -e "  ${DIM}  it exits. The memlock limit Kyty needs (8M:12G) applies after the next reboot.${RESET}"
    echo -e "  ${DIM}  Settings: ${GAME_TUNE_CONF} (kept on updates).${RESET}"
    echo ""
    game_tune_apply || { fail_with_log "bc250-game-tune install failed." "Game tune"; return 1; }
    print_success "bc250-game-tune.service: $(game_tune_state)."
}

revert_game_tune() {
    kyty_tune_legacy_revert
    [[ -f "$GAME_TUNE_UNIT" || -f "$GAME_TUNE_BIN" || -f "$GAME_TUNE_CONF" ]] || { print_info "Game tune not installed."; return 0; }
    systemctl disable --now "${GAME_TUNE_UNIT##*/}" 2>/dev/null || true   # ExecStopPost restores the values
    rm -f "$GAME_TUNE_UNIT" "$GAME_TUNE_BIN" "$GAME_TUNE_CONF" \
        /etc/systemd/system.conf.d/bc250-memlock.conf /etc/systemd/user.conf.d/bc250-memlock.conf \
        /etc/systemd/system/user@.service.d/bc250-memlock.conf
    rmdir /etc/bc250 2>/dev/null || true
    systemctl daemon-reload
    print_success "Game tune removed (live values restored)."
}

run_game_tune_menu() {
    while true; do
        print_banner
        print_section "Game tune"
        echo -e "  Status: $(game_tune_state)"
        echo -e "  ${DIM}Kernel/CPU settings only while a game runs (Steam games, shortcuts, Kyty), restored on exit.${RESET}"
        echo ""
        print_item "1" "Install / Update" "Install or update bc250-game-tune (replaces the Kyty-only tune, keeps its settings)"
        print_item "2" "Status"           "What is applied now (bc250-game-tune status)"
        print_item "3" "Revert"           "Remove the service and its settings"
        print_item "0" "Back" ""
        echo ""
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" t_choice
        case "$t_choice" in
            1) install_game_tune; press_enter ;;
            2) if [[ -x "$GAME_TUNE_BIN" ]]; then "$GAME_TUNE_BIN" status; else bash "$GAME_TUNE_SRC" status; fi; press_enter ;;
            3) revert_game_tune;  press_enter ;;
            0) return 0 ;;
            *) print_error "Invalid selection: '$t_choice'"; sleep 1 ;;
        esac
    done
}

run_extras_menu() {
    while true; do
        print_banner
        print_section "Extras"
        echo ""
        print_item "A" "AIC8800 WiFi/BT Driver"      "Current D80 and legacy DC/DW MCU1 profiles"
        print_item "E" "BE200 Wi-Fi 7 Firmware"      "Install/revert Intel BE200 PCIe firmware (-100/-101 ucode)"
        print_item "F" "Sensors & Fan Control"        "NCT6686D sensors / NCT6687 PWM fan control"
        print_item "S" "BC-250 Sleep"                 "Real S3 sleep / hibernation + power-off with gamepad wake (superkeka)"
        print_item "H" "HDMI-CEC"                      "TV/receiver control + link-retrain daemon (fixes no-signal after AVR/TV switch)"
        print_item "L" "LED Bar → WLED"               "Steam's LED bar on a WLED strip (rest glow, PS5 game colors) — status: $(led_wled_status_label)"
        print_item "P" "HDR10+ for Game Mode"         "Experimental: per-frame HDR10+ via patched gamescope — status: $(hdr10plus_status_label)"
        print_item "T" "Game Tune"                    "CPU/memory settings only while a game runs — status: $(game_tune_state)"
        print_item "K" "CoolerControl"                "Install/revert CoolerControl fan-curve daemon + GUI"
        print_item "D" "DS5 Bridge PS Button Fix"    "Install/revert patched hid-playstation.ko — DualSense PS button chord combos"
        print_item "X" "Xbox Wireless Adapter"        "Install/revert xone driver for Xbox One/Series controllers"
        print_item "O" "OpenLinkHub"                  "Install/revert Corsair iCUE LINK Hub control — status: $(openlinkhub_status_label)"
        print_item "Z" "Toolkit SteamOS Control"      "Install Decky fan profiles and LED bar controls"
        print_item "B" "Fix GRUB Boot Hang"           "efi_uga.mod not found → boot stuck at 'Press any key to continue'"
        print_item "R" "GRUB Recovery Entries"         "Boot entries: HDMI21-DSC off + full revert + menu toggle/timeout"
        print_item "Y" "Repair Pacman Keyring"        "Fix PGP signature/keyring errors on package installs"
        print_item "0" "Back" ""
        echo ""
        echo -e "  ${BOLD}${CYAN}═════════════════════════════════════════════════════════════════════${RESET}"
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" extras_choice

        case "${extras_choice^^}" in
            A) run_aic8800_menu ;;
            E) run_be200_menu ;;
            F) run_sensors_menu ;;
            S) run_sleep_menu ;;
            H) run_cec_menu ;;
            L) run_led_wled_menu ;;
            P) run_hdr10plus_menu ;;
            T) run_game_tune_menu ;;
            K) run_coolercontrol_menu ;;
            D) run_ds5_bridge_menu ;;
            X) run_xbox_adapter_menu ;;
            O) install_openlinkhub;        press_enter ;;
            Z) install_toolkit_steamos_control_plugin; press_enter ;;
            B) run_grub_boot_fix manual;   press_enter ;;
            R) run_recovery_menu ;;
            Y) run_repair_pacman_keyring;  press_enter ;;
            0) return 0 ;;
            *)
                print_error "Invalid selection: '$extras_choice'"
                sleep 1
                ;;
        esac
    done
}

# ==============================================================================
# RECOVERY BOOT ENTRIES
# ==============================================================================
# Two extra GRUB menu entries, emitted by a /etc/grub.d script so grub-mkconfig
# regenerates them on every update-grub (including SteamOS updates) and they
# always track the current kernel:
#   1. "HDMI21/DSC OFF" — appends amdgpu.bc250_hdmi21=0, for users whose
#      display stays dark with the Combined Fix's DSC/PCON patch.
#   2. "pre-install kernel+initramfs" — boots the stock vmlinuz+initramfs
#      snapshot saved under /boot/bc250-backup before the display driver
#      install (only emitted while a snapshot exists for the current kernel).
# A "revert toolkit" entry is intentionally absent: bc250.revert_all=1 needs
# a working userspace boot to run its unit, useless in a kernel wedge — the
# flag remains usable when typed manually. The unit is still installed.
# SteamOS uses GRUB (its update-grub writes /efi/EFI/steamos/grub.cfg), not BLS,
# so the entries are plain menuentries rather than /boot/loader/entries files.

RECOVERY_GRUB_SCRIPT="/etc/grub.d/42_bc250-recovery"
# SteamOS hardcodes timeout=0 and its steamenv_init ignores GRUB_TIMEOUT, so on
# hardware without the Deck's "..." button the menu never shows. The recovery
# grub.d script emits `set timeout`/`timeout_style` (it runs after 00_header)
# so the entries are reachable at boot. Visibility and timeout are user prefs
# stored in RECOVERY_MENU_CONF — the generated script parses that file at
# grub-mkconfig time, so toggling only needs an update-grub, and the prefs
# survive SteamOS updates (they live in the user's home). RECOVERY_MENU_CONF,
# RECOVERY_CTL and RECOVERY_TOOLKIT_PATH_FILE are set in
# derive_home_state_paths() (top of file) so they can be re-derived for the
# real user when running as root.
RECOVERY_MENU_TIMEOUT_DEFAULT=1
RECOVERY_REVERT_UNIT="/etc/systemd/system/bc250-recovery-revert.service"
RECOVERY_REVERT_WANTS="/etc/systemd/system/multi-user.target.wants/bc250-recovery-revert.service"

recovery_entries_installed() {
    [[ -f "$RECOVERY_GRUB_SCRIPT" && -f "$RECOVERY_REVERT_UNIT" ]]
}

# Loads the menu prefs into $RECOVERY_MENU ("on"/"off") and $RECOVERY_TIMEOUT
# (seconds), applying defaults when the conf is missing or malformed. The conf
# file uses BC250_MENU/BC250_TIMEOUT — the same names the generated grub.d
# script parses at grub-mkconfig time. Values are parsed, not sourced, so a
# malformed file can never execute code.
recovery_menu_conf_load() {
    RECOVERY_MENU="on"
    RECOVERY_TIMEOUT="$RECOVERY_MENU_TIMEOUT_DEFAULT"
    local BC250_MENU BC250_TIMEOUT
    if [[ -f $RECOVERY_MENU_CONF ]]; then
        BC250_MENU=$(sed -n 's/^BC250_MENU=//p' "$RECOVERY_MENU_CONF" | head -n1)
        BC250_TIMEOUT=$(sed -n 's/^BC250_TIMEOUT=//p' "$RECOVERY_MENU_CONF" | head -n1)
    fi
    [[ ${BC250_TIMEOUT:-} =~ ^[0-9]+$ ]] && RECOVERY_TIMEOUT=$BC250_TIMEOUT
    [[ ${BC250_MENU:-} == "off" ]] && RECOVERY_MENU="off"
    return 0   # the && tests above fail for normal values — never propagate under set -e
}

recovery_menu_conf_write() {
    mkdir -p "$PERSIST_STATE_DIR"
    cat > "$RECOVERY_MENU_CONF" <<EOF
# BC-250 recovery menu prefs — parsed by the grub.d script at grub-mkconfig time.
BC250_MENU=$1
BC250_TIMEOUT=$2
EOF
    chown "$REAL_USER":"$REAL_USER" "$RECOVERY_MENU_CONF" 2>/dev/null || true
}

recovery_menu_timeout() { recovery_menu_conf_load; echo "$RECOVERY_TIMEOUT"; }
recovery_menu_visible() { recovery_menu_conf_load; [[ $RECOVERY_MENU == "on" ]]; }

recovery_write_ctl() {
    mkdir -p "$PERSIST_STATE_DIR"
    cat > "$RECOVERY_CTL" <<'EOF'
#!/usr/bin/env bash
# BC-250 recovery helper — generated by bc250-steamos-real-toolkit.
# revert: run when the kernel cmdline carries bc250.revert_all=1 — reverts the
#         whole toolkit, removes the recovery entries, and reboots.
set -u

GRUB_DEFAULT=/etc/default/grub
RECOVERY_GRUB_SCRIPT=/etc/grub.d/42_bc250-recovery
# SteamOS writes its GRUB config to the ESP; classic distros use /boot/grub.
GRUB_CFG=/efi/EFI/steamos/grub.cfg
[ -f /boot/grub/grub.cfg ] && GRUB_CFG=/boot/grub/grub.cfg
UNLOCKED=0

unlock() {
    (( UNLOCKED )) && return 0
    if steamos-readonly status 2>/dev/null | grep -qi enabled; then
        steamos-readonly disable && UNLOCKED=1
    fi
    return 0
}
trap '(( UNLOCKED )) && steamos-readonly enable 2>/dev/null || true' EXIT

grub_strip_toolkit_params() {
    local g=$GRUB_DEFAULT
    [[ -f $g ]] || return 0
    cp "$g" "$g.bak"
    sed -i '/^GRUB_EARLY_INITRD_LINUX_CUSTOM=/d; /^GRUB_VIDEO_BACKEND=efi_gop$/d' "$g"
    sed -i 's/ ttm\.pages_limit=[0-9]*//g; s/ttm\.pages_limit=[0-9]* //g; s/ttm\.pages_limit=[0-9]*//g' "$g"
    sed -i 's/ mitigations=off//g; s/mitigations=off //g; s/mitigations=off//g' "$g"
    sed -i 's/ systemd\.zram=0//g; s/systemd\.zram=0 //g; s/systemd\.zram=0//g' "$g"
    sed -i 's/ zswap\.[a-z_]*=[a-zA-Z0-9_]*//g; s/zswap\.[a-z_]*=[a-zA-Z0-9_]* //g; s/zswap\.[a-z_]*=[a-zA-Z0-9_]*//g' "$g"
    sed -i 's/ amdgpu\.hdmi_hpd_debounce_delay_ms=[0-9]*//g; s/amdgpu\.hdmi_hpd_debounce_delay_ms=[0-9]* //g; s/amdgpu\.hdmi_hpd_debounce_delay_ms=[0-9]*//g' "$g"
    sed -i 's/ amdgpu\.cs_legacy_8core_metrics=[0-9]*//g; s/amdgpu\.cs_legacy_8core_metrics=[0-9]* //g; s/amdgpu\.cs_legacy_8core_metrics=[0-9]*//g' "$g"
    sed -i 's/ drm\.edid_firmware=[^ "	]*//g; s/drm\.edid_firmware=[^ "	]* //g; s/drm\.edid_firmware=[^ "	]*//g' "$g"
    sed -i 's/ bc250\.gfx1013_v33=1//g; s/bc250\.gfx1013_v33=1 //g; s/bc250\.gfx1013_v33=1//g' "$g"
    sed -i 's/ nvme\.poll_queues=1//g; s/nvme\.poll_queues=1 //g; s/nvme\.poll_queues=1//g' "$g"
    sed -i 's/ bc250\.revert_all=1//g; s/bc250\.revert_all=1 //g; s/bc250\.revert_all=1//g' "$g"
}

emergency_revert() {
    # Self-contained revert used only when the real toolkit tree is gone.
    grub_strip_toolkit_params
    rm -f "$RECOVERY_GRUB_SCRIPT"
    rm -f /boot/acpi_override.cpio
    # BC-250 Sleep: its own grub.d files (nvme.poll_queues=1, ACPI archive) and drop-ins.
    [[ -x /etc/bc250-sleep/nvme-param.sh ]] && { /etc/bc250-sleep/nvme-param.sh remove >/dev/null 2>&1 || true; }
    systemctl disable bc250-sleep-boot.service bc250-sleep-update.service 2>/dev/null || true
    rm -f /etc/systemd/system/bc250-sleep-boot.service /etc/systemd/system/bc250-sleep-update.service \
          /etc/systemd/system/systemd-suspend.service.d/bc250-sleep.conf \
          /etc/systemd/system/systemd-poweroff.service.d/bc250-sleep.conf \
          /etc/atomic-update.conf.d/bc250-sleep.conf /etc/default/grub.d/bc250-sleep-acpi.cfg
    rm -f /usr/lib/modules/*/updates/amdgpu.ko* 2>/dev/null
    rm -rf /boot/bc250-backup
    rm -rf /opt/bc250-gfx1013
    sed -i '/VK_DRIVER_FILES/d' /etc/environment 2>/dev/null
    depmod -a 2>/dev/null || true
    mkinitcpio -P 2>/dev/null || true
    local keep u
    for keep in /home/*/.bc250-toolkit/bc250-toolkit-keep.conf /root/.bc250-toolkit/bc250-toolkit-keep.conf; do
        [[ -f $keep ]] || continue
        while IFS= read -r path; do
            [[ $path =~ ^[[:space:]]*# || -z $path ]] && continue
            # /etc/default/grub is kept — its toolkit params were already
            # stripped above; deleting it would break grub-mkconfig.
            [[ $path == /etc/default/grub ]] && continue
            case $path in
                /etc/systemd/system/*.service) systemctl disable --now "$(basename "$path")" 2>/dev/null ;;
            esac
            rm -rf "$path" 2>/dev/null
        done < "$keep"
    done
    for u in bc250-smu-oc cyan-skillfish-governor-smu bc250-acpi-heal bc250-cpufreq \
             bc250-gpu-freq-restore bc250-cu-live-manager bc250-core-unlock aic8800-modules \
             bc250-toolkit-persist bc250-cec-poweroff-standby toolkit-steamos-fan; do
        systemctl disable --now "$u.service" 2>/dev/null || true
    done
    if command -v update-grub >/dev/null 2>&1; then
        update-grub || true
    else
        grub-mkconfig -o "$GRUB_CFG" || true
    fi
    [[ -f $GRUB_CFG ]] && sed -i '/^[[:space:]]*insmod[[:space:]]\+efi_uga\b/s/^/#/' "$GRUB_CFG"
}

cmd_revert() {
    grep -q 'bc250\.revert_all=1' /proc/cmdline || { echo "no bc250.revert_all=1 on cmdline — doing nothing"; exit 0; }
    echo "bc250.revert_all=1 detected — reverting toolkit installation"
    unlock

    local state_dir toolkit=""
    state_dir=$(dirname "$(readlink -f "$0")")
    [[ -f $state_dir/toolkit-path ]] && toolkit=$(cat "$state_dir/toolkit-path")
    # Fall back to the canonical self-bootstrap clone under each home dir.
    if [[ -z $toolkit || ! -f $toolkit ]]; then
        local c
        for c in /home/*/.bc250-toolkit/bc250-steamos-real-toolkit/start.sh; do
            [[ -f $c ]] && { toolkit=$c; break; }
        done
    fi

    if [[ -n $toolkit && -f $toolkit ]]; then
        echo "running toolkit revert-all via $toolkit"
        # The toolkit re-resolves its state dir from SUDO_USER — hand it the
        # owner of the state dir so recovery files land in the right home.
        local owner
        owner=$(stat -c %U "$state_dir" 2>/dev/null || true)
        [[ -n $owner && $owner != root ]] && export SUDO_USER=$owner
        AUTO=1 bash "$toolkit" --revert-all || echo "toolkit revert-all exited non-zero — continuing cleanup"
    else
        echo "toolkit tree not found — running self-contained emergency revert"
        emergency_revert
    fi

    rm -f "$RECOVERY_GRUB_SCRIPT"
    systemctl disable bc250-recovery-revert.service 2>/dev/null || true
    rm -f /etc/systemd/system/bc250-recovery-revert.service \
          /etc/systemd/system/multi-user.target.wants/bc250-recovery-revert.service
    systemctl daemon-reload || true
    if command -v update-grub >/dev/null 2>&1; then
        update-grub || true
    else
        grub-mkconfig -o "$GRUB_CFG" || true
    fi
    sync
    echo "toolkit reverted — rebooting into stock configuration in 5s"
    sleep 5
    systemctl reboot
}

case "${1:-}" in
    revert) cmd_revert ;;
    *) echo "usage: $0 revert" >&2; exit 1 ;;
esac
EOF
    chmod 755 "$RECOVERY_CTL"
    chown "$REAL_USER":"$REAL_USER" "$RECOVERY_CTL" 2>/dev/null || true
    printf '%s\n' "$SCRIPT_PATH" > "$RECOVERY_TOOLKIT_PATH_FILE"
    chown "$REAL_USER":"$REAL_USER" "$RECOVERY_TOOLKIT_PATH_FILE" 2>/dev/null || true
}

recovery_write_units() {
    cat > "$RECOVERY_REVERT_UNIT" <<EOF
[Unit]
Description=BC-250 toolkit full revert (kernel cmdline bc250.revert_all=1)
ConditionKernelCommandLine=bc250.revert_all=1
After=local-fs.target
RequiresMountsFor=$PERSIST_STATE_DIR
Before=multi-user.target graphical.target

[Service]
Type=oneshot
StandardOutput=journal+console
StandardError=journal+console
ExecStart=$RECOVERY_CTL revert

[Install]
WantedBy=multi-user.target
EOF
}

# grub-mkconfig runs every /etc/grub.d script; this one emits the recovery
# menuentries. Because it runs on every update-grub — including the ones a
# SteamOS update triggers — the entries always point at the current kernel and
# no separate refresh service is needed. The default entry is left untouched.
recovery_write_grub_script() {
    cat > "$RECOVERY_GRUB_SCRIPT" <<'EOF'
#!/bin/sh
# BC-250 recovery boot entries — generated by bc250-steamos-real-toolkit.
#
# Emits extra menuentries, so a user can recover without hand-editing GRUB:
#   * "HDMI21-DSC OFF"  -> boots current kernel + amdgpu.bc250_hdmi21=0
#   * "pre-install kernel+initramfs" -> boots the stock vmlinuz+initramfs
#     snapshot install.sh saved under /boot/bc250-backup (only emitted while
#     a snapshot exists for the current kernel version)
set -e

. /usr/share/grub/grub-mkconfig_lib

OS="${GRUB_DISTRIBUTOR:-Linux}"
CLASS="--class $(echo "$OS" | tr 'A-Z' 'a-z' | cut -d' ' -f1 | LC_ALL=C sed 's,[^[:alnum:]_],_,g') --class gnu-linux --class gnu --class os"

list=
for i in /boot/vmlinuz-* /vmlinuz-* /boot/kernel-*; do
    if [ -e "$i" ]; then list="$list $i"; fi
done
if [ -z "$list" ]; then exit 0; fi
linux=$(echo $list | tr ' ' '\n' | version_sort -r | head -n1)
if [ -z "$linux" ]; then exit 0; fi

basename=$(basename "$linux")
dirname=$(dirname "$linux")
rel_dirname=$(make_system_path_relative_to_its_root "$dirname")
version=${basename#vmlinuz-}

initrd_early=
for i in ${GRUB_EARLY_INITRD_LINUX_STOCK} ${GRUB_EARLY_INITRD_LINUX_CUSTOM}; do
    if [ -e "${dirname}/${i}" ]; then initrd_early="${initrd_early} ${i}"; fi
done

initrd_real=
for i in "initramfs-${version}.img" "initrd.img-${version}" "initrd-${version}.img" \
         "initramfs-genkernel-${version}"; do
    if [ -e "${dirname}/${i}" ]; then initrd_real="$i"; break; fi
done
if [ -z "$initrd_real" ]; then exit 0; fi

initrd_path=
for i in ${initrd_early} ${initrd_real}; do
    initrd_path="${initrd_path} ${rel_dirname}/${i}"
done

if [ "x$dirname" = "x/" ]; then
    access=$(prepare_grub_to_access_device "${GRUB_DEVICE}" | grub_add_tab)
else
    access=$(prepare_grub_to_access_device "${GRUB_DEVICE_BOOT}" | grub_add_tab)
fi

args="${GRUB_CMDLINE_LINUX} ${GRUB_CMDLINE_LINUX_DEFAULT}"

emit_entry() {
    title="$1"; extra="$2"
    kpath="${3:-${rel_dirname}/${basename}}"
    ipath="${4:-${initrd_path}}"
    echo "menuentry '$(echo "$title" | grub_quote)' ${CLASS} {"
    echo "	load_video"
    echo "	set gfxpayload=\$linux_gfx_mode"
    if [ "x${GRUB_DISABLE_STEAMCL_ENVIRONMENT:-false}" != xtrue ]; then
        echo "	insmod steamenv"
    fi
    echo "	insmod gzio"
    if [ -n "$access" ]; then printf '%s\n' "$access"; fi
    if [ "x${GRUB_DISABLE_STEAMCL_ENVIRONMENT:-false}" != xtrue ]; then
        echo "	steamenv_boot	linux ${kpath} ${args} ${extra}"
    else
        echo "	linux	${kpath} rw ${args} ${extra}"
    fi
    echo "	initrd	${ipath}"
    echo "}"
}

emit_entry "SteamOS (BC-250 recovery: HDMI21-DSC OFF)" "amdgpu.bc250_hdmi21=0"

# NOTE: the experimental VCN ungate GRUB entries were removed after the
# 2026-09-23 verdict — the VCN register file is electrically dead (first
# read wedges the fabric; see .kb/vcn.md). The bc250_vcn_ungate param
# remains in the --vcn module for manual diagnostics only.

# NOTE: no "revert toolkit" menu entry — bc250.revert_all=1 needs a working
# userspace boot to run its systemd unit, which is useless exactly when it
# matters (kernel wedge). The flag still works when typed manually on a
# bootable system; the unit is still installed for that.

# Second entry — only when install.sh snapshotted the pre-install kernel and
# initramfs for this kernel version. SteamOS loads amdgpu from the initramfs
# (early KMS), so booting the snapshot gives back the stock display driver
# without touching the installed override. The snapshot lives outside the
# vmlinuz-* glob so it never confuses the kernel detection above.
backup_dir="${dirname}/bc250-backup"
if [ -e "${backup_dir}/vmlinuz-${version}" ] && [ -e "${backup_dir}/initramfs-${version}.img" ]; then
    binitrd=
    for i in ${initrd_early}; do
        binitrd="${binitrd} ${rel_dirname}/${i}"
    done
    binitrd="${binitrd} ${rel_dirname}/bc250-backup/initramfs-${version}.img"
    emit_entry "BC-250 RECOVERY: pre-install kernel+initramfs (stock drivers)" "" \
        "${rel_dirname}/bc250-backup/vmlinuz-${version}" "${binitrd# }"
fi
EOF
    # SteamOS's 00_header hardcodes timeout=0 and its steamenv_init ignores
    # GRUB_TIMEOUT, so the menu never appears on hardware without the Deck
    # button. Emit the timeout here — this script runs after 00_header — so the
    # recovery entries are reachable at boot. Visibility/timeout come from the
    # toolkit's menu conf, parsed at grub-mkconfig time; removing this script
    # (and running update-grub) reverts the menu to hidden.
    cat >> "$RECOVERY_GRUB_SCRIPT" <<EOF

BC250_MENU_CONF="$RECOVERY_MENU_CONF"
BC250_MENU=on
BC250_TIMEOUT=$RECOVERY_MENU_TIMEOUT_DEFAULT
# Parse — do not source — the prefs file: it lives in a user-writable dir and
# this script runs as root under grub-mkconfig.
if [ -f "\$BC250_MENU_CONF" ]; then
    BC250_MENU=\$(sed -n 's/^BC250_MENU=//p' "\$BC250_MENU_CONF" | head -n1)
    BC250_TIMEOUT=\$(sed -n 's/^BC250_TIMEOUT=//p' "\$BC250_MENU_CONF" | head -n1)
fi
case "\$BC250_TIMEOUT" in ''|*[!0-9]*) BC250_TIMEOUT=$RECOVERY_MENU_TIMEOUT_DEFAULT ;; esac
if [ "\$BC250_MENU" = "off" ]; then
    echo 'set timeout=0'
    echo 'set timeout_style=hidden'
else
    echo "set timeout=\$BC250_TIMEOUT"
    echo 'set timeout_style=menu'
fi
EOF
    chmod 755 "$RECOVERY_GRUB_SCRIPT"
}

install_recovery_entries() {
    local auto="${1:-}"
    print_step "REC" "Install GRUB Recovery Boot Entries"

    if ! command -v update-grub >/dev/null 2>&1; then
        print_error "update-grub not found — this feature needs GRUB (SteamOS uses GRUB, not BLS/systemd-boot)."
        return 1
    fi

    recovery_menu_conf_load
    [[ -f $RECOVERY_MENU_CONF ]] || recovery_menu_conf_write "$RECOVERY_MENU" "$RECOVERY_TIMEOUT"

    if [[ "$auto" != "auto" ]] && ! confirm "This adds entries to the GRUB menu and shows the menu for ${RECOVERY_TIMEOUT}s at boot (SteamOS hides it by default): 'HDMI21-DSC OFF' (amdgpu.bc250_hdmi21=0), 'VCN probe' (amdgpu.bc250_vcn_ungate=1 — registers the IP without touching it) and 'VCN ungate FULL' (amdgpu.bc250_vcn_ungate=2 — real bring-up, may wedge; both inert without a --vcn module) and 'pre-install kernel+initramfs' (boots the stock snapshot taken before the display driver install — appears once a Combined Fix install has run). Proceed?"; then
        print_info "Cancelled."
        return 0
    fi

    recovery_write_ctl

    local was_steamos=0
    if is_steamos; then
        was_steamos=1
        if ! steamos-readonly disable; then
            fail_with_log "Failed to disable SteamOS read-only mode." "Recovery Entries — readonly disable"
            return 1
        fi
    fi

    recovery_write_grub_script
    recovery_write_units
    systemctl daemon-reload
    systemctl enable bc250-recovery-revert.service

    print_info "Regenerating GRUB config with the recovery entries..."
    if ! grub_regen; then
        print_warning "GRUB regeneration failed — the recovery entries will appear after the next update-grub."
    fi

    # Confirm the entries landed in the generated config (best-effort).
    local cfg
    cfg=$(grub_cfg_path)
    if [[ -f "$cfg" ]] && grep -q 'BC-250 recovery: HDMI21-DSC OFF' "$cfg" 2>/dev/null; then
        print_success "Recovery boot entries installed and present in $cfg."
    else
        print_warning "Entries written to $RECOVERY_GRUB_SCRIPT but not found in $cfg yet — they will appear after the next update-grub."
    fi

    if (( was_steamos )); then
        steamos-readonly enable || true
    fi

    if [[ $RECOVERY_MENU == "on" ]]; then
        print_info "They appear in the GRUB menu, shown for ${RECOVERY_TIMEOUT}s at boot."
    else
        print_info "They are in the GRUB menu, but the menu is hidden at boot (toggle it back on via Extras → GRUB Recovery Entries)."
    fi
}

uninstall_recovery_entries() {
    print_step "REC-R" "Remove GRUB Recovery Boot Entries"
    if ! recovery_entries_installed; then
        print_info "Recovery entries do not appear to be installed — nothing to revert."
        return 0
    fi
    steamos_writable "
        systemctl disable --now bc250-recovery-revert.service 2>/dev/null || true
        rm -f \"$RECOVERY_GRUB_SCRIPT\" \"$RECOVERY_REVERT_UNIT\" \"$RECOVERY_REVERT_WANTS\"
        rm -rf /boot/bc250-backup
        systemctl daemon-reload
    " || print_error "Failed to remove recovery entries."
    if ! steamos_writable 'grub_regen'; then
        print_warning "GRUB config not regenerated — the entries disappear after the next update-grub."
    fi
    # NOTE: $RECOVERY_CTL is left behind on purpose — this function may be
    # invoked *by* that script (via --revert-all), and deleting a running bash
    # script can corrupt its incremental read. Without the unit it's inert.
    rm -f "$RECOVERY_TOOLKIT_PATH_FILE" "$RECOVERY_MENU_CONF"
    print_success "Recovery boot entries removed."
}

# Flips the GRUB menu visibility pref and regenerates grub.cfg so the change
# takes effect at the next boot. When off, SteamOS boots straight into the
# default entry (stock behavior); the recovery entries stay in the config but
# are only reachable via grub-reboot.
recovery_menu_toggle() {
    recovery_menu_conf_load
    if [[ $RECOVERY_MENU == "on" ]]; then RECOVERY_MENU=off; else RECOVERY_MENU=on; fi
    recovery_menu_conf_write "$RECOVERY_MENU" "$RECOVERY_TIMEOUT"

    if ! recovery_entries_installed; then
        print_info "Preference saved — it takes effect when the recovery entries are installed."
        return 0
    fi
    print_info "Regenerating GRUB config..."
    if steamos_writable 'grub_regen'; then
        if [[ $RECOVERY_MENU == "on" ]]; then
            print_success "GRUB menu will be shown for ${RECOVERY_TIMEOUT}s at boot."
        else
            print_success "GRUB menu hidden — the system boots straight into SteamOS."
        fi
    else
        print_error "GRUB regeneration failed — preference saved; it applies after the next update-grub."
    fi
}

recovery_menu_set_timeout() {
    recovery_menu_conf_load
    local t
    read -rp "$(echo -e "  ${BOLD}${WHITE}Menu timeout in seconds (1-30, current ${RECOVERY_TIMEOUT}s):${RESET} ")" t
    if [[ ! $t =~ ^[0-9]+$ || $t -lt 1 || $t -gt 30 ]]; then
        print_error "Invalid timeout '$t' — enter a number between 1 and 30."
        return 1
    fi
    RECOVERY_TIMEOUT=$t
    recovery_menu_conf_write "$RECOVERY_MENU" "$RECOVERY_TIMEOUT"

    if ! recovery_entries_installed; then
        print_info "Saved — it takes effect when the recovery entries are installed."
        return 0
    fi
    if [[ $RECOVERY_MENU == "off" ]]; then
        print_info "Saved — the menu is currently hidden; the new timeout applies when it is toggled back on."
        return 0
    fi
    print_info "Regenerating GRUB config..."
    if steamos_writable 'grub_regen'; then
        print_success "GRUB menu timeout set to ${RECOVERY_TIMEOUT}s."
    else
        print_error "GRUB regeneration failed — preference saved; it applies after the next update-grub."
    fi
}

run_recovery_menu() {
    while true; do
        recovery_menu_conf_load
        print_banner
        print_section "GRUB Recovery Boot Entries"
        echo ""
        echo -e "  ${DIM}Adds extra entries to the GRUB menu (SteamOS hides the menu${RESET}"
        echo -e "  ${DIM}by default on hardware without the Deck button):${RESET}"
        echo -e "  ${DIM}  • 'HDMI21-DSC patch OFF' — boots with amdgpu.bc250_hdmi21=0 for${RESET}"
        echo -e "  ${DIM}    displays that stay dark with the Combined Fix DSC/PCON patch.${RESET}"
        echo -e "  ${DIM}  • 'pre-install kernel+initramfs' — boots the stock vmlinuz+initramfs${RESET}"
        echo -e "  ${DIM}    snapshot saved before the driver install (only once a snapshot exists).${RESET}"
        echo -e "  ${DIM}Entries are generated by a /etc/grub.d script, so every${RESET}"
        echo -e "  ${DIM}update-grub (including SteamOS updates) keeps them on the current kernel.${RESET}"
        echo ""
        print_item "I" "Install / Refresh Recovery Entries" "$(recovery_entries_installed && echo 'installed' || echo 'not installed')"
        print_item "R" "Remove Recovery Entries"          "Delete the entries, units and helper"
        print_item "M" "GRUB Menu at Boot"                "$(recovery_menu_visible && echo "shown for ${RECOVERY_TIMEOUT}s" || echo 'hidden') — toggle"
        print_item "T" "Menu Timeout"                     "${RECOVERY_TIMEOUT}s — change"
        print_item "0" "Back" ""
        echo ""
        echo -e "  ${BOLD}${CYAN}═════════════════════════════════════════════════════════════════════${RESET}"
        read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" rec_choice

        case "${rec_choice^^}" in
            I) install_recovery_entries;   press_enter ;;
            R) uninstall_recovery_entries; press_enter ;;
            M) recovery_menu_toggle;       press_enter ;;
            T) recovery_menu_set_timeout;  press_enter ;;
            0) return 0 ;;
            *)
                print_error "Invalid selection: '$rec_choice'"
                sleep 1
                ;;
        esac
    done
}

# SteamOS/Steam-client updates can leave the scout-runtime pinned libcurl
# pointing at the bundled ubuntu12_32 copy while new system binaries
# (flatpak, AppImages like ES-DE, git) need CURL_OPENSSL_4 versioned
# symbols. Every child of the Steam client inherits pinned_libs_* via
# LD_LIBRARY_PATH, so non-Steam shortcuts die instantly on launch with
# "version `CURL_OPENSSL_4' not found" (confirmed 2026-09-26, SteamOS
# 3.9.2). Repoint the pin at the host lib when the pin resolves into the
# bundled runtime and the host lib carries the version node.
steam_repair_pinned_libcurl() {
    # Glob /home/* too: the recovery-revert service runs this as root, where
    # REAL_USER resolves to root and $REAL_HOME has no Steam dir.
    local rt home arch pin syslib target owner
    for home in "$REAL_HOME" /home/*; do
        rt="$home/.local/share/Steam/ubuntu12_32/steam-runtime"
        [[ -d $rt ]] || continue
        owner=$(stat -c %U "$home" 2>/dev/null)
        for arch in 64 32; do
            pin="$rt/pinned_libs_$arch/libcurl.so.4"
            [[ -L $pin ]] || continue
            target=$(readlink "$pin" 2>/dev/null)
            case "$target" in
                */steam-runtime/usr/lib/*) ;;   # bundled pin — repair below
                *) continue ;;                  # already points elsewhere
            esac
            case $arch in 64) syslib=/usr/lib/libcurl.so.4 ;; *) syslib=/usr/lib32/libcurl.so.4 ;; esac
            if [[ -e $syslib ]] && grep -aq CURL_OPENSSL_4 "$syslib" 2>/dev/null; then
                ln -sf "$syslib" "$pin" && \
                    [[ -n $owner ]] && chown -h "$owner:$owner" "$pin" 2>/dev/null
                print_info "Re-pointed Steam pinned libcurl ($arch-bit, $home) -> $syslib (non-Steam shortcut fix)."
            fi
        done
    done
}


show_menu() {
    print_banner
    warn_legacy_kernel
    print_section "Quick Start"
    print_item  "1"  "Install All"           "Install all necessary optimizations: CPU/GPU governor, Mitigations, Swap/ZSWAP, Fixes, CU Unlock"
    print_item  "2"  "Install / Revert Manual" "Same as Install All, one component at a time"
    print_item  "3"  "Performance Profiles"  "CPU & GPU performance profiles"
    print_item  "4"  "Revert / Uninstall All" "Undo everything back to SteamOS defaults"
    print_item  "5"  "Extras"                "Sensors & fans, CoolerControl, HDMI-CEC, AIC8800 WiFi"
    print_item  "6"  "Emulators"             "KytyPS5-Native (PS5), Lichii (Zelda OoT native), EmuDeck"
    echo ""
    print_section "System"
    print_item  "V"  "Verify My Setup"       "Current system summary"
    print_item  "G"  "Changelog"             "Open the README changelog on GitHub"
    print_item  "I"  "Help"                  "Open the repository (usage & troubleshooting)"
    print_item  "0"  "Exit"                  ""
    echo ""
    echo -e "  ${DIM}${TOOLKIT_VERSION} — ${REPO_URL}${RESET}"
    echo -e "  ${BOLD}${CYAN}═════════════════════════════════════════════════════════════════════${RESET}"
}

ensure_desktop_shortcut || true

# Stale persistence artifacts (removed feature): a leftover reattach script or
# service calling this must exit immediately, never reach the interactive menu.
[[ "${1:-}" == "--reapply-all" ]] && exit 0

# Non-interactive full revert used by bc250.revert_all=1 on the kernel cmdline
# (manual flag only — no GRUB menu entry sets it anymore).
if [[ "${1:-}" == "--revert-all" ]]; then
    AUTO=1
    # '|| true' disables errexit inside the whole revert chain so one failed
    # component can't abort the recovery halfway through.
    run_revert_all || true
    exit 0
fi

# Validate prerequisites for Combined Fix installation
# SteamOS 3.10 Preview (linux-neptune-73, kernel 7.3.x): games stall for
# 5-25 s with any amdgpu (toolkit or stock Valve) — see README. Kernel module
# builds are blocked there unless BC250_ALLOW_KERNEL_73=1 (testing only).
kernel_is_73plus() {
    local k; k=$(uname -r)
    [[ "$k" == *-neptune-7[3-9]-* ]] || { [[ "$k" =~ ^7\.([0-9]+)\. ]] && (( BASH_REMATCH[1] >= 3 )); }
}

kernel_73_guard() {
    kernel_is_73plus || return 0
    [[ "${BC250_ALLOW_KERNEL_73:-0}" == 1 ]] && { print_warning "Kernel $(uname -r): BC250_ALLOW_KERNEL_73=1 — building anyway (untested)."; return 0; }
    print_error "Kernel $(uname -r) (SteamOS 3.10 Preview) is NOT supported yet."
    print_info "Games stall for 5-25 s on kernel 7.3.x (also with Valve's stock driver)."
    print_info "Switch the update channel to Beta (SteamOS 3.9, kernel 7.2.x) — see the README:"
    print_info "${REPO_URL}#steamos-310-preview--kernel-73-not-supported"
    return 1
}

validate_combined_fix_prerequisites() {
    local check_mesa="${1:-1}"
    print_step "VALIDATE" "Validating Combined Fix prerequisites"
    kernel_73_guard || return 1

    # Check disk space (>5GB free)
    local required_space_gb=5
    local free_space_gb
    free_space_gb=$(df --output=avail -BG /home | tail -1 | tr -dc '0-9')

    if [[ -z "$free_space_gb" ]] || (( free_space_gb < required_space_gb )); then
        print_error "Insufficient disk space: ${free_space_gb:-0}GB free, ${required_space_gb}GB required"
        print_info "Please free up at least ${required_space_gb}GB of space on /home"
        return 1
    fi

    # /var backs the /etc overlay and pacman's cache/DB — it is ~230MB on
    # SteamOS. When it fills, pacman fails with a misleading '/etc too full'
    # deep into the build. Fail early with the real cause instead.
    local var_free_mb
    var_free_mb=$(df --output=avail -m /var 2>/dev/null | tail -1 | tr -d ' ')
    if [[ -n "$var_free_mb" ]] && (( var_free_mb < 100 )); then
        print_error "Insufficient space on /var: ${var_free_mb}MB free (~100MB minimum — pacman state and the /etc overlay live there)"
        print_info "Biggest /var/lib consumers:"
        du -sm /var/lib/* 2>/dev/null | sort -rn | head -5 | while read -r mb d; do echo -e "    ${DIM}${mb}MB  $d${RESET}"; done
        print_info "Leftover umr build trees (/var/lib/umr, /var/lib/bc250-control/.build) can be moved to /home or deleted."
        return 1
    elif [[ -n "$var_free_mb" ]] && (( var_free_mb < 250 )); then
        print_warning "Low space on /var: ${var_free_mb}MB free — pacman installs may fail midway ('/etc too full')."
    fi

    # Check build tools (meson/ninja are auto-installed later by gfx1013_ensure_mesa_build_deps)
    local build_tools=("git" "make" "gcc" "patch")
    local missing_tools=()
    local missing_mesa_tools=()

    for tool in "${build_tools[@]}"; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            missing_tools+=("$tool")
        fi
    done

    if [[ ${#missing_tools[@]} -gt 0 ]]; then
        print_warning "Missing build tools: ${missing_tools[*]}"
        print_info "Installing base-devel (provides make, gcc, patch, etc.)..."
        if ! steamos_writable 'pacman -Sy --noconfirm --needed base-devel'; then
            fail_with_log "Failed to install build tools (base-devel). Please install manually: sudo pacman -S base-devel" "Combined Fix — missing build tools"
            return 1
        fi
        # Re-check after installation
        missing_tools=()
        for tool in "${build_tools[@]}"; do
            if ! command -v "$tool" >/dev/null 2>&1; then
                missing_tools+=("$tool")
            fi
        done
        if [[ ${#missing_tools[@]} -gt 0 ]]; then
            fail_with_log "Build tools still missing after installing base-devel: ${missing_tools[*]}" "Combined Fix — missing build tools"
            return 1
        fi
        print_success "Build tools installed successfully"
    fi

    if [[ "$check_mesa" == "1" ]]; then
        for tool in meson ninja; do
            command -v "$tool" >/dev/null 2>&1 || missing_mesa_tools+=("$tool")
        done
        if [[ ${#missing_mesa_tools[@]} -gt 0 ]]; then
            print_info "Note: meson/ninja not found — will be auto-installed during Mesa build."
        fi
    fi

    # Check basic connectivity (try to reach a known host)
    if ! ping -c 1 -W 3 8.8.8.8 >/dev/null 2>&1; then
        print_warning "Unable to reach external network (8.8.8.8)"
        print_warning "The Combined Fix requires internet access to download source code"
        print_warning "Continuing anyway, but installation may fail if network is unavailable"
        # Don't return 1 here - just warn, as the user might be in a restricted environment
    fi

    print_success "All Combined Fix prerequisites met"
    return 0
}

while true; do
    show_menu
    read -rp "$(echo -e "  ${BOLD}${WHITE}Enter selection:${RESET} ")" choice

    case "${choice^^}" in
        1) run_install_all;       press_enter ;;
        2) run_install_manual ;;
        3) run_overclock_menu ;;
        4) run_revert_all;        press_enter ;;
        5) run_extras_menu ;;
        6) run_emulators_menu ;;
        V) run_status;            press_enter ;;
        G) run_changelog;         press_enter ;;
        I) run_help;              press_enter ;;
        0)
            echo -e "\n  ${DIM}Goodbye.${RESET}\n"
            echo -e "  ${DIM}Press Enter to close...${RESET}"
            read -r
            exit 0
            ;;
        *)
            print_error "Invalid selection: '$choice'"
            sleep 1
            ;;
    esac
done
