#!/usr/bin/env bash
# Build the bundled Debian userspace in runtime/rootfs (no root required).
#
# Uses mmdebstrap in "unshare" mode: packages are downloaded from the Debian
# mirror and verified by apt against debian-archive-keyring. The result is
# written as a tarball and unpacked owned by the building user, so the runtime
# can later be copied/moved by a normal user.
#
#   build/build-rootfs.sh [--force]
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

FORCE=0; [[ "${1:-}" == --force ]] && FORCE=1
ROOTFS="$RUNNER_ROOT/runtime/rootfs"

require_cmds mmdebstrap newuidmap newgidmap tar bwrap
[[ -f /usr/share/keyrings/debian-archive-keyring.gpg ]] ||
    die "debian-archive-keyring is not installed (sudo apt install debian-archive-keyring)"

# Packages providing the shared libraries Proton/Wine load at runtime, the
# Mesa drivers (hardware + CPU fallback), fonts and tools Proton/protonfixes use.
PACKAGES=(
    # base / tools
    bash coreutils findutils grep sed gawk tar gzip xz-utils zstd bzip2 procps psmisc
    locales ca-certificates debian-archive-keyring python3 cabextract unzip p7zip-full curl wget
    # graphics: glvnd + Mesa (radeonsi/iris/llvmpipe, RADV/ANV/NVK/lavapipe)
    libvulkan1 mesa-vulkan-drivers libgl1-mesa-dri libglx-mesa0 libegl-mesa0 libgbm1
    libgl1 libglx0 libegl1 libgles2 libopengl0 libosmesa6
    libdrm2 libdrm-amdgpu1 libdrm-intel1 libva2 libva-drm2 libva-x11-2 libva-wayland2 mesa-va-drivers
    libvdpau1 vulkan-tools mesa-utils
    # X11 / Wayland
    libx11-6 libx11-xcb1 libxext6 libxrandr2 libxi6 libxcursor1 libxinerama1 libxcomposite1
    libxrender1 libxxf86vm1 libxfixes3 libxss1 libxtst6 libxkbcommon0 libxkbcommon-x11-0 libxkbregistry0
    libwayland-client0 libwayland-cursor0 libwayland-egl1 libdecor-0-0 x11-xserver-utils
    # audio
    libpulse0 libasound2t64 libasound2-plugins libpipewire-0.3-0t64
    # libraries Wine/Proton link against or dlopen
    libfreetype6 libfontconfig1 fontconfig libgnutls30t64 libkrb5-3 libgssapi-krb5-2
    libdbus-1-3 libudev1 libusb-1.0-0 libsdl2-2.0-0 libsdl3-0 libpcsclite1 libcups2t64
    libbrotli1 libnghttp2-14 libpsl5t64 libsqlite3-0 libblas3 liblapack3 libpcap0.8t64
    libv4l-0t64 libgstreamer1.0-0 libgstreamer-plugins-base1.0-0 libglib2.0-0t64
    libunwind8 libncurses6 libopenal1 libnuma1 libcap2 libxml2 libgomp1
    # fonts (free metric-compatible replacements for Arial/Times/Courier, wide Unicode coverage)
    fonts-liberation fonts-liberation2 fonts-dejavu-core fonts-noto-core fonts-noto-cjk
)

if [[ -x "$ROOTFS/usr/bin/bash" && $FORCE == 0 ]]; then
    log_info "rootfs already exists ($ROOTFS); use --force to rebuild"
    exit 0
fi

WORK="$RUNNER_ROOT/build/work"
mkdir -p "$WORK"
TARBALL="$WORK/rootfs.tar"
rm -f "$TARBALL"

SOURCES=(
    "deb $DEBIAN_MIRROR $DEBIAN_SUITE main"
    "deb $DEBIAN_MIRROR $DEBIAN_SUITE-updates main"
    "deb $DEBIAN_SECURITY_MIRROR $DEBIAN_SUITE-security main"
)
HOOKS=()
if [[ "$DEBIAN_USE_BACKPORTS_MESA" == 1 ]]; then
    SOURCES+=("deb $DEBIAN_MIRROR $DEBIAN_SUITE-backports main")
    # Prefer backports only for the graphics stack.
    HOOKS+=(--setup-hook='mkdir -p "$1/etc/apt/preferences.d"; printf "%s\n" \
"Package: src:mesa src:libdrm src:llvm-toolchain-* src:libglvnd src:vulkan-loader src:spirv-tools" \
"Pin: release n='"$DEBIAN_SUITE"'-backports" "Pin-Priority: 990" > "$1/etc/apt/preferences.d/graphics-backports"')
fi

log_info "building Debian $DEBIAN_SUITE rootfs with mmdebstrap (this downloads ~400 MB)"
mmdebstrap \
    --mode=unshare \
    --variant=minbase \
    --keyring=/usr/share/keyrings/debian-archive-keyring.gpg \
    --architectures=amd64 \
    --format=tar \
    --include="$(IFS=,; echo "${PACKAGES[*]}")" \
    --dpkgopt='path-exclude=/usr/share/man/*' \
    --dpkgopt='path-exclude=/usr/share/doc/*' \
    --dpkgopt='path-include=/usr/share/doc/*/copyright' \
    --dpkgopt='path-exclude=/usr/share/info/*' \
    --dpkgopt='path-exclude=/usr/share/locale/*' \
    --dpkgopt='path-include=/usr/share/locale/locale.alias' \
    "${HOOKS[@]}" \
    --customize-hook='chroot "$1" dpkg-query -W -f="\${Package}\t\${Version}\n" > "$1/etc/runner-packages.tsv"' \
    --customize-hook='chroot "$1" fc-cache -s -f >/dev/null 2>&1 || true' \
    --customize-hook="for l in $(echo $ROOTFS_LOCALES); do echo \"\$l.UTF-8 UTF-8\"; done > \"\$1/etc/locale.gen\"; chroot \"\$1\" locale-gen >/dev/null" \
    --customize-hook='rm -rf "$1"/var/cache/apt/* "$1"/var/lib/apt/lists/* "$1"/var/log/*' \
    "$DEBIAN_SUITE" "$TARBALL" \
    -- "${SOURCES[@]}"

log_info "unpacking rootfs"
rm -rf "$ROOTFS.new"
mkdir -p "$ROOTFS.new"
# --no-same-owner: everything becomes owned by the building user (no root needed
# later); device nodes are not needed (bwrap provides /dev).
tar -xf "$TARBALL" -C "$ROOTFS.new" --no-same-owner --no-same-permissions \
    --exclude='./dev/*' --delay-directory-restore 2>&1 | grep -v 'Cannot mknod' || true
chmod -R u+rwX "$ROOTFS.new"

# Bind-mount targets the launcher overlays at runtime must exist as plain files.
for f in etc/passwd etc/group etc/resolv.conf etc/hosts etc/localtime etc/machine-id; do
    rm -f "$ROOTFS.new/$f"
    : > "$ROOTFS.new/$f"
done
mkdir -p "$ROOTFS.new/usr/share/nvidia" "$ROOTFS.new/run" "$ROOTFS.new/tmp"
rm -rf "$ROOTFS"
mv "$ROOTFS.new" "$ROOTFS"
rm -f "$TARBALL"
stamp_set rootfs "$DEBIAN_SUITE $(date -I)"
log_info "rootfs ready: $(du -sh "$ROOTFS" | cut -f1) in runtime/rootfs"
