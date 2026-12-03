#!/usr/bin/env bash
# Full build: rootfs -> backend -> prefix -> Windows components -> manifest
# -> tests. Every step is idempotent; re-running only redoes what is missing.
#
#   build/package.sh [--with-dotnet48] [--no-components] [--no-tests]
#
# This builds the runner in THIS directory (for development/use here).
# For an installable archive use build/release.sh.
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

COMPONENTS=1 TESTS=1 COMP_ARGS=()
while (( $# )); do
    case "$1" in
        --with-dotnet48) COMP_ARGS+=(--with-dotnet48) ;;
        --no-components) COMPONENTS=0 ;;
        --no-tests) TESTS=0 ;;
        *) die "unknown option $1" ;;
    esac
    shift
done

B="$RUNNER_ROOT/build"

log_info "== 1/7 host build dependencies"
require_cmds mmdebstrap newuidmap newgidmap bwrap curl tar zstd sha512sum
[[ -f /usr/share/keyrings/debian-archive-keyring.gpg ]] || die "install debian-archive-keyring"

log_info "== 2/7 root filesystem"
"$B/build-rootfs.sh"

log_info "== 3/7 backend ($PROTON_GE_VERSION: Wine, DXVK, VKD3D-Proton)"
"$B/build-wine.sh"

# Spec layout: runtime/dxvk and runtime/vkd3d-proton point at the copies
# integrated in the backend (relative links, so relocation keeps working).
ln -sfn wine/files/lib/wine/dxvk "$RUNNER_ROOT/runtime/dxvk.tmp" && mv -Tf "$RUNNER_ROOT/runtime/dxvk.tmp" "$RUNNER_ROOT/runtime/dxvk" 2>/dev/null ||
    { rm -rf "$RUNNER_ROOT/runtime/dxvk"; ln -s wine/files/lib/wine/dxvk "$RUNNER_ROOT/runtime/dxvk"; }
ln -sfn wine/files/lib/wine/vkd3d-proton "$RUNNER_ROOT/runtime/vkd3d-proton.tmp" && mv -Tf "$RUNNER_ROOT/runtime/vkd3d-proton.tmp" "$RUNNER_ROOT/runtime/vkd3d-proton" 2>/dev/null ||
    { rm -rf "$RUNNER_ROOT/runtime/vkd3d-proton"; ln -s wine/files/lib/wine/vkd3d-proton "$RUNNER_ROOT/runtime/vkd3d-proton"; }

log_info "== 4/7 default prefix"
"$RUNNER_ROOT/wine" --runner-init >/dev/null 2>&1 || die "prefix initialization failed (see logs/)"

if (( COMPONENTS )); then
    log_info "== 5/7 Windows components"
    "$B/install-components.sh" "${COMP_ARGS[@]}" ||
        die "some Windows components could not be installed; run the same command again to retry the missing ones"
else
    log_info "== 5/7 Windows components (skipped)"
fi

log_info "== 6/7 manifest"
"$B/write-manifest.sh"

if (( TESTS )); then
    log_info "== 7/7 tests"
    [[ -f "$RUNNER_ROOT/tests/bin/argv.exe" ]] || "$B/build-tests.sh" || log_warn "could not build test programs"
    "$RUNNER_ROOT/tests/run-tests.sh" || die "tests failed"
else
    log_info "== 7/7 tests (skipped)"
fi

log_info "done. Try: $RUNNER_ROOT/wine --runner-info"
