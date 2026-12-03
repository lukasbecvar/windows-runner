# shellcheck shell=bash
# Shared helpers for build scripts. Source after setting nothing: computes
# RUNNER_ROOT from this file's location.
set -euo pipefail

RUNNER_ROOT="$(dirname -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")")"
export RUNNER_ROOT
# shellcheck source=../scripts/lib/common.sh
. "$RUNNER_ROOT/scripts/lib/common.sh"

DOWNLOADS="$RUNNER_ROOT/build/downloads"
STAMPS="$RUNNER_ROOT/build/stamps"
mkdir -p "$DOWNLOADS" "$STAMPS"

# Pinned component versions live in one file so the build is reproducible.
# shellcheck source=versions.sh
. "$RUNNER_ROOT/build/versions.sh"

require_cmds() {
    local c missing=()
    for c in "$@"; do command -v "$c" >/dev/null 2>&1 || missing+=("$c"); done
    if (( ${#missing[@]} )); then
        log_error "missing build tools: ${missing[*]}"
        log_error "  Debian/Ubuntu: sudo apt install mmdebstrap uidmap debian-archive-keyring bubblewrap curl zstd xz-utils python3"
        exit 1
    fi
}

# download URL FILE [SHA256|SHA512 expected]
download() {
    local url="$1" out="$DOWNLOADS/$2" algo="${3:-}" sum="${4:-}"
    if [[ ! -f "$out" ]]; then
        log_info "downloading $url"
        curl -fL --retry 3 --proto '=https' -o "$out.part" "$url"
        mv -f "$out.part" "$out"
    fi
    if [[ -n "$sum" ]]; then
        local got
        got="$("${algo}sum" "$out" | cut -d' ' -f1)"
        if [[ "$got" != "$sum" ]]; then
            rm -f "$out"
            die "checksum mismatch for $2 (expected $sum, got $got) - file removed, re-run to download again"
        fi
        log_info "verified ${algo^^} of $2"
    fi
}

stamp_ok()  { [[ -f "$STAMPS/$1" && "$(cat "$STAMPS/$1")" == "$2" ]]; }
stamp_set() { printf '%s' "$2" > "$STAMPS/$1"; }

# Run a command inside the bundled rootfs (no host libraries), as the build user.
in_rootfs() {
    local rootfs="$RUNNER_ROOT/runtime/rootfs"
    bwrap --die-with-parent \
        --ro-bind "$rootfs/usr" /usr --ro-bind "$rootfs/etc" /etc --ro-bind "$rootfs/var" /var \
        --symlink usr/bin /bin --symlink usr/sbin /sbin --symlink usr/lib /lib --symlink usr/lib64 /lib64 \
        --proc /proc --dev /dev --tmpfs /tmp --tmpfs /run \
        --bind "$RUNNER_ROOT" /run/runner \
        --clearenv --setenv PATH /usr/bin:/bin --setenv HOME /tmp --setenv LANG C.UTF-8 \
        --chdir /run/runner -- "$@"
}
