# shellcheck shell=bash
# Host GPU detection and driver passthrough.
#
# Policy:
#  * Mesa (AMD / Intel / software lavapipe + llvmpipe) comes from the bundled
#    rootfs. Mesa's userspace talks to the kernel through stable DRM uAPI, so a
#    bundled copy works with any reasonably recent host kernel.
#  * NVIDIA's proprietary userspace must match the loaded kernel module exactly,
#    so it is the ONE thing taken from the host: the libraries are bind-mounted
#    individually into $C_HOSTGPU/lib and a Vulkan ICD JSON pointing there is
#    generated. Nothing else from the host's /usr is visible in the sandbox.
#  * With no usable GPU, Mesa's lavapipe (Vulkan) and llvmpipe (OpenGL) render
#    on the CPU.
#
# Outputs (globals):
#   GPU_BWRAP_ARGS   extra bwrap arguments (device nodes, library binds)
#   GPU_ENV          array of KEY=VALUE for the sandbox environment
#   GPU_SUMMARY      human-readable one-liner
#   GPU_HAS_NVIDIA / GPU_HAS_DRI  0|1

GPU_BWRAP_ARGS=()
GPU_ENV=()
GPU_SUMMARY=""
GPU_HAS_NVIDIA=0
GPU_HAS_DRI=0
GPU_HAS_HW_MESA=0
GPU_NVIDIA_VERSION=""

# Library name patterns that make up the NVIDIA GL/Vulkan/NGX userspace.
_NV_LIB_PATTERNS=(
    'libGLX_nvidia.so.*' 'libEGL_nvidia.so.*' 'libGLESv1_CM_nvidia.so.*' 'libGLESv2_nvidia.so.*'
    'libnvidia-*.so.*' 'libcuda.so.*' 'libcudadebugger.so.*' 'libnvcuvid.so.*' 'libnvoptix.so.*'
)

# Directories in which host NVIDIA libraries may live (first match wins).
_nv_host_libdirs() {
    local d
    for d in /usr/lib/x86_64-linux-gnu /usr/lib64 /usr/lib /usr/lib/x86_64-linux-gnu/nvidia/current \
             /usr/lib/nvidia /run/host/usr/lib/x86_64-linux-gnu; do
        [[ -d "$d" ]] && printf '%s\n' "$d"
    done
}

_nv_is_64bit_elf() {
    # ELF class byte (offset 4): 2 = 64-bit
    [[ "$(od -An -t u1 -j 4 -N 1 "$1" 2>/dev/null | tr -d ' ')" == 2 ]]
}

gpu_detect() {
    # Generated files are staged in a fresh directory and then published as
    # <statedir>/.gpu-<content hash>. They are never deleted while a program
    # may still use them (detached child processes outlive the launcher).
    local statedir="$1"
    local tmpdir; tmpdir="$(mktemp -d "$statedir/.gpu-staging.XXXXXX")" || return 1
    local d f base

    # ---------------- DRM render nodes (Mesa, also needed by NVIDIA for some paths)
    if [[ -d /dev/dri ]]; then
        GPU_HAS_DRI=1
        GPU_BWRAP_ARGS+=(--dev-bind /dev/dri /dev/dri)
    fi

    # ---------------- NVIDIA proprietary driver
    if [[ -e /dev/nvidiactl && -r /proc/driver/nvidia/version ]]; then
        GPU_NVIDIA_VERSION="$(head -1 /proc/driver/nvidia/version | grep -oE '[[:space:]][0-9]{3,}\.[0-9]+(\.[0-9]+)?[[:space:]]' | head -1 | tr -d '[:space:]')"
        local -A seen=()
        local libdir pat found=0
        mapfile -t _libdirs < <(_nv_host_libdirs)
        for pat in "${_NV_LIB_PATTERNS[@]}"; do
            for libdir in "${_libdirs[@]}"; do
                for f in "$libdir"/$pat; do
                    [[ -e "$f" && ! -d "$f" ]] || continue
                    base="${f##*/}"
                    [[ -n "${seen[$base]:-}" ]] && continue
                    [[ "$base" == libnvidia-container* ]] && continue
                    _nv_is_64bit_elf "$(readlink -f -- "$f")" || continue
                    # leftovers of other driver versions must not be mixed in
                    if [[ "$(readlink -f -- "$f")" =~ \.so\.([0-9]{3,}\.[0-9]+(\.[0-9]+)?)$ ]] &&
                       [[ -n "$GPU_NVIDIA_VERSION" && "${BASH_REMATCH[1]}" != "$GPU_NVIDIA_VERSION" ]]; then
                        continue
                    fi
                    seen[$base]=1
                    GPU_BWRAP_ARGS+=(--ro-bind "$f" "$C_HOSTGPU/lib/$base")
                    found=1
                done
            done
        done

        local glx; glx="$(ls "${_libdirs[@]/%//libGLX_nvidia.so.0}" 2>/dev/null | head -1)"
        if (( found )) && [[ -n "$glx" ]]; then
            local libver
            libver="$(readlink -f -- "$glx")"; libver="${libver##*.so.}"
            if [[ -n "$GPU_NVIDIA_VERSION" && "$libver" != "$GPU_NVIDIA_VERSION" ]]; then
                log_warn "NVIDIA kernel module is $GPU_NVIDIA_VERSION but host libraries are $libver."
                log_warn "The driver was updated without a reboot; NVIDIA GPU will not work until you reboot."
            fi
            GPU_HAS_NVIDIA=1
            for f in /dev/nvidia*; do
                [[ -e "$f" ]] && GPU_BWRAP_ARGS+=(--dev-bind "$f" "$f")
            done

            # Vulkan ICD + implicit layers, rewritten to the in-sandbox path.
            mkdir -p "$tmpdir/icd.d" "$tmpdir/implicit_layer.d" "$tmpdir/egl_vendor.d"
            cat > "$tmpdir/icd.d/nvidia_icd.json" <<EOF
{
    "file_format_version" : "1.0.1",
    "ICD": {
        "library_path": "$C_HOSTGPU/lib/libGLX_nvidia.so.0",
        "api_version" : "1.4.0"
    }
}
EOF
            local api
            for f in /usr/share/vulkan/icd.d/nvidia_icd*.json /etc/vulkan/icd.d/nvidia_icd*.json; do
                [[ -f "$f" ]] || continue
                api="$(sed -n 's/.*"api_version"[^"]*"\([0-9.]*\)".*/\1/p' "$f" | head -1)"
                [[ -n "$api" ]] && sed -i "s/\"1\\.4\\.0\"/\"$api\"/" "$tmpdir/icd.d/nvidia_icd.json"
                break
            done
            for f in /usr/share/vulkan/implicit_layer.d/nvidia_layers.json /etc/vulkan/implicit_layer.d/nvidia_layers.json; do
                [[ -f "$f" ]] || continue
                # point every layer's library_path at the bind-mounted copy
                sed -E "s#(\"library_path\"[[:space:]]*:[[:space:]]*\")([^\"]*/)?([^\"/]+)\"#\\1$C_HOSTGPU/lib/\\3\"#" "$f" \
                    > "$tmpdir/implicit_layer.d/nvidia_layers.json"
                break
            done
            cat > "$tmpdir/egl_vendor.d/10_nvidia.json" <<EOF
{
    "file_format_version" : "1.0.0",
    "ICD" : { "library_path" : "$C_HOSTGPU/lib/libEGL_nvidia.so.0" }
}
EOF
            # Data files some NVIDIA features look for (ray tracing / app profiles).
            # (/usr is read-only, so a tmpfs is mounted over the empty directory first)
            GPU_BWRAP_ARGS+=(--tmpfs /usr/share/nvidia)
            for f in /usr/share/nvidia/nvoptix.bin /usr/share/nvidia/nvidia-application-profiles-*-rc; do
                [[ -f "$f" ]] && GPU_BWRAP_ARGS+=(--ro-bind "$f" "/usr/share/nvidia/${f##*/}")
            done
            # DLSS: NVIDIA ships nvngx.dll for Wine with the driver.
            for d in /usr/lib/x86_64-linux-gnu/nvidia/wine /usr/lib64/nvidia/wine /usr/lib/nvidia/wine; do
                if [[ -f "$d/nvngx.dll" ]]; then
                    GPU_BWRAP_ARGS+=(--ro-bind "$d" "$C_HOSTGPU/wine")
                    break
                fi
            done
            local hash final
            hash="$(cd "$tmpdir" && find . -type f | sort | xargs cat | sha256sum | cut -c1-16)"
            final="$statedir/.gpu-$hash"
            if [[ -d "$final" ]]; then rm -rf -- "$tmpdir"
            else mv -T -- "$tmpdir" "$final" 2>/dev/null || rm -rf -- "$tmpdir"; fi
            GPU_BWRAP_ARGS+=(--ro-bind "$final" "$C_HOSTGPU/conf")
            GPU_ENV+=("RUNNER_NVIDIA_ICD=$C_HOSTGPU/conf/icd.d/nvidia_icd.json")
            GPU_ENV+=("RUNNER_NVIDIA_LAYERS=$C_HOSTGPU/conf/implicit_layer.d")
            GPU_ENV+=("RUNNER_NVIDIA_EGL=$C_HOSTGPU/conf/egl_vendor.d/10_nvidia.json")
            GPU_ENV+=("RUNNER_NVIDIA_LIBDIR=$C_HOSTGPU/lib")
        else
            log_warn "NVIDIA kernel driver is loaded but its userspace libraries were not found on the host."
        fi
    fi

    [[ -d "$tmpdir" ]] && rm -rf -- "$tmpdir"

    # ---------------- summary
    local parts=()
    (( GPU_HAS_NVIDIA )) && parts+=("NVIDIA ${GPU_NVIDIA_VERSION:-?} (host driver)")
    if (( GPU_HAS_DRI )); then
        local card drv
        for card in /sys/class/drm/renderD*/device/driver; do
            [[ -e "$card" ]] || continue
            drv="$(basename "$(readlink -f "$card")")"
            [[ "$drv" == nvidia ]] && continue
            parts+=("$drv (bundled Mesa)")
            GPU_HAS_HW_MESA=1
        done
    fi
    if (( GPU_HAS_NVIDIA || GPU_HAS_HW_MESA )); then
        parts+=("CPU fallback hidden")
    else
        parts+=("CPU rendering (lavapipe/llvmpipe)")
    fi
    GPU_SUMMARY="$(IFS=';'; echo "${parts[*]}" | sed 's/;/, /g')"
    GPU_ENV+=("RUNNER_HAS_NVIDIA=$GPU_HAS_NVIDIA" "RUNNER_HAS_DRI=$GPU_HAS_DRI" "RUNNER_HAS_HW_MESA=$GPU_HAS_HW_MESA")
}
