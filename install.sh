#!/usr/bin/env bash
# Post-install check for an unpacked windows-runner directory.
#
# The runner needs no installation: unpack the release archive anywhere and
# run ./wine. This script only checks the host and, optionally, puts a
# command on your PATH.
#
#   ./install.sh                 check host requirements
#   ./install.sh --link [NAME]   also create ~/.local/bin/NAME (default: winrun)
#   ./install.sh --unlink [NAME] remove that link again
set -uo pipefail

ROOT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")"
LINK=0 UNLINK=0 NAME=winrun
while (( $# )); do
    case "$1" in
        --link) LINK=1; [[ "${2:-}" != "" && "${2:-}" != -* ]] && { NAME="$2"; shift; } ;;
        --unlink) UNLINK=1; [[ "${2:-}" != "" && "${2:-}" != -* ]] && { NAME="$2"; shift; } ;;
        -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
        *) echo "unknown option $1" >&2; exit 2 ;;
    esac
    shift
done

ok()   { printf '  [ ok ] %s\n' "$*"; }
warn() { printf '  [warn] %s\n' "$*"; }
fail() { printf '  [FAIL] %s\n' "$*"; FAILED=1; }
FAILED=0

echo "windows-runner in: $ROOT"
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

for f in runtime/rootfs/usr/bin/bash runtime/wine/proton prefix/pfx/system.reg; do
    [[ -e "$ROOT/$f" ]] || fail "missing $f — incomplete archive?"
done
(( FAILED )) || ok "runtime files present"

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
