#!/usr/bin/env bash
#
# NiriCapture installer / updater / uninstaller.
#
#   curl -fsSL https://raw.githubusercontent.com/tm0090/NiriCapture/main/install-interactive.sh | bash
#
# Options:
#   (none)          Interactive menu
#   --install       Install or update without prompting
#   --force         Reinstall even if the latest release is already installed
#   --deps          Install/verify runtime dependencies only
#   --build-deps    Install build dependencies (for building from source)
#   --uninstall     Remove the installed binaries and release metadata
#   --purge         Also remove configuration, cache and runtime data
#   --help, -h      Show this help
#   --version, -V   Show the installer version
#
# Arch Linux and Fedora (and their derivatives) are fully supported, including
# automatic dependency installation. Other distributions can install the
# prebuilt binaries, but their dependencies must be installed manually.

set -euo pipefail

INSTALLER_VERSION="2.0.0"
REPO="tm0090/NiriCapture"
GITHUB_BASE="${NIRICAPTURE_GITHUB_BASE:-https://github.com/${REPO}}"
GITHUB_BASE="${GITHUB_BASE%/}"
BINARIES=(niricapture niricapture-ui)
DEFAULT_PREFIX="${HOME}/.local"
RELEASE_TAG_RE='v[0-9]+\.[0-9]+\.[0-9]+([-.][A-Za-z0-9.]+)?'

CURL_OPTS=(--fail --silent --show-error --location
           --connect-timeout 10 --max-time 180 --retry 2 --retry-delay 1)

AUTO_YES=0
FORCE=0
LATEST_RELEASE=""
TMP_DIR=""

cleanup() {
    [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]] && rm -rf -- "$TMP_DIR"
    return 0
}
trap cleanup EXIT

# --- Terminal helpers --------------------------------------------------------
# Prefer the controlling terminal so prompts work with `curl | bash`.
TTY=""
if [[ -c /dev/tty ]] && { : < /dev/tty; } 2>/dev/null; then
    TTY=/dev/tty
elif [[ -t 0 ]]; then
    TTY=/dev/stdin
fi

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'
    BLUE=$'\033[0;34m'; CYAN=$'\033[0;36m'; BOLD=$'\033[1m'; NC=$'\033[0m'
else
    RED=''; GREEN=''; YELLOW=''; BLUE=''; CYAN=''; BOLD=''; NC=''
fi

log()   { printf '%s==>%s %s\n' "$GREEN$BOLD" "$NC" "$*"; }
info()  { printf '%s-->%s %s\n' "$BLUE$BOLD" "$NC" "$*"; }
warn()  { printf '%s!!%s %s\n' "$YELLOW$BOLD" "$NC" "$*" >&2; }
err()   { printf '%sxx%s %s\n' "$RED$BOLD" "$NC" "$*" >&2; exit 1; }
prompt(){ printf '%s??%s %s' "$CYAN$BOLD" "$NC" "$*"; }

have() { command -v "$1" >/dev/null 2>&1; }

# Reads one line into the named variable. Returns non-zero on EOF.
read_line() {
    local __line=""
    [[ -n "$TTY" ]] || return 1
    IFS= read -r __line < "$TTY" || return 1
    printf -v "$1" '%s' "$__line"
}

# ask <variable> <prompt> [default]
ask() {
    local __ans=""
    prompt "$2"
    read_line __ans || __ans=""
    if [[ -z "$__ans" && $# -ge 3 ]]; then
        __ans="$3"
    fi
    printf -v "$1" '%s' "$__ans"
}

# confirm <prompt> [yes|no]
confirm() {
    local default="${2:-no}" ans hint
    [[ $AUTO_YES -eq 1 ]] && return 0
    hint='[y/N]'
    [[ "$default" == yes ]] && hint='[Y/n]'
    ask ans "$1 $hint"
    ans="${ans,,}"
    if [[ -z "$ans" ]]; then
        if [[ "$default" == yes ]]; then return 0; else return 1; fi
    fi
    [[ "$ans" =~ ^(y|yes)$ ]]
}

usage() {
    cat <<'EOF'
NiriCapture installer / updater / uninstaller.

Usage:
  install-interactive.sh [option]

Options:
  (none)          Interactive menu
  --install       Install or update without prompting
  --force         Reinstall even if the latest release is already installed
  --deps          Install/verify runtime dependencies only
  --build-deps    Install build dependencies (for building from source)
  --uninstall     Remove the installed binaries and release metadata
  --purge         Also remove configuration, cache and runtime data
  --help, -h      Show this help
  --version, -V   Show the installer version

Environment:
  PREFIX=/path                   Install prefix (default: ~/.local, or /usr/local as root)
  NIRICAPTURE_GITHUB_BASE=URL    GitHub base URL (for mirrors/testing)

Arch Linux and Fedora (and their derivatives) are fully supported, including
automatic dependency installation. Other distributions can install the
prebuilt binaries, but their dependencies must be installed manually.
EOF
}

# --- Distribution / package manager -----------------------------------------
detect_distro() {
    DISTRO_ID="unknown"
    DISTRO_NAME="Unknown"
    DISTRO_LIKE=""
    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        DISTRO_ID="${ID:-unknown}"
        DISTRO_NAME="${PRETTY_NAME:-${NAME:-$DISTRO_ID}}"
        DISTRO_LIKE="${ID_LIKE:-}"
    fi
    DISTRO_ID="${DISTRO_ID,,}"
    DISTRO_LIKE="${DISTRO_LIKE,,}"

    case "$DISTRO_ID $DISTRO_LIKE" in
        *arch*|*manjaro*|*endeavouros*) FAMILY=arch;   PKG=pacman ;;
        *fedora*|*rhel*|*centos*)       FAMILY=fedora; PKG=dnf ;;
        *)                              FAMILY=unknown; PKG="" ;;
    esac
}

runtime_packages() {
    case "$FAMILY" in
        arch)
            RUNTIME_DEPS=(grim wl-clipboard qt6-base qt6-wayland qt6-svg
                          layer-shell-qt opencv)
            ;;
        fedora)
            RUNTIME_DEPS=(grim wl-clipboard qt6-qtbase qt6-qtwayland qt6-qtsvg
                          layer-shell-qt opencv-core opencv-imgproc)
            ;;
        *)
            RUNTIME_DEPS=()
            ;;
    esac
}

build_packages() {
    case "$FAMILY" in
        arch)
            BUILD_DEPS=(cmake ninja gcc pkgconf qt6-base qt6-wayland qt6-svg
                        layer-shell-qt opencv nlohmann-json icu openssl glib2
                        libpulse pipewire fftw ffmpeg wayland wayland-protocols)
            ;;
        fedora)
            BUILD_DEPS=(cmake ninja-build gcc-c++ pkgconf-pkg-config
                        qt6-qtbase-devel qt6-qtbase-private-devel
                        qt6-qtwayland-devel qt6-qtsvg-devel
                        layer-shell-qt-devel opencv-devel nlohmann-json-devel
                        wayland-devel wayland-protocols-devel libicu-devel
                        openssl-devel glib2-devel pulseaudio-libs-devel
                        pipewire-devel fftw-devel ffmpeg-free-devel)
            ;;
        *)
            BUILD_DEPS=()
            ;;
    esac
}

pkg_installed() {
    case "$PKG" in
        pacman) pacman -Qq "$1" >/dev/null 2>&1 ;;
        dnf)    rpm -q "$1" >/dev/null 2>&1 ;;
        *)      return 1 ;;
    esac
}

# install_packages <label> <package...>
install_packages() {
    local label="$1"; shift
    local missing=() p
    for p in "$@"; do
        pkg_installed "$p" || missing+=("$p")
    done

    if ((${#missing[@]} == 0)); then
        log "All $label are already installed."
        return 0
    fi

    info "Missing $label: ${missing[*]}"
    if [[ "$FAMILY" == unknown ]]; then
        warn "Automatic dependency installation is not supported on $DISTRO_NAME."
        warn "Install the packages above with your package manager, then re-run."
        return 1
    fi
    if [[ $EUID -ne 0 ]] && ! have sudo; then
        warn "sudo is not available; install the packages above as root."
        return 1
    fi

    confirm "Install the missing $label?" yes \
        || { warn "Skipped $label installation."; return 1; }

    log "Installing $label..."
    local rc=0
    if [[ $EUID -eq 0 ]]; then
        case "$PKG" in
            pacman) pacman -S --needed --noconfirm "${missing[@]}" || rc=$? ;;
            dnf)    dnf install -y "${missing[@]}" || rc=$? ;;
        esac
    else
        case "$PKG" in
            pacman) sudo pacman -S --needed --noconfirm "${missing[@]}" || rc=$? ;;
            dnf)    sudo dnf install -y "${missing[@]}" || rc=$? ;;
        esac
    fi

    if [[ $rc -ne 0 ]]; then
        warn "Package installation failed; continuing anyway."
        return 1
    fi
    log "$label installed."
}

install_runtime_deps() {
    runtime_packages
    if ((${#RUNTIME_DEPS[@]} == 0)); then
        warn "No runtime package list for $DISTRO_NAME."
        check_runtime_commands
        return 1
    fi
    install_packages "runtime dependencies" "${RUNTIME_DEPS[@]}"
}

install_build_deps() {
    build_packages
    if ((${#BUILD_DEPS[@]} == 0)); then
        warn "No build dependency list for $DISTRO_NAME."
        return 1
    fi
    install_packages "build dependencies" "${BUILD_DEPS[@]}"
}

# --- Prefix / paths ----------------------------------------------------------
resolve_prefix() {
    if [[ -n "${PREFIX:-}" ]]; then
        PREFIX="${PREFIX%/}"
    elif [[ $EUID -eq 0 ]]; then
        PREFIX=/usr/local
    else
        PREFIX="$DEFAULT_PREFIX"
    fi
    BINDIR="$PREFIX/bin"
}

stamp_file() { printf '%s/lib/niricapture/release\n' "$PREFIX"; }

# --- Release / version -------------------------------------------------------
fetch_latest_release() {
    local tag="" url=""
    have curl || { printf ''; return 0; }

    # 1) Follow the /releases/latest redirect. This is cheap, does not use the
    #    GitHub API rate limit, and works for private-repo tokens too.
    url=$(curl --silent --show-error --location \
        --connect-timeout 10 --max-time 30 \
        --output /dev/null --write-out '%{url_effective}' \
        "${GITHUB_BASE}/releases/latest" 2>/dev/null) || true
    url="${url%%[?#]*}"
    case "$url" in
        */releases/tag/*) tag="${url##*/releases/tag/}" ;;
    esac
    [[ "$tag" =~ ^${RELEASE_TAG_RE}$ ]] || tag=""

    # 2) Fall back to the API if the redirect was unhelpful.
    if [[ -z "$tag" ]]; then
        tag=$(curl "${CURL_OPTS[@]}" -H 'Accept: application/vnd.github+json' \
            "https://api.github.com/repos/${REPO}/releases/latest" 2>/dev/null \
            | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
            | head -n 1) || true
        [[ "$tag" =~ ^${RELEASE_TAG_RE}$ ]] || tag=""
    fi

    printf '%s' "$tag"
}

get_installed_release() {
    local bin
    for bin in "${BINARIES[@]}"; do
        if [[ ! -x "$BINDIR/$bin" ]]; then
            printf 'none'
            return 0
        fi
    done
    local file version
    file=$(stamp_file)
    if [[ -r "$file" ]]; then
        version=$(head -n 1 "$file" | tr -d '[:space:]')
        if [[ -n "$version" ]]; then
            printf '%s' "$version"
            return 0
        fi
    fi
    printf 'unknown'
}

get_installed_app_version() {
    if [[ -x "$BINDIR/niricapture" ]]; then
        "$BINDIR/niricapture" --version 2>/dev/null | awk 'NR==1{print $NF}' || true
    else
        printf 'none'
    fi
}

# --- Download / verify / install --------------------------------------------
asset_arch() {
    case "$(uname -m)" in
        x86_64|amd64)   printf 'x86_64' ;;
        aarch64|arm64)  printf 'aarch64' ;;
        *) err "Unsupported architecture: $(uname -m). Prebuilt binaries are available for x86_64 and aarch64." ;;
    esac
}

sha256_of() {
    if have sha256sum; then
        sha256sum "$1" | awk '{print $1}'
    elif have shasum; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        err "No SHA-256 tool found (install coreutils)."
    fi
}

verify_checksum() {
    local sums="$1" file="$2" name="$3" expected actual
    expected=$(awk -v n="$name" '
        { f = $2; sub(/^\*/, "", f); sub(/^\.\//, "", f)
          if (f == n) { print $1; exit } }' "$sums")
    [[ -n "$expected" ]] || err "No checksum entry for $name in sha256sums.txt."
    actual=$(sha256_of "$file")
    [[ "$actual" == "$expected" ]] \
        || err "Checksum mismatch for $name. The download may be corrupt; aborting."
    log "Checksum OK: $name"
}

download_and_install() {
    local release="$1" arch
    arch=$(asset_arch)
    have curl || err "curl is required to download NiriCapture."

    TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/niricapture.XXXXXX")
    local base="${GITHUB_BASE}/releases/download/${release}"
    local sums="$TMP_DIR/sha256sums.txt"

    info "Downloading NiriCapture ${release} (linux-${arch})..."
    curl "${CURL_OPTS[@]}" "$base/sha256sums.txt" -o "$sums" \
        || err "Could not download sha256sums.txt for ${release}."

    local bin asset
    for bin in "${BINARIES[@]}"; do
        asset="${bin}-linux-${arch}"
        info "Fetching ${asset}..."
        curl "${CURL_OPTS[@]}" "$base/$asset" -o "$TMP_DIR/$asset" \
            || err "Could not download ${asset} for ${release}."
        verify_checksum "$sums" "$TMP_DIR/$asset" "$asset"
    done

    mkdir -p "$BINDIR" "$(dirname "$(stamp_file)")"
    [[ -w "$BINDIR" ]] || err "$BINDIR is not writable. Re-run with sudo or set PREFIX to a writable directory."

    for bin in "${BINARIES[@]}"; do
        asset="${bin}-linux-${arch}"
        local dest="$BINDIR/$bin"
        if [[ -d "$dest" ]]; then
            err "$dest is a directory; remove it first."
        fi
        local staged="$dest.new.$$"
        install -m 0755 "$TMP_DIR/$asset" "$staged"
        mv -f "$staged" "$dest"
        log "Installed $dest"
    done

    printf '%s\n' "$release" > "$(stamp_file)"
    log "Recorded installed release ${release}."
}

check_path() {
    case ":$PATH:" in
        *":$BINDIR:"*) return 0 ;;
    esac
    warn "$BINDIR is not in PATH."
    case "${SHELL:-}" in
        *fish) echo "  Run: fish_add_path \"$BINDIR\"" ;;
        *zsh)  echo "  Run: echo 'export PATH=\"$BINDIR:\$PATH\"' >> ~/.zshrc && exec zsh" ;;
        *)     echo "  Run: echo 'export PATH=\"$BINDIR:\$PATH\"' >> ~/.bashrc && exec bash" ;;
    esac
}

check_runtime_commands() {
    local missing=() c
    for c in niri grim wl-copy wl-paste; do
        have "$c" || missing+=("$c")
    done
    if ((${#missing[@]})); then
        warn "Missing runtime commands: ${missing[*]}"
    else
        log "Required runtime commands are present."
    fi
}

post_install_checks() {
    check_path
    check_runtime_commands
    if have ldd && [[ -x "$BINDIR/niricapture-ui" ]]; then
        local missing
        missing=$(ldd "$BINDIR/niricapture-ui" 2>/dev/null \
            | awk '/not found/{print $1}' | sort -u | tr '\n' ' ') || true
        if [[ -n "${missing// /}" ]]; then
            warn "Missing shared libraries: $missing"
            warn "Install the runtime dependencies (menu option 2) and retry."
        else
            log "All shared libraries resolved."
        fi
    fi
}

# --- Actions -----------------------------------------------------------------
do_install() {
    have curl || err "curl is required to download NiriCapture."

    if [[ "$FAMILY" == unknown ]]; then
        warn "Unsupported distribution: $DISTRO_NAME"
        warn "Dependencies will not be installed automatically; see README requirements."
    else
        install_runtime_deps || true
    fi

    if [[ -z "$LATEST_RELEASE" ]]; then
        LATEST_RELEASE=$(fetch_latest_release)
    fi
    [[ -n "$LATEST_RELEASE" ]] \
        || err "Could not determine the latest release. Check your network connection."

    local installed
    installed=$(get_installed_release)

    if [[ "$installed" == "$LATEST_RELEASE" ]]; then
        if [[ $FORCE -eq 1 ]]; then
            info "Reinstalling NiriCapture $LATEST_RELEASE."
        elif [[ $AUTO_YES -eq 1 ]]; then
            info "NiriCapture $LATEST_RELEASE is already installed (use --force to reinstall)."
            return 0
        else
            info "NiriCapture $LATEST_RELEASE is already installed."
            confirm "Reinstall anyway?" no || return 0
        fi
    elif [[ "$installed" == "none" ]]; then
        info "Installing NiriCapture $LATEST_RELEASE."
    elif [[ "$installed" == "unknown" ]]; then
        info "Existing installation found; installing $LATEST_RELEASE."
    else
        info "Updating NiriCapture $installed -> $LATEST_RELEASE."
    fi

    download_and_install "$LATEST_RELEASE"
    post_install_checks
}

remove_path() {
    local path="$1"
    [[ -e "$path" ]] || return 0
    rm -rf -- "$path"
    log "Removed $path"
}

do_uninstall() {
    local purge="${1:-0}" ask_purge="${2:-1}"
    local removed=0 bin

    for bin in "${BINARIES[@]}"; do
        if [[ -e "$BINDIR/$bin" ]]; then
            rm -f -- "$BINDIR/$bin"
            log "Removed $BINDIR/$bin"
            removed=1
        fi
    done

    rm -f -- "$(stamp_file)"
    rmdir "$(dirname "$(stamp_file)")" 2>/dev/null || true

    if [[ $removed -eq 0 ]]; then
        info "NiriCapture was not installed in $BINDIR."
    fi

    local config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/niricapture"
    local data_dir="${XDG_DATA_HOME:-$HOME/.local/share}/niricapture"
    local cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/niricapture"
    local runtime_dirs=("/dev/shm/niricapture-$(id -u)" "/tmp/niricapture-$(id -u)")
    local runtime_dir

    if [[ $purge -eq 1 ]]; then
        remove_path "$config_dir"
        remove_path "$data_dir"
        remove_path "$cache_dir"
        for runtime_dir in "${runtime_dirs[@]}"; do
            remove_path "$runtime_dir"
        done
        log "Removed configuration, cache and runtime data."
    elif [[ $ask_purge -eq 1 && -n "$TTY" ]]; then
        if confirm "Also remove configuration and cached data?" no; then
            remove_path "$config_dir"
            remove_path "$data_dir"
            remove_path "$cache_dir"
            for runtime_dir in "${runtime_dirs[@]}"; do
                remove_path "$runtime_dir"
            done
        fi
    fi

    log "Uninstall complete."
}

# --- Menu --------------------------------------------------------------------
show_menu() {
    [[ -t 1 ]] && clear

    local installed appver
    installed=$(get_installed_release)
    appver=$(get_installed_app_version)

    printf '%s\n' "${BOLD}${CYAN}NiriCapture${NC} — installer ${INSTALLER_VERSION}"
    printf '%s\n\n' "────────────────────────────────────────"
    printf '  Distro:   %s\n' "$DISTRO_NAME"
    printf '  Prefix:   %s\n' "$PREFIX"
    printf '  Bin dir:  %s\n' "$BINDIR"

    if [[ "$installed" == "none" ]]; then
        printf '  Installed: %snot installed%s\n' "$RED" "$NC"
    elif [[ "$installed" == "unknown" ]]; then
        printf '  Installed: %sunknown%s (binary %s)\n' "$YELLOW" "$NC" "$appver"
    else
        printf '  Installed: %s%s%s (binary %s)\n' "$GREEN" "$installed" "$NC" "$appver"
    fi

    if [[ -z "$LATEST_RELEASE" ]]; then
        printf '  Latest:    %sunavailable%s\n' "$YELLOW" "$NC"
    elif [[ "$installed" == "$LATEST_RELEASE" ]]; then
        printf '  Latest:    %s%s%s (up to date)\n' "$GREEN" "$LATEST_RELEASE" "$NC"
    else
        printf '  Latest:    %s%s%s (update available)\n' "$YELLOW" "$LATEST_RELEASE" "$NC"
    fi

    printf '\n'
    printf '  %s1)%s Install / update\n' "$BOLD" "$NC"
    printf '  %s2)%s Verify / install runtime dependencies\n' "$BOLD" "$NC"
    printf '  %s3)%s Install build dependencies (source builds)\n' "$BOLD" "$NC"
    printf '  %s4)%s Uninstall\n' "$BOLD" "$NC"
    printf '  %s5)%s Exit\n' "$BOLD" "$NC"
    printf '\n'
}

interactive_menu() {
    detect_distro
    resolve_prefix
    LATEST_RELEASE=$(fetch_latest_release)
    if [[ -z "$LATEST_RELEASE" ]]; then
        warn "Could not fetch the latest release (network or rate limit)."
    fi

    local choice
    while true; do
        show_menu
        prompt "Select option [1-5]: "
        if ! read_line choice; then
            warn "No input available; exiting."
            exit 1
        fi
        case "$choice" in
            1) do_install ;;
            2) install_runtime_deps || true; check_runtime_commands ;;
            3) install_build_deps || true ;;
            4) do_uninstall 0 ;;
            5) log "Goodbye."; exit 0 ;;
            *) warn "Invalid option; choose 1-5."; sleep 1; continue ;;
        esac
        printf '\n'
        prompt "Press Enter to continue..."
        read_line _ || true
    done
}

# --- Entry point -------------------------------------------------------------
main() {
    case "${1:-}" in
        '')
            interactive_menu
            ;;
        --install|-y|--yes)
            AUTO_YES=1
            detect_distro
            resolve_prefix
            do_install
            ;;
        --force|--reinstall)
            AUTO_YES=1
            FORCE=1
            detect_distro
            resolve_prefix
            do_install
            ;;
        --deps)
            detect_distro
            resolve_prefix
            install_runtime_deps || true
            check_runtime_commands
            ;;
        --build-deps)
            detect_distro
            resolve_prefix
            install_build_deps || true
            ;;
        --uninstall)
            AUTO_YES=1
            detect_distro
            resolve_prefix
            do_uninstall 0 0
            ;;
        --purge)
            AUTO_YES=1
            detect_distro
            resolve_prefix
            do_uninstall 1 0
            ;;
        -h|--help)
            usage
            ;;
        -V|--version)
            printf 'NiriCapture installer %s\n' "$INSTALLER_VERSION"
            ;;
        *)
            usage >&2
            exit 2
            ;;
    esac
}

# Run main when executed directly or piped to bash (`curl | bash`), but not
# when this file is sourced by another script.
if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
