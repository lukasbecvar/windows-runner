# shellcheck shell=bash
# Builds the bubblewrap command line.
#
# Sandbox layout (paths inside the sandbox are constant, which is what makes
# the project relocatable):
#   /usr, /etc, /bin, /lib, ...     runtime/rootfs   (read-only)
#   /run/runner                     project root     (prefix/logs/cache/data writable,
#                                                     runtime/scripts/config read-only)
#   /tmp                            project tmp/     (shared by all runs so concurrent
#                                                     launches find the same wineserver)
#   /run/runner-host                generated GPU config + host NVIDIA libraries
#   /run/user/$UID                  only the display/audio sockets
#   $HOME, /mnt, /media, ...        host paths at identical locations (configurable)
#   current dir + EXE dir           always made visible at identical locations

BWRAP_ARGS=()
SANDBOX_ENV=()
SB_SHM_DIR=""

_sb_add_env() { SANDBOX_ENV+=("$1=$2"); }

# Is host path $1 already visible in the sandbox through one of the binds in
# SB_HOST_BINDS?
declare -ga SB_HOST_BINDS=()
_sb_covered() {
    local p="$1" b
    for b in "${SB_HOST_BINDS[@]}"; do
        [[ "$p" == "$b" || "$p" == "$b"/* ]] && return 0
    done
    return 1
}

# Paths that must never be bound over (they belong to the runtime itself).
_sb_reserved() {
    case "$1" in
        /|/usr|/usr/*|/etc|/etc/*|/bin|/bin/*|/sbin|/sbin/*|/lib|/lib/*|/lib64|/lib64/*|\
        /proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/tmp|/run|/run/runner|/run/runner/*|\
        /run/runner-host|/run/runner-host/*|/run/user|/run/user/*|/var|/opt) return 0 ;;
    esac
    return 1
}

# sb_bind_host PATH MODE(rw|ro) -- expose a host path at the same location.
sb_bind_host() {
    local p="$1" mode="${2:-rw}"
    [[ -e "$p" ]] || return 0
    p="$(readlink -f -- "$p")"
    if _sb_reserved "$p"; then
        log_debug "not binding reserved path $p"
        return 0
    fi
    _sb_covered "$p" && return 0
    if [[ "$mode" == ro ]]; then BWRAP_ARGS+=(--ro-bind "$p" "$p")
    else BWRAP_ARGS+=(--bind "$p" "$p"); fi
    SB_HOST_BINDS+=("$p")
}

# A path the user explicitly needs (cwd / exe dir): if it is reserved (e.g.
# the EXE lives in /tmp or /usr) we cannot map it at the same location.
sb_require_host_path() {
    local p; p="$(readlink -f -- "$1")"
    if _sb_reserved "$p" && ! _sb_covered "$p"; then
        return 1
    fi
    sb_bind_host "$p" rw
}

sandbox_build() {
    local root="$1" rundir="$2"
    local rootfs="$root/runtime/rootfs"
    local uid; uid="$(id -u)"
    local xdg="/run/user/$uid"

    BWRAP_ARGS=(
        --die-with-parent
        --unshare-cgroup-try
        # base system from the bundled rootfs (merged-/usr Debian)
        --ro-bind "$rootfs/usr" /usr
        --ro-bind "$rootfs/etc" /etc
        --symlink usr/bin /bin
        --symlink usr/sbin /sbin
        --symlink usr/lib /lib
        --symlink usr/lib64 /lib64
        --ro-bind "$rootfs/var" /var
        --tmpfs /var/tmp
        --proc /proc
        --dev /dev
        --ro-bind /sys /sys
        --tmpfs /run
        --dir /run/lock
        --dir /opt
        # project
        --bind "$root" "$C_ROOT"
        --ro-bind "$root/runtime" "$C_RUNTIME"
        --ro-bind "$root/scripts" "$C_ROOT/scripts"
        --ro-bind "$root/config" "$C_ROOT/config"
        --ro-bind "$root/build" "$C_ROOT/build"
        --bind "$root/tmp" /tmp
        # per-run generated /etc files
        --ro-bind "$rundir/passwd" /etc/passwd
        --ro-bind "$rundir/group" /etc/group
        --dir "$xdg"
        --chmod 0700 "$xdg"
    )

    # Host files that describe the host (not libraries): name resolution, time zone.
    local f
    for f in /etc/resolv.conf /etc/hosts /etc/localtime /etc/machine-id; do
        [[ -e "$f" ]] && BWRAP_ARGS+=(--ro-bind "$(readlink -f -- "$f")" "$f")
    done
    [[ -d /run/systemd/resolve ]] && BWRAP_ARGS+=(--ro-bind /run/systemd/resolve /run/systemd/resolve)
    # udev database lets SDL/Wine enumerate gamepads
    [[ -d /run/udev ]] && BWRAP_ARGS+=(--ro-bind /run/udev /run/udev)

    # ---------------- devices
    if config_bool sandbox.input_devices true; then
        [[ -d /dev/input ]] && BWRAP_ARGS+=(--dev-bind /dev/input /dev/input)
        for f in /dev/hidraw* /dev/uinput; do
            [[ -r "$f" && -w "$f" ]] && BWRAP_ARGS+=(--dev-bind "$f" "$f")
        done
    fi
    # Shared memory used by wineserver (fsync/esync). All launches of this
    # runner must see the same /dev/shm or a second program cannot join the
    # running wineserver, so a private per-runner directory on the host's
    # /dev/shm (RAM, cleared on reboot) is mounted there.
    if [[ -d /dev/shm && -w /dev/shm ]]; then
        local shm_id shm_dir
        shm_id="$(printf '%s' "$root" | sha256sum | cut -c1-12)"
        shm_dir="/dev/shm/windows-runner-$uid-$shm_id"
        SB_SHM_DIR="$shm_dir"
        mkdir -p -m 0700 "$shm_dir" 2>/dev/null
        if [[ -d "$shm_dir" && -O "$shm_dir" ]]; then
            BWRAP_ARGS+=(--bind "$shm_dir" /dev/shm)
        else
            log_warn "cannot use $shm_dir; simultaneous launches may fail"
        fi
    fi
    [[ -e /dev/ntsync ]] && BWRAP_ARGS+=(--dev-bind /dev/ntsync /dev/ntsync)
    [[ -d /dev/snd ]] && config_bool sandbox.alsa_devices false && BWRAP_ARGS+=(--dev-bind /dev/snd /dev/snd)
    BWRAP_ARGS+=("${GPU_BWRAP_ARGS[@]}")

    # ---------------- display
    local have_display=0
    if [[ -n "${DISPLAY:-}" ]]; then
        if [[ -d /tmp/.X11-unix ]]; then
            BWRAP_ARGS+=(--ro-bind /tmp/.X11-unix /tmp/.X11-unix)
        fi
        _sb_add_env DISPLAY "$DISPLAY"
        if [[ -n "${XAUTHORITY:-}" && -f "$XAUTHORITY" ]]; then
            BWRAP_ARGS+=(--ro-bind "$XAUTHORITY" "$xdg/Xauthority")
            _sb_add_env XAUTHORITY "$xdg/Xauthority"
        elif [[ -f "${HOME:-/nonexistent}/.Xauthority" ]]; then
            BWRAP_ARGS+=(--ro-bind "$HOME/.Xauthority" "$xdg/Xauthority")
            _sb_add_env XAUTHORITY "$xdg/Xauthority"
        fi
        have_display=1
    fi
    if [[ -n "${WAYLAND_DISPLAY:-}" && -n "${XDG_RUNTIME_DIR:-}" ]]; then
        local wl="$WAYLAND_DISPLAY"
        [[ "$wl" == /* ]] || wl="$XDG_RUNTIME_DIR/$wl"
        if [[ -S "$wl" ]]; then
            BWRAP_ARGS+=(--ro-bind "$wl" "$xdg/wayland-0")
            _sb_add_env WAYLAND_DISPLAY wayland-0
            have_display=1
        fi
    fi
    (( have_display )) || log_warn "no DISPLAY or WAYLAND_DISPLAY: graphical applications will not be able to open windows"
    [[ -n "${XDG_SESSION_TYPE:-}" ]] && _sb_add_env XDG_SESSION_TYPE "$XDG_SESSION_TYPE"

    # ---------------- audio
    local have_audio=0
    if [[ -n "${XDG_RUNTIME_DIR:-}" ]]; then
        if [[ -S "$XDG_RUNTIME_DIR/pulse/native" ]]; then
            BWRAP_ARGS+=(--dir "$xdg/pulse" --ro-bind "$XDG_RUNTIME_DIR/pulse/native" "$xdg/pulse/native")
            _sb_add_env PULSE_SERVER "unix:$xdg/pulse/native"
            have_audio=1
        fi
        if [[ -S "$XDG_RUNTIME_DIR/pipewire-0" ]]; then
            BWRAP_ARGS+=(--ro-bind "$XDG_RUNTIME_DIR/pipewire-0" "$xdg/pipewire-0")
            have_audio=1
        fi
        if config_bool sandbox.dbus_session false && [[ -S "$XDG_RUNTIME_DIR/bus" ]]; then
            BWRAP_ARGS+=(--ro-bind "$XDG_RUNTIME_DIR/bus" "$xdg/bus")
            _sb_add_env DBUS_SESSION_BUS_ADDRESS "unix:path=$xdg/bus"
        fi
    fi
    (( have_audio )) || log_debug "no PulseAudio/PipeWire socket found: audio disabled"
    _sb_add_env XDG_RUNTIME_DIR "$xdg"

    # ---------------- host file access
    if config_bool access.home true && [[ -n "${HOME:-}" && -d "$HOME" ]]; then
        if config_bool access.home_readonly false; then sb_bind_host "$HOME" ro
        else sb_bind_host "$HOME" rw; fi
    fi
    local p
    while IFS= read -r p; do
        [[ -n "$p" ]] && sb_bind_host "$p" rw
    done <<< "$(config_get access.paths $'/mnt\n/media\n/run/media\n/drives\n/srv\n/data')"
    while IFS= read -r p; do
        [[ -n "$p" ]] && sb_bind_host "$p" ro
    done <<< "$(config_get access.readonly_paths '')"
}
