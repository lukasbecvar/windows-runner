#!/usr/bin/env bash
# Install / set up windows-runner in the directory this script lives in.
#
# Works for both ways of getting the runner:
#   * unpacked release archive: everything is already there; the host is
#     only checked.
#   * git clone: the runtime and prefix are not in git. Whatever is missing is
#     downloaded and built here (Debian rootfs, GE-Proton, Windows prefix with
#     VC++ 2008-2022, core fonts and .NET 4.8). Takes ~15 min and ~4 GB; the
#     build tools are installed with sudo apt after asking.
#
#   ./install.sh                 set up what is missing, check the host
#   ./install.sh --link [NAME]   also create ~/.local/bin/NAME (default: winrun)
#   ./install.sh --unlink [NAME] remove that link again
#   ./install.sh --no-dotnet48   do not install .NET Framework 4.8
#   ./install.sh --yes           do not ask before installing build tools
set -uo pipefail

ROOT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")"
LINK=0 UNLINK=0 NAME=winrun DOTNET=1 YES=0
while (( $# )); do
    case "$1" in
        --link) LINK=1; [[ "${2:-}" != "" && "${2:-}" != -* ]] && { NAME="$2"; shift; } ;;
        --unlink) UNLINK=1; [[ "${2:-}" != "" && "${2:-}" != -* ]] && { NAME="$2"; shift; } ;;
        --no-dotnet48) DOTNET=0 ;;
        -y|--yes) YES=1 ;;
        -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
        *) echo "unknown option $1" >&2; exit 2 ;;
    esac
    shift
done

ok()   { printf '  [ ok ] %s\n' "$*"; }
warn() { printf '  [warn] %s\n' "$*"; }
fail() { printf '  [FAIL] %s\n' "$*"; FAILED=1; }
FAILED=0

echo "windows-runner in: $ROOT"

# ------------------------------------------------------------------ setup
# Missing pieces = this is a fresh git clone (or an interrupted setup).
needs_setup() {
    [[ -x "$ROOT/runtime/rootfs/usr/bin/bash" && -f "$ROOT/runtime/wine/proton" \
       && -f "$ROOT/prefix/pfx/system.reg" && -f "$ROOT/prefix/pfx/winetricks.log" ]] || return 0
    local WINDOWS_COMPONENTS="" v
    # shellcheck source=build/versions.sh
    . "$ROOT/build/versions.sh"
    (( DOTNET )) && WINDOWS_COMPONENTS+=" dotnet48"
    for v in $WINDOWS_COMPONENTS; do
        grep -qx "$v" "$ROOT/prefix/pfx/winetricks.log" || return 0
    done
    return 1
}

# Tools needed to build the runtime (not needed to run it).
BUILD_CMDS=(bwrap mmdebstrap newuidmap newgidmap curl tar zstd xz sha512sum sha256sum python3)
APT_PKGS="bubblewrap mmdebstrap uidmap debian-archive-keyring curl tar zstd xz-utils coreutils python3"

install_build_tools() {
    local missing=() c
    for c in "${BUILD_CMDS[@]}"; do command -v "$c" >/dev/null 2>&1 || missing+=("$c"); done
    [[ -f /usr/share/keyrings/debian-archive-keyring.gpg ]] || missing+=(debian-archive-keyring)
    (( ${#missing[@]} == 0 )) && return 0

    echo
    echo "Build tools missing: ${missing[*]}"
    if ! command -v apt-get >/dev/null 2>&1; then
        echo "Install the equivalents of these Debian packages with your package manager:"
        echo "  $APT_PKGS"
        echo "then run ./install.sh again."
        exit 1
    fi
    echo "They can be installed with:"
    echo "  sudo apt-get install -y $APT_PKGS"
    if (( ! YES )); then
        read -r -p "Install them now? [Y/n] " a
        [[ -z "$a" || "$a" == [YyAa]* ]] || { echo "Aborted."; exit 1; }
    fi
    # shellcheck disable=SC2086
    sudo apt-get install -y $APT_PKGS || { echo "Installing build tools failed."; exit 1; }
}

if needs_setup; then
    echo
    echo "The runtime is not complete here (fresh git clone?) - setting it up."
    echo "This downloads ~1.5 GB and takes about 15 minutes."
    install_build_tools
    pkg_args=(--no-tests)
    (( DOTNET )) && pkg_args+=(--with-dotnet48)
    echo
    if ! "$ROOT/build/package.sh" "${pkg_args[@]}"; then
        echo
        echo "Setup did not finish (see the messages above; logs are in $ROOT/logs)."
        echo "Run ./install.sh again: it continues with what is still missing."
        exit 1
    fi
    # setup succeeded: leave no setup logs behind
    find "$ROOT/logs" "$ROOT/tmp" -mindepth 1 ! -name .keep -exec rm -rf {} + 2>/dev/null
fi

# ------------------------------------------------------------------ host checks
echo
echo "Host checks:"
[[ "$(uname -m)" == x86_64 ]] && ok "x86_64 CPU" || fail "x86_64 CPU required (found $(uname -m))"

if command -v bwrap >/dev/null 2>&1; then
    ok "bubblewrap: $(bwrap --version 2>/dev/null)"
    if bwrap --ro-bind / / --dev /dev true 2>/dev/null; then
        ok "unprivileged sandbox works"
    else
        fail "bwrap cannot create a sandbox (user namespaces disabled or restricted by AppArmor)"
    fi
else
    fail "bubblewrap missing — Debian/Ubuntu: sudo apt install bubblewrap | Fedora: sudo dnf install bubblewrap | Arch: sudo pacman -S bubblewrap"
fi

fs="$(stat -f -c %T "$ROOT" 2>/dev/null)"
case "$fs" in
    msdos|vfat|exfat|ntfs|fuseblk|ntfs3) fail "filesystem '$fs' cannot hold the Windows prefix (needs symlinks); move the directory to ext4/btrfs/xfs" ;;
    *) ok "filesystem: $fs" ;;
esac
[[ -w "$ROOT/prefix" ]] && ok "directory is writable" || fail "$ROOT/prefix is not writable"

if [[ -n "${WAYLAND_DISPLAY:-}" || -n "${DISPLAY:-}" ]]; then ok "graphical session: ${WAYLAND_DISPLAY:+Wayland }${DISPLAY:+X11 $DISPLAY}"
else warn "no graphical session in this terminal (DISPLAY/WAYLAND_DISPLAY unset)"; fi
if [[ -S "${XDG_RUNTIME_DIR:-/nonexistent}/pulse/native" || -S "${XDG_RUNTIME_DIR:-/nonexistent}/pipewire-0" ]]; then ok "audio: PipeWire/PulseAudio"
else warn "no PipeWire/PulseAudio socket: no sound"; fi

if [[ -e /dev/nvidiactl ]]; then
    v="$(head -1 /proc/driver/nvidia/version 2>/dev/null | grep -oE ' [0-9]{3,}\.[0-9]+(\.[0-9]+)? ' | tr -d ' ')"
    ok "GPU: NVIDIA driver ${v:-?} (host driver is used)"
elif ls /sys/class/drm/renderD*/device/driver >/dev/null 2>&1; then
    ok "GPU: $(for d in /sys/class/drm/renderD*/device/driver; do basename "$(readlink -f "$d")"; done | sort -u | tr '\n' ' ')(bundled Mesa)"
else
    warn "no GPU found: programs will render on the CPU (slow)"
fi

missing_rt=0
for f in runtime/rootfs/usr/bin/bash runtime/wine/proton prefix/pfx/system.reg; do
    [[ -e "$ROOT/$f" ]] || { fail "missing $f"; missing_rt=1; }
done
(( missing_rt )) || ok "runtime and Windows prefix present"

# ------------------------------------------------------------------ link
if (( UNLINK )); then
    l="$HOME/.local/bin/$NAME"
    if [[ -L "$l" && "$(readlink -f "$l")" == "$ROOT/wine" ]]; then rm -f "$l" && echo && echo "removed $l"
    else echo; echo "$l is not a link to this runner; left alone"; fi
fi
if (( LINK )); then
    echo
    if [[ "$NAME" == wine ]]; then
        echo "refusing to name the link 'wine': it would shadow a system Wine. Use another name."
    else
        mkdir -p "$HOME/.local/bin"
        ln -sfn "$ROOT/wine" "$HOME/.local/bin/$NAME"
        echo "created $HOME/.local/bin/$NAME -> $ROOT/wine"
        case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "note: add ~/.local/bin to PATH to use '$NAME' everywhere";; esac
    fi
fi

echo
if (( FAILED )); then
    echo "Some checks failed (see above)."
    exit 1
fi
echo "Ready. Examples:"
echo "  $ROOT/wine --runner-info"
echo "  $ROOT/wine ~/Downloads/setup.exe"
