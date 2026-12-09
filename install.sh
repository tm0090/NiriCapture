#!/usr/bin/env bash
# NiriCapture install/update/uninstall script
# Usage: curl -fsSL https://raw.githubusercontent.com/tm0090/NiriCapture/main/install.sh | bash
#        curl -fsSL https://raw.githubusercontent.com/tm0090/NiriCapture/main/install.sh | bash -s -- --uninstall
#        ./install.sh [--uninstall] [--prefix DIR] [--version TAG]

set -euo pipefail

REPO="tm0090/NiriCapture"
BINARIES=("niricapture" "niricapture-ui")
DEFAULT_PREFIX="${HOME}/.local"
VERSION="${VERSION:-latest}"

usage() {
    cat <<EOF
Usage: $0 [options]
Options:
  --uninstall       Remove installed binaries
  --prefix DIR      Installation prefix (default: ~/.local)
  --version TAG     Release tag to install (default: latest)
  --help            Show this help

Environment:
  PREFIX            Same as --prefix
  VERSION           Same as --version
EOF
}

log() { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
err() { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; exit 1; }

uninstall=0
prefix="$DEFAULT_PREFIX"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --uninstall) uninstall=1 ;;
        --prefix) prefix="${2:-}"; shift ;;
        --version) VERSION="${2:-}"; shift ;;
        --help) usage; exit 0 ;;
        *) err "Unknown option: $1" ;;
    esac
    shift
done

prefix="${PREFIX:-$prefix}"
bindir="${prefix}/bin"
mkdir -p "$bindir"

arch="$(uname -m)"
case "$arch" in
    x86_64|amd64) asset_arch="x86_64" ;;
    aarch64|arm64) asset_arch="aarch64" ;;
    *) err "Unsupported architecture: $arch" ;;
esac

os="$(uname -s | tr '[:upper:]' '[:lower:]')"
case "$os" in
    linux) asset_os="linux" ;;
    *) err "Unsupported OS: $os (only Linux is supported)" ;;
esac

asset_platform="${asset_os}-${asset_arch}"

get_latest_release() {
    curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest" \
        | grep -o '"tag_name": *"[^"]*"' | cut -d'"' -f4
}

download_asset() {
    local tag="$1"
    local asset="$2"
    local url="https://github.com/${REPO}/releases/download/${tag}/${asset}"
    curl -fsSL "$url" -o "/tmp/${asset}"
}

verify_checksum() {
    local file="$1"
    local expected="$2"
    local actual
    actual=$(sha256sum "$file" | cut -d' ' -f1)
    [[ "$actual" == "$expected" ]]
}

install_binaries() {
    local tag="$1"
    log "Installing NiriCapture ${tag} for ${asset_platform}"

    for bin in "${BINARIES[@]}"; do
        local asset="${bin}-${asset_platform}"
        log "Downloading ${asset}..."
        download_asset "$tag" "$asset"
        chmod +x "/tmp/${asset}"
        mv "/tmp/${asset}" "${bindir}/${bin}"
        log "Installed ${bindir}/${bin}"
    done

    # Also download checksums if available
    if download_asset "$tag" "sha256sums.txt" 2>/dev/null; then
        log "Verifying checksums..."
        while read -r sum file; do
            if [[ -f "${bindir}/${file}" ]]; then
                if verify_checksum "${bindir}/${file}" "$sum"; then
                    log "Checksum OK: ${file}"
                else
                    warn "Checksum mismatch: ${file}"
                fi
            fi
        done < /tmp/sha256sums.txt
    fi
}

uninstall_binaries() {
    log "Uninstalling NiriCapture from ${bindir}"
    for bin in "${BINARIES[@]}"; do
        if [[ -f "${bindir}/${bin}" ]]; then
            rm -f "${bindir}/${bin}"
            log "Removed ${bindir}/${bin}"
        fi
    done
}

check_path() {
    case ":$PATH:" in
        *":${bindir}:"*) return 0 ;;
        *) return 1 ;;
    esac
}

main() {
    if [[ $uninstall -eq 1 ]]; then
        uninstall_binaries
        log "Uninstall complete"
        return
    fi

    if [[ "$VERSION" == "latest" ]]; then
        log "Fetching latest release..."
        VERSION=$(get_latest_release)
        [[ -n "$VERSION" ]] || err "Could not determine latest release"
    fi
    log "Target version: ${VERSION}"

    install_binaries "$VERSION"

    log "Install complete!"
    echo
    if ! check_path; then
        warn "${bindir} is not in your PATH."
        echo "Add it to your shell config (~/.bashrc, ~/.zshrc, ~/.config/fish/config.fish):"
        echo "  export PATH=\"${bindir}:\$PATH\""
        echo
    fi
    echo "Run 'niricapture --help' to get started."
}

main "$@"