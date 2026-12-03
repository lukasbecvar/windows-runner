#!/usr/bin/env bash
# Build the Windows test programs in tests/src -> tests/bin.
#
# The MinGW cross compiler lives in a separate throw-away Debian rootfs
# (build/toolchain); it is never part of the runtime and nothing is installed
# on the host.
#
#   build/build-tests.sh
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

TC="$RUNNER_ROOT/build/toolchain"
require_cmds mmdebstrap newuidmap tar bwrap

if [[ ! -x "$TC/usr/bin/x86_64-w64-mingw32-gcc" || ! -x "$TC/usr/bin/i686-w64-mingw32-gcc" ]]; then
    log_info "creating MinGW toolchain rootfs in build/toolchain"
    mkdir -p "$RUNNER_ROOT/build/work"
    mmdebstrap --mode=unshare --variant=apt --format=tar \
        --keyring=/usr/share/keyrings/debian-archive-keyring.gpg \
        --include=gcc-mingw-w64-x86-64-win32,gcc-mingw-w64-i686-win32,mingw-w64-x86-64-dev,mingw-w64-i686-dev \
        --dpkgopt='path-exclude=/usr/share/doc/*' --dpkgopt='path-exclude=/usr/share/man/*' \
        "$DEBIAN_SUITE" "$RUNNER_ROOT/build/work/toolchain.tar" "deb $DEBIAN_MIRROR $DEBIAN_SUITE main"
    rm -rf "$TC"; mkdir -p "$TC"
    tar -xf "$RUNNER_ROOT/build/work/toolchain.tar" -C "$TC" --no-same-owner --exclude='./dev/*' 2>/dev/null || true
    chmod -R u+rwX "$TC"
    rm -f "$RUNNER_ROOT/build/work/toolchain.tar"
fi

mkdir -p "$RUNNER_ROOT/tests/bin"
bwrap --die-with-parent \
    --ro-bind "$TC/usr" /usr --ro-bind "$TC/etc" /etc \
    --symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64 \
    --proc /proc --dev /dev --tmpfs /tmp \
    --ro-bind "$RUNNER_ROOT/tests/src" /src --bind "$RUNNER_ROOT/tests/bin" /out \
    --clearenv --setenv PATH /usr/bin --chdir /src -- /bin/sh -ec '
        CC=x86_64-w64-mingw32-gcc
        $CC -O2 -municode -o /out/argv.exe argv.c
        $CC -O2 -o /out/d3dprobe.exe d3dprobe.c -ld3d9 -ldxgi -ld3d11 -ld3d12 -ldxguid
        i686-w64-mingw32-gcc -O2 -municode -o /out/argv32.exe argv.c
        x86_64-w64-mingw32-strip /out/argv.exe /out/d3dprobe.exe
        i686-w64-mingw32-strip /out/argv32.exe'
log_info "built: $(cd "$RUNNER_ROOT/tests/bin" && echo *.exe)"
