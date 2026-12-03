#!/usr/bin/env bash
# Write runtime/manifest.json describing exactly what is bundled.
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

R="$RUNNER_ROOT"
W="$R/runtime/wine"
ROOTFS="$R/runtime/rootfs"

pkgver() { awk -F'\t' -v p="$1" '$1==p{print $2}' "$ROOTFS/etc/runner-packages.tsv" 2>/dev/null; }
json() { python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1"; }

wine_version="$("$R/wine" --runner-shell '"$WINE" --version' 2>/dev/null | tail -1)"
dxvk_version="$(grep -aoE 'v[0-9]+\.[0-9]+(\.[0-9]+)?(-[0-9]+-g[0-9a-f]+)?' "$W/files/lib/wine/dxvk/x86_64-windows/d3d11.dll" 2>/dev/null | sort -u | tail -1)"
vkd3d_version="$(grep -aoE '[0-9]+\.[0-9]+(\.[0-9]+)?-[0-9]+-g[0-9a-f]+' "$W/files/lib/wine/vkd3d-proton/x86_64-windows/d3d12core.dll" 2>/dev/null | head -1)"
mono_version="$(ls "$W/files/share/wine/mono" 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
gecko_version="$(ls "$W/files/share/wine/gecko" 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1)"
components="$(cat "$R/prefix/pfx/winetricks.log" 2>/dev/null | grep -E '^(vcrun|dotnet|corefonts)' | sort -u)"

{
cat <<EOF
{
  "name": "windows-runner",
  "generated": $(json "$(date -Is)"),
  "architecture": "x86_64",
  "rootfs": {
    "distribution": "Debian $DEBIAN_SUITE",
    "packages": $(wc -l < "$ROOTFS/etc/runner-packages.tsv"),
    "package_list": "runtime/rootfs/etc/runner-packages.tsv",
    "mesa": $(json "$(pkgver mesa-vulkan-drivers)"),
    "vulkan_loader": $(json "$(pkgver libvulkan1)"),
    "python": $(json "$(pkgver python3)"),
    "glibc": $(json "$(pkgver libc6)")
  },
  "backend": {
    "name": "GE-Proton",
    "version": $(json "$PROTON_GE_VERSION"),
    "source": $(json "$PROTON_GE_URL"),
    "sha512": $(json "$PROTON_GE_SHA512"),
    "wine": $(json "$wine_version"),
    "wow64": "new (WINEARCH=wow64, no 32-bit Linux libraries)",
    "dxvk": $(json "$dxvk_version"),
    "vkd3d_proton": $(json "$vkd3d_version"),
    "wine_mono": $(json "$mono_version"),
    "wine_gecko": $(json "$gecko_version"),
    "local_patches": ["protonfixes/winetricks: keep WINEARCH=wow64"]
  },
  "prefix": {
    "path": "prefix/",
    "proton_prefix_version": $(json "$(cat "$R/prefix/version" 2>/dev/null)"),
    "windows_components": [$(printf '%s\n' "$components" | grep . | sed 's/.*/"&"/' | paste -sd, | sed 's/,/, /g')]
  },
  "host_requirements": [
    "Linux x86_64 kernel with unprivileged user namespaces",
    "bubblewrap (bwrap)",
    "X11 or Wayland session (XWayland for X11 programs)",
    "PipeWire (pulse) or PulseAudio for sound",
    "GPU: NVIDIA proprietary driver (host userspace is passed through), or any Mesa-supported AMD/Intel GPU (bundled Mesa), or none (CPU rendering)"
  ]
}
EOF
} > "$R/runtime/manifest.json.new"
python3 -I -m json.tool "$R/runtime/manifest.json.new" >/dev/null || die "generated manifest is not valid JSON"
mv -f "$R/runtime/manifest.json.new" "$R/runtime/manifest.json"
log_info "wrote runtime/manifest.json"
