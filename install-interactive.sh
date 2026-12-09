#!/usr/bin/env bash
# NiriCapture Interactive Installer
# Supports: Arch Linux, Fedora (extensible)

set -euo pipefail

REPO="tm0090/NiriCapture"
BINARIES=("niricapture" "niricapture-ui")
DEFAULT_PREFIX="${HOME}/.local"

# Use /dev/tty for interactive input when stdin is piped
if [[ -t 0 ]]; then
    TTY="/dev/stdin"
elif [[ -c /dev/tty ]]; then
    TTY="/dev/tty"
else
    TTY="/dev/stdin"
fi

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

log() { printf "${GREEN}${BOLD}==>${NC} %s\n" "$*"; }
info() { printf "${BLUE}${BOLD}-->${NC} %s\n" "$*"; }
warn() { printf "${YELLOW}${BOLD}!!${NC} %s\n" "$*" >&2; }
err() { printf "${RED}${BOLD}xx${NC} %s\n" "$*" >&2; exit 1; }
prompt() { printf "${CYAN}${BOLD}??${NC} %s " "$*"; }
read_tty() { read -r "$@" < "$TTY"; }

# --- Distro detection ---
detect_distro() {
    if [[ -f /etc/os-release ]]; then
        . /etc/os-release
        DISTRO_ID="${ID,,}"
        DISTRO_VERSION="${VERSION_ID:-}"
        DISTRO_NAME="${PRETTY_NAME:-$ID}"
    else
        err "Cannot detect distribution (/etc/os-release missing)"
    fi
}

# --- Package manager abstraction ---
declare -A PKG_MANAGER=(
    [arch]="pacman"
    [manjaro]="pacman"
    [endeavouros]="pacman"
    [fedora]="dnf"
    [rhel]="dnf"
    [centos]="dnf"
)

declare -A PKG_INSTALL=(
    [pacman]="sudo pacman -S --needed --noconfirm"
    [dnf]="sudo dnf install -y"
)

declare -A PKG_REMOVE=(
    [pacman]="sudo pacman -Rns --noconfirm"
    [dnf]="sudo dnf remove -y"
)

# Distro-specific package names for runtime deps
declare -A DEPS=(
    [arch]="grim wl-clipboard qt6-base qt6-wayland qt6-svg qt6-declarative layer-shell-qt opencv"
    [fedora]="grim wl-clipboard qt6-qtbase qt6-qtwayland qt6-qtsvg qt6-qtdeclarative layer-shell-qt opencv"
)

# Build deps (optional, for --build flag)
declare -A BUILD_DEPS=(
    [arch]="cmake ninja gcc qt6-tools"
    [fedora]="cmake ninja-build gcc-c++ qt6-qttools"
)

get_pkg_manager() {
    local mgr="${PKG_MANAGER[$DISTRO_ID]:-}"
    [[ -n "$mgr" ]] || err "Unsupported distribution: $DISTRO_NAME ($DISTRO_ID). Supported: Arch, Fedora."
    echo "$mgr"
}

# --- Install paths ---
resolve_prefix() {
    if [[ $EUID -eq 0 ]]; then
        PREFIX="${PREFIX:-/usr/local}"
    else
        PREFIX="${PREFIX:-$DEFAULT_PREFIX}"
    fi
    BINDIR="${PREFIX}/bin"
    mkdir -p "$BINDIR"
}

# --- Version handling ---
get_latest_version() {
    # Try GitHub API first (rate limited), fall back to releases page
    local ver
    ver=$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest" 2>/dev/null \
        | grep -o '"tag_name": *"[^"]*"' | cut -d'"' -f4)
    if [[ -z "$ver" ]]; then
        ver=$(curl -fsSL "https://github.com/${REPO}/releases/latest" 2>/dev/null \
            | grep -o 'tag/[^"]*' | head -1 | cut -d'/' -f2)
    fi
    echo "$ver"
}

get_installed_version() {
    if [[ -x "${BINDIR}/niricapture" ]]; then
        "${BINDIR}/niricapture" --version 2>/dev/null | head -1 | awk '{print $2}' || echo "unknown"
    else
        echo "none"
    fi
}

version_gt() {
    # Simple version comparison for vX.Y.Z-tag format
    [[ "$1" != "$2" ]]
}

# --- Dependency installation ---
install_runtime_deps() {
    local mgr="$1"
    local skip_prompt="${2:-0}"
    local pkgs="${DEPS[$DISTRO_ID]:-}"
    [[ -n "$pkgs" ]] || return 0

    info "Runtime dependencies for $DISTRO_NAME: $pkgs"
    if [[ $skip_prompt -eq 0 ]]; then
        prompt "Install them now? [Y/n] "
        read_tty ans
        [[ "${ans,,}" =~ ^(n|no)$ ]] && { warn "Skipping dependency installation. Build may fail."; return; }
    else
        log "Auto-installing dependencies (non-interactive)..."
    fi

    log "Installing runtime dependencies..."
    ${PKG_INSTALL[$mgr]} $pkgs
    log "Dependencies installed."
}

install_build_deps() {
    local mgr="$1"
    local pkgs="${BUILD_DEPS[$DISTRO_ID]:-}"
    [[ -n "$pkgs" ]] || return 0

    info "Build dependencies: $pkgs"
    prompt "Install them now? [Y/n] "
    read_tty ans
    [[ "${ans,,}" =~ ^(n|no)$ ]] && { warn "Skipping build dependency installation."; return; }

    log "Installing build dependencies..."
    ${PKG_INSTALL[$mgr]} $pkgs
    log "Build dependencies installed."
}

# --- Binary installation ---
download_and_install() {
    local version="$1"
    local arch="$(uname -m)"
    case "$arch" in
        x86_64|amd64) asset_arch="x86_64" ;;
        aarch64|arm64) asset_arch="aarch64" ;;
        *) err "Unsupported architecture: $arch" ;;
    esac

    log "Downloading NiriCapture ${version} (linux-${asset_arch})..."
    for bin in "${BINARIES[@]}"; do
        local asset="${bin}-linux-${asset_arch}"
        local url="https://github.com/${REPO}/releases/download/${version}/${asset}"
        info "Fetching ${asset}..."
        curl -fsSL "$url" -o "/tmp/${asset}"
        chmod +x "/tmp/${asset}"
        mv "/tmp/${asset}" "${BINDIR}/${bin}"
        log "Installed ${BINDIR}/${bin}"
    done

    # Verify checksums
    if curl -fsSL "https://github.com/${REPO}/releases/download/${version}/sha256sums.txt" -o /tmp/sha256sums.txt 2>/dev/null; then
        info "Verifying checksums..."
        while read -r sum file; do
            if [[ -f "${BINDIR}/${file}" ]]; then
                actual=$(sha256sum "${BINDIR}/${file}" | cut -d' ' -f1)
                if [[ "$actual" == "$sum" ]]; then
                    log "Checksum OK: ${file}"
                else
                    warn "Checksum mismatch: ${file}"
                fi
            fi
        done < /tmp/sha256sums.txt
    fi
}

# --- Uninstall ---
uninstall_niricapture() {
    log "Uninstalling NiriCapture from ${BINDIR}"
    for bin in "${BINARIES[@]}"; do
        if [[ -f "${BINDIR}/${bin}" ]]; then
            rm -f "${BINDIR}/${bin}"
            log "Removed ${BINDIR}/${bin}"
        fi
    done

    # Config dir
    if [[ -d "${HOME}/.config/niricapture" ]]; then
        prompt "Remove config directory ~/.config/niricapture? [y/N] "
        read_tty ans
        if [[ "${ans,,}" =~ ^(y|yes)$ ]]; then
            rm -rf "${HOME}/.config/niricapture"
            log "Removed ~/.config/niricapture"
        fi
    fi

    # Runtime dir
    if [[ -d "/dev/shm/niricapture-${UID}" ]]; then
        prompt "Remove runtime directory /dev/shm/niricapture-${UID}? [y/N] "
        read_tty ans
        if [[ "${ans,,}" =~ ^(y|yes)$ ]]; then
            rm -rf "/dev/shm/niricapture-${UID}"
            log "Removed /dev/shm/niricapture-${UID}"
        fi
    fi

    log "Uninstall complete."
}

# --- PATH check ---
check_and_suggest_path() {
    case ":$PATH:" in
        *":${BINDIR}:"*) return 0 ;;
        *)
            warn "${BINDIR} is not in your PATH."
            echo "Add this to your shell config (~/.bashrc, ~/.zshrc, ~/.config/fish/config.fish):"
            echo "  export PATH=\"${BINDIR}:\$PATH\""
            echo
            ;;
    esac
}

# --- Main menu ---
show_menu() {
    clear
    echo -e "${BOLD}${CYAN}╔══════════════════════════════════════╗${NC}"
    echo -e "${BOLD}${CYAN}║       NiriCapture Installer         ║${NC}"
    echo -e "${BOLD}${CYAN}╚══════════════════════════════════════╝${NC}"
    echo
    echo -e "  Distro:  ${BOLD}${DISTRO_NAME}${NC}"
    echo -e "  Prefix:  ${BOLD}${PREFIX}${NC}"
    echo -e "  Bin dir: ${BOLD}${BINDIR}${NC}"
    echo
    local installed_ver=$(get_installed_version)
    if [[ "$installed_ver" != "none" ]]; then
        echo -e "  Installed: ${GREEN}${installed_ver}${NC}"
        local latest_ver=$(get_latest_version)
        if [[ -n "$latest_ver" && "$installed_ver" != "$latest_ver" ]]; then
            echo -e "  Latest:    ${YELLOW}${latest_ver}${NC} ${BOLD}(update available)${NC}"
        else
            echo -e "  Latest:    ${GREEN}${latest_ver}${NC} ${BOLD}(up to date)${NC}"
        fi
    else
        echo -e "  Installed: ${RED}not installed${NC}"
        local latest_ver=$(get_latest_version)
        echo -e "  Latest:    ${GREEN}${latest_ver}${NC}"
    fi
    echo
    echo -e "  ${BOLD}1)${NC} Install / Update"
    echo -e "  ${BOLD}2)${NC} Uninstall"
    echo -e "  ${BOLD}3)${NC} Install build dependencies (for building from source)"
    echo -e "  ${BOLD}4)${NC} Exit"
    echo
}

main() {
    detect_distro
    local mgr=$(get_pkg_manager)
    resolve_prefix

    while true; do
        show_menu
        prompt "Select option [1-4]: "
        read_tty choice
        case "$choice" in
            1)
                # Install/Update
                install_runtime_deps "$mgr"

                local latest_ver=$(get_latest_version)
                [[ -n "$latest_ver" ]] || err "Could not fetch latest release."

                local installed_ver=$(get_installed_version)
                if [[ "$installed_ver" != "none" && "$installed_ver" == "$latest_ver" ]]; then
                    info "Already at latest version (${latest_ver})."
                    prompt "Reinstall anyway? [y/N] "
                    read_tty ans
                    [[ ! "${ans,,}" =~ ^(y|yes)$ ]] && continue
                fi

                download_and_install "$latest_ver"
                check_and_suggest_path
                prompt "Press Enter to continue..."
                read_tty
                ;;
            2)
                # Uninstall
                local installed_ver=$(get_installed_version)
                if [[ "$installed_ver" == "none" ]]; then
                    info "NiriCapture is not installed."
                else
                    prompt "Uninstall NiriCapture ${installed_ver}? [y/N] "
                    read_tty ans
                    if [[ "${ans,,}" =~ ^(y|yes)$ ]]; then
                        uninstall_niricapture
                    fi
                fi
                prompt "Press Enter to continue..."
                read_tty
                ;;
            3)
                # Build deps
                install_build_deps "$mgr"
                prompt "Press Enter to continue..."
                read_tty
                ;;
            4)
                log "Goodbye!"
                exit 0
                ;;
            *)
                warn "Invalid option. Please choose 1-4."
                sleep 1
                ;;
        esac
    done
}

# Non-interactive mode for CI/scripting
if [[ "${1:-}" == "--install" ]]; then
    detect_distro
    mgr=$(get_pkg_manager)
    resolve_prefix
    install_runtime_deps "$mgr" 1
    latest_ver=$(get_latest_version)
    download_and_install "$latest_ver"
    check_and_suggest_path
    exit 0
elif [[ "${1:-}" == "--uninstall" ]]; then
    detect_distro
    resolve_prefix
    uninstall_niricapture
    exit 0
elif [[ "${1:-}" == "--build-deps" ]]; then
    detect_distro
    mgr=$(get_pkg_manager)
    install_build_deps "$mgr"
    exit 0
fi

main "$@"