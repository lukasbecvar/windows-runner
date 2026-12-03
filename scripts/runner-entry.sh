#!/bin/bash
# Runs INSIDE the sandbox (bundled rootfs). Sets up the environment for the
# bundled Proton/Wine backend and starts the requested command.
#
# Usage: runner-entry.sh MODE [ARGS...]
#   exe   PATH [ARGS...]   run a Windows program (unix path)
#   file  PATH [ARGS...]   open a non-.exe file (msi/bat/lnk/...) via start /unix
#   cmd   NAME [ARGS...]   run a Wine builtin/command (winecfg, regedit, cmd, ...)
#   init                    create/upgrade the prefix and exit
#   kill                    stop the wineserver of the prefix
#   shell [ARGS...]         interactive shell inside the sandbox (debugging)
#   info                    print diagnostics
set -u

R=/run/runner
BACKEND_DIR="$R/runtime/wine"
PROTON="$BACKEND_DIR/proton"

export HOME="$R/data/home"
export USER="${RUNNER_USER:-user}" LOGNAME="${RUNNER_USER:-user}"
export PATH=/usr/local/bin:/usr/bin:/bin
export XDG_CACHE_HOME="$R/cache" XDG_CONFIG_HOME="$R/data/config" XDG_DATA_HOME="$R/data/share"
export TMPDIR=/tmp
# Use the caller's locale when the rootfs has it, otherwise C.UTF-8 (keeps
# UTF-8 file names working; Windows region settings then default to en-US).
_locale_ok() { [[ -z "$1" || "$1" == C || "$1" == C.* || "$1" == POSIX ]] || locale -a 2>/dev/null | grep -qixF "$(sed 's/\.utf-\?8$/.utf8/I' <<<"$1")"; }
for _v in LANG LC_ALL LC_CTYPE LC_NUMERIC LC_TIME LC_COLLATE LC_MONETARY LC_MESSAGES LC_PAPER LC_NAME LC_ADDRESS LC_TELEPHONE LC_MEASUREMENT LC_IDENTIFICATION; do
    [[ -n "${!_v:-}" ]] && ! _locale_ok "${!_v}" && export "$_v=C.UTF-8"
done
unset _v
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$R/data/steam" \
         "$R/cache/dxvk" "$R/cache/vkd3d" "$R/cache/mesa" "$R/cache/nvidia" 2>/dev/null

# ---------------------------------------------------------------- graphics
# Mesa ICDs (incl. lavapipe CPU fallback) come from the rootfs and are found
# by the Vulkan loader automatically; NVIDIA's ICD is added on top.
if [[ "${RUNNER_HAS_NVIDIA:-0}" == 1 ]]; then
    export VK_ADD_DRIVER_FILES="$RUNNER_NVIDIA_ICD"
    export VK_ADD_LAYER_PATH="$RUNNER_NVIDIA_LAYERS"
    export __EGL_VENDOR_LIBRARY_FILENAMES="$RUNNER_NVIDIA_EGL:/usr/share/glvnd/egl_vendor.d/50_mesa.json"
    export LD_LIBRARY_PATH="$RUNNER_NVIDIA_LIBDIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export __GL_SHADER_DISK_CACHE_PATH="$R/cache/nvidia"
    export __GL_SHADER_DISK_CACHE_SKIP_CLEANUP=1
    # DLSS support files shipped by the NVIDIA driver
    [[ -f /run/runner-host/wine/nvngx.dll ]] && export PROTON_NVNGX_PATH=/run/runner-host/wine
fi
# With a real GPU present, hide the software Vulkan driver (lavapipe) from
# programs: some engines pick the first/any Vulkan device instead of the best
# one and would end up rendering on the CPU. lavapipe stays available when
# there is no GPU, or with --runner-gpu=cpu.
if [[ "${RUNNER_GPU:-auto}" != cpu && ( "${RUNNER_HAS_NVIDIA:-0}" == 1 || "${RUNNER_HAS_HW_MESA:-0}" == 1 ) ]]; then
    export VK_LOADER_DRIVERS_DISABLE="${VK_LOADER_DRIVERS_DISABLE:-*lvp_icd*}"
fi
case "${RUNNER_GPU:-auto}" in
    cpu)
        # force software rendering: hide every hardware Vulkan driver
        unset VK_ADD_DRIVER_FILES
        export VK_DRIVER_FILES=/usr/share/vulkan/icd.d/lvp_icd.json
        export LIBGL_ALWAYS_SOFTWARE=1 __GLX_VENDOR_LIBRARY_NAME=mesa
        ;;
    nvidia)
        export VK_DRIVER_FILES="${RUNNER_NVIDIA_ICD:-}"
        unset VK_ADD_DRIVER_FILES
        ;;
    mesa)
        unset VK_ADD_DRIVER_FILES
        export __GLX_VENDOR_LIBRARY_NAME=mesa
        ;;
esac
export MESA_SHADER_CACHE_DIR="$R/cache/mesa"
export DXVK_STATE_CACHE_PATH="$R/cache/dxvk"
export VKD3D_SHADER_CACHE_PATH="$R/cache/vkd3d"

# ---------------------------------------------------------------- Proton (no Steam)
export STEAM_COMPAT_DATA_PATH="$R/prefix"
export STEAM_COMPAT_CLIENT_INSTALL_PATH="$R/data/steam"
export STEAM_COMPAT_INSTALL_PATH="${RUNNER_EXE_DIR:-$R/data}"
export UMU_ID="${RUNNER_GAMEID:-umu-0}"
export STORE="${RUNNER_STORE:-none}"
export WINEPREFIX="$R/prefix/pfx"
# New WoW64: 32-bit Windows programs run through the 64-bit Unix side, so the
# runtime needs no i386 Linux libraries at all.
export PROTON_USE_WOW64="${PROTON_USE_WOW64:-1}"
# never create .desktop files / menu entries on the host
export WINEDLLOVERRIDES="winemenubuilder.exe=d${WINEDLLOVERRIDES:+;$WINEDLLOVERRIDES}"
if [[ "${RUNNER_DEBUG:-0}" == 1 ]]; then
    # (not PROTON_LOG: it would divert all output into a separate file; this
    # way everything lands in the per-run log and on the terminal)
    export WINEDEBUG="${WINEDEBUG:-+timestamp,+pid,+tid,+seh,+loaddll,warn+module}"
    export DXVK_LOG_LEVEL="${DXVK_LOG_LEVEL:-info}" VKD3D_DEBUG="${VKD3D_DEBUG:-warn}"
else
    export WINEDEBUG="${WINEDEBUG:-fixme-all}"
    export DXVK_LOG_LEVEL="${DXVK_LOG_LEVEL:-warn}" VKD3D_DEBUG="${VKD3D_DEBUG:-none}"
fi
export DXVK_LOG_PATH="${DXVK_LOG_PATH:-none}"

wine_tools_env() {
    export WINE="$BACKEND_DIR/files/bin/wine"
    export WINESERVER="$BACKEND_DIR/files/bin/wineserver"
    export LD_LIBRARY_PATH="$BACKEND_DIR/files/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
}

mode="${1:-}"; shift || true
case "$mode" in
    exe)
        target="$1"; shift
        if [[ "${RUNNER_LAUNCHER:-direct}" == umu ]]; then
            # Proton's umu.exe wrapper (Steam-like game launch; console output
            # of the program is not forwarded)
            exec python3 "$PROTON" run "$target" "$@"
        fi
        # Direct launch: give Proton a Windows path (Z: is the sandbox root) so
        # it runs "wine Z:\...\app.exe" itself; stdout/stderr and the exit
        # status of the program are preserved.
        exec python3 "$PROTON" run "Z:${target//\//\\}" "$@"
        ;;
    file)
        target="$1"; shift
        exec python3 "$PROTON" run start /wait /unix "$target" "$@"
        ;;
    cmd)
        # with UMU_ID set and a non-path argument Proton runs "wine NAME ARGS"
        exec python3 "$PROTON" run "$@"
        ;;
    init)
        # any Proton verb creates/upgrades the prefix; wineboot just finishes it
        python3 "$PROTON" run wineboot -u
        rc=$?
        wine_tools_env; "$WINESERVER" -w
        exit $rc
        ;;
    winetricks)
        # Proton's bundled winetricks, run with Proton's environment (handled
        # by protonfixes when EXE ends in "winetricks").
        wt="$BACKEND_DIR/protonfixes/winetricks"
        export EXE="$wt" PROTON_VERB=waitforexitandrun
        export WINETRICKS_LATEST_VERSION_CHECK=disabled WINETRICKS_SUPER_QUIET=1
        export W_CACHE="$R/cache/winetricks" WINETRICKS_CACHE="$R/cache/winetricks"
        mkdir -p "$R/cache/winetricks"
        exec python3 "$PROTON" waitforexitandrun "$wt" "$@"
        ;;
    kill)
        wine_tools_env
        exec "$WINESERVER" -k
        ;;
    shell)
        wine_tools_env
        if (( $# )); then exec bash -c "$*"; else exec bash -i; fi
        ;;
    info)
        echo "== runtime"
        . /etc/os-release 2>/dev/null && echo "rootfs:   $PRETTY_NAME"
        echo "backend:  $(cat "$BACKEND_DIR/version" 2>/dev/null || echo missing)"
        echo "python:   $(python3 --version 2>&1)"
        echo "== vulkan devices"
        if command -v vulkaninfo >/dev/null; then
            vulkaninfo --summary 2>/dev/null | sed -n '/^Devices:/,$p' | grep -E 'GPU[0-9]|deviceName|deviceType|driverName|apiVersion' \
                || echo "vulkaninfo failed: no Vulkan driver usable"
        else
            echo "vulkaninfo not available in rootfs"
        fi
        echo "== opengl"
        if command -v glxinfo >/dev/null && [[ -n "${DISPLAY:-}" ]]; then
            glxinfo -B 2>/dev/null | grep -E 'OpenGL renderer|OpenGL core profile version' || echo "glxinfo failed"
        fi
        echo "== prefix"
        if [[ -f "$R/prefix/version" ]]; then echo "prefix:   $(cat "$R/prefix/version")"; else echo "prefix:   not initialized"; fi
        ;;
    *)
        echo "runner-entry: unknown mode '$mode'" >&2
        exit 125
        ;;
esac
