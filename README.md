# NiriCapture

NiriCapture is a screenshot and annotation tool for the
[niri](https://github.com/YaLTeR/niri) Wayland compositor.

It is a Niri-focused fork of [HyprCapture](https://github.com/gfhdhytghd/HyprCapture).
The Hyprland plugin, the compositor-side recording pipeline and the video
recorder have been removed; what remains is the screenshot workflow:

- **Region** capture
- **Fullscreen** capture
- **Window** capture through `niri msg pick-window`
- On-the-fly annotation editor
- Save to disk and copy to the Wayland clipboard
- Result thumbnail and optional screenshot notification
- OCR and text selection in the editor

Scrolling screenshots and video recording are intentionally not included.
Use OBS or another recorder for video.

## Status

Region, window and fullscreen captures are verified on niri 26.04.
Every capture opens the annotation editor directly, so annotations, crop,
save and clipboard copy work without a compositor plugin.

## Install (interactive)

```sh
# Interactive installer (detects distro, installs deps, checks updates, uninstalls)
curl -fsSL https://raw.githubusercontent.com/tm0090/NiriCapture/main/install-interactive.sh | bash
```

The interactive installer:
- Detects Arch Linux and Fedora (including derivatives)
- Installs only the runtime packages that are missing
  (grim, wl-clipboard, Qt6, LayerShellQt, OpenCV)
- Tracks the installed release tag, so update checks are reliable
- Downloads the release assets to a temporary directory, verifies their
  SHA-256 checksums, and only then replaces the installed binaries
- Installs to `~/.local/bin` (or `$PREFIX/bin` if set)
- Supports clean uninstall (binaries + optional config/cache/runtime data)

Non-interactive usage:
```sh
# Install/update without prompts (skips if already up to date)
./install-interactive.sh --install

# Force a reinstall of the latest release
./install-interactive.sh --force

# Runtime dependencies only
./install-interactive.sh --deps

# Build dependencies (for building from source)
./install-interactive.sh --build-deps

# Remove binaries and release metadata
./install-interactive.sh --uninstall

# Remove binaries plus config, cache and runtime data
./install-interactive.sh --purge
```

Install to a custom prefix (defaults to `~/.local`, or `/usr/local` as root):
```sh
PREFIX=/opt/niricapture ./install-interactive.sh --install
```

Add to PATH if needed:
```sh
export PATH="$HOME/.local/bin:$PATH"
```

On distributions other than Arch/Fedora the binaries can still be installed, but
the installer will not install packages automatically; install the
[requirements](#requirements) first.

## Requirements

- niri with `niri msg` available
- `grim` and `wl-copy` in `PATH`
- Qt 6 (Widgets, Gui, Svg, DBus, Network)
- LayerShellQt 6
- OpenCV
- CMake 3.19+ and Ninja (only for building from source)

On Fedora the runtime dependency that is easy to miss is `layer-shell-qt`:

```sh
sudo dnf install layer-shell-qt grim wl-clipboard
```

## Build from source

```sh
cmake -S . -B build -G Ninja \
  -DNIRICAPTURE_NIRI_ONLY=ON \
  -DCMAKE_BUILD_TYPE=Release
cmake --build build -j"$(nproc)"
```

The Niri-only build does not require Hyprland, Lua, or the Hyprland plugin
headers.

## Usage

```sh
./build/niricapture region       # select a region
./build/niricapture fullscreen   # capture the whole desktop
./build/niricapture window       # pick a window
```

Options:

```
--output NAME       Restrict fullscreen/region capture to one output
--current-output    Restrict to the focused output
--cursor            Include the mouse pointer
--ui PATH           Use a specific UI helper binary
--dry-run           Print the session JSON instead of launching the UI
-h, --help          Show help
```

`niricapture` starts `niricapture-ui`, which reads `NIRI_SOCKET` from the
environment. Bind the commands above to your niri key bindings, for example:

```kdl
binds {
    Mod+Print { spawn "niricapture" "region"; }
    Mod+Shift+Print { spawn "niricapture" "window"; }
    Print { spawn "niricapture" "fullscreen"; }
}
```

## Files

Settings and the editor palette are stored under:

```
~/.config/niricapture/
```

Private capture artifacts live in:

```
/dev/shm/niricapture-$UID/
```

## License

NiriCapture is distributed under the GNU General Public License v3.0.
See [LICENSE](LICENSE).
