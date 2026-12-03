#!/usr/bin/env bash
# Install the Windows compatibility backend into runtime/wine.
#
# Default backend: GE-Proton (Wine + DXVK + VKD3D-Proton + dxvk-nvapi + game
# fixes), downloaded from its GitHub release and verified with the SHA-512
# published alongside it. Nothing from a system Wine/Steam/Proton is used.
#
#   build/build-wine.sh [--force]
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

FORCE=0; [[ "${1:-}" == --force ]] && FORCE=1
DEST="$RUNNER_ROOT/runtime/wine"

require_cmds curl tar sha512sum bwrap
[[ -x "$RUNNER_ROOT/runtime/rootfs/usr/bin/python3" ]] || die "build the rootfs first: build/build-rootfs.sh"

if [[ -f "$DEST/proton" && -d "$DEST/files/share/default_pfx" ]] && stamp_ok wine "$PROTON_GE_VERSION" && (( ! FORCE )); then
    log_info "$PROTON_GE_VERSION already installed in runtime/wine (use --force to reinstall)"
    exit 0
fi

archive="${PROTON_GE_VERSION}-x86_64.tar.gz"
download "$PROTON_GE_URL" "$archive" sha512 "$PROTON_GE_SHA512"

log_info "unpacking $PROTON_GE_VERSION"
rm -rf "$DEST.new"
mkdir -p "$DEST.new"
tar -xzf "$DOWNLOADS/$archive" -C "$DEST.new" --strip-components=1 --no-same-owner
[[ -f "$DEST.new/proton" && -x "$DEST.new/files/bin/wine" ]] || die "unexpected archive layout in $archive"

# Proton creates its template prefix (files/share/default_pfx) inside its own
# directory on first use. At runtime that directory is read-only, so do it now,
# inside the bundled rootfs.
if [[ -f "$DEST.new/files/share/default_pfx/system.reg" ]]; then
    log_info "archive ships a template prefix (default_pfx)"
else
log_info "creating Proton's template prefix (default_pfx)"
rootfs="$RUNNER_ROOT/runtime/rootfs"
bwrap --die-with-parent \
    --ro-bind "$rootfs/usr" /usr --ro-bind "$rootfs/etc" /etc --ro-bind "$rootfs/var" /var \
    --symlink usr/bin /bin --symlink usr/sbin /sbin --symlink usr/lib /lib --symlink usr/lib64 /lib64 \
    --proc /proc --dev /dev --tmpfs /tmp --tmpfs /run \
    --bind "$DEST.new" /run/runner/runtime/wine \
    --clearenv --setenv PATH /usr/bin:/bin --setenv HOME /tmp --setenv LANG C.UTF-8 \
    --setenv WINEPREFIX /run/runner/runtime/wine/files/share/default_pfx \
    --setenv WINEDEBUG -all --setenv WINEDLLOVERRIDES "winemenubuilder.exe=d;mscoree=d;mshtml=d" \
    --setenv LD_LIBRARY_PATH /run/runner/runtime/wine/files/lib/x86_64-linux-gnu \
    --chdir /tmp -- /bin/bash -c '
        set -e
        W=/run/runner/runtime/wine/files/bin
        "$W/wine" wineboot -i
        "$W/wineserver" -w' \
    || die "creating default_pfx failed"
fi
[[ -f "$DEST.new/files/share/default_pfx/system.reg" ]] || die "default_pfx was not created"
# The template must not contain host-specific symlinks.
find "$DEST.new/files/share/default_pfx/dosdevices" -maxdepth 1 -type l ! -name 'c:' ! -name 'z:' -delete 2>/dev/null || true

# Local patch: Proton's bundled winetricks unsets WINEARCH after preparing the
# prefix, which switches Wine back to "old" WoW64 (needs 32-bit Linux
# libraries that this runtime deliberately does not ship). Keep WINEARCH=wow64.
wt="$DEST.new/protonfixes/winetricks"
if [[ -f "$wt" ]]; then
    n="$(grep -c '^    unset WINEARCH$' "$wt" || true)"
    if [[ "$n" == 1 ]]; then
        sed -i 's/^    unset WINEARCH$/    : # windows-runner: keep WINEARCH (new WoW64)/' "$wt"
        log_info "patched winetricks to keep WINEARCH=wow64"
    else
        log_warn "winetricks patch not applied (pattern found $n times); 32-bit installers may fail"
    fi
fi

rm -rf "$DEST"
mv "$DEST.new" "$DEST"
stamp_set wine "$PROTON_GE_VERSION"
log_info "installed $(cat "$DEST/version") into runtime/wine ($(du -sh "$DEST" | cut -f1))"
