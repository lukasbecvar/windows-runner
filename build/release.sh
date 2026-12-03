#!/usr/bin/env bash
# Build a clean, installable release archive of the runner:
#
#   build/release/windows-runner-<version>-x86_64.tar.zst  (+ .sha256)
#
# The archive is assembled in a separate staging directory with a FRESH
# prefix, so nothing from this working copy (your programs' settings, saves,
# logs, shader caches, test leftovers) ends up in it. Contents:
#   wine, install.sh, README.MD, LICENSE, config/, scripts/, build/ (scripts only),
#   tests/ (incl. compiled test programs), runtime/ (rootfs + GE-Proton),
#   prefix/ with VC++ 2008-2022 (x64+x86), core fonts, .NET 4.8, Windows 10,
#   empty logs/ tmp/ cache/ data/.
#
#   build/release.sh [--no-dotnet48] [--no-tests] [--keep-stage]
#
# NOTE: the archive contains Microsoft components (VC++ runtimes, .NET,
# core fonts) inside prefix/. Use it on your own machines; do not publish it.
# See README.MD "Licensing".
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

DOTNET=1 TESTS=1 KEEP=0
while (( $# )); do
    case "$1" in
        --no-dotnet48) DOTNET=0 ;;
        --no-tests) TESTS=0 ;;
        --keep-stage) KEEP=1 ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) die "unknown option $1" ;;
    esac
    shift
done

NAME="windows-runner-${RUNNER_VERSION}-x86_64"
OUT="$RUNNER_ROOT/build/release"
STAGE_PARENT="$OUT/stage"
STAGE="$STAGE_PARENT/windows-runner"
WT_CACHE="$RUNNER_ROOT/build/downloads/winetricks"

require_cmds tar zstd sha256sum bwrap

# ------------------------------------------------------------------ 1. runtime
log_info "== 1/7 runtime (rootfs + backend)"
"$RUNNER_ROOT/build/build-rootfs.sh"
"$RUNNER_ROOT/build/build-wine.sh"
if [[ ! -f "$RUNNER_ROOT/tests/bin/argv.exe" ]]; then
    "$RUNNER_ROOT/build/build-tests.sh" || log_warn "test programs could not be built"
fi

# ------------------------------------------------------------------ 2. stage
log_info "== 2/7 staging in build/release/stage"
if [[ -d "$STAGE" && -x "$STAGE/wine" ]]; then
    "$STAGE/wine" --runner-kill >/dev/null 2>&1 || true
fi
rm -rf -- "$STAGE_PARENT"
mkdir -p "$STAGE"/{build,logs,tmp,cache,data,prefix}
cp -a --reflink=auto "$RUNNER_ROOT/wine" "$RUNNER_ROOT/install.sh" "$RUNNER_ROOT/README.MD" \
      "$RUNNER_ROOT/config" "$RUNNER_ROOT/scripts" "$RUNNER_ROOT/runtime" "$RUNNER_ROOT/tests" \
      "$RUNNER_ROOT/.gitignore" "$STAGE/"
cp -a --reflink=auto "$RUNNER_ROOT"/build/*.sh "$STAGE/build/"
[[ -f "$RUNNER_ROOT/LICENSE" ]] && cp -a "$RUNNER_ROOT/LICENSE" "$STAGE/"
ln -sfn wine/files/lib/wine/dxvk "$STAGE/runtime/dxvk"
ln -sfn wine/files/lib/wine/vkd3d-proton "$STAGE/runtime/vkd3d-proton"
rm -f "$STAGE/runtime/manifest.json"
# reuse already downloaded installers
mkdir -p "$WT_CACHE" "$STAGE/cache/winetricks"
cp -a --reflink=auto "$WT_CACHE/." "$STAGE/cache/winetricks/" 2>/dev/null || true

# ------------------------------------------------------------------ 3. prefix
log_info "== 3/7 fresh prefix"
"$STAGE/wine" --runner-init >/dev/null 2>&1 || die "prefix initialization failed (see $STAGE/logs)"

log_info "== 4/7 Windows components"
comp_args=()
(( DOTNET )) && comp_args+=($WINDOWS_COMPONENTS $RELEASE_EXTRA_COMPONENTS)
"$STAGE/build/install-components.sh" "${comp_args[@]}" || die "component installation failed (see $STAGE/logs)"
# keep newly downloaded installers for the next release build
cp -a --reflink=auto -n "$STAGE/cache/winetricks/." "$WT_CACHE/" 2>/dev/null || true

# ------------------------------------------------------------------ 5. verify
if (( TESTS )); then
    log_info "== 5/7 tests on the staged runner"
    "$STAGE/tests/run-tests.sh" --quick || die "tests failed on the staged runner"
else
    log_info "== 5/7 tests (skipped)"
fi
"$STAGE/build/write-manifest.sh"
"$STAGE/wine" --runner-kill >/dev/null 2>&1 || true
sleep 2

# ------------------------------------------------------------------ 6. clean
log_info "== 6/7 cleaning the stage"
shm_dir="/dev/shm/windows-runner-$(id -u)-$(printf '%s' "$STAGE" | sha256sum | cut -c1-12)"
rm -rf -- "$STAGE"/logs/* "$STAGE"/cache/* "$STAGE"/data/* "$shm_dir"
rm -rf -- "$STAGE"/tmp/* "$STAGE"/tmp/.[!.]*
pfx="$STAGE/prefix/pfx"
rm -rf -- "$pfx/drive_c/users/steamuser/AppData/Local/Temp/"* \
          "$pfx/drive_c/users/steamuser/Temp/"* \
          "$pfx/drive_c/windows/temp/"* \
          "$pfx/drive_c/windows/Installer/"*.tmp 2>/dev/null
find "$pfx" -name '*.log' -path '*/windows/*' -newer "$STAGE/wine" -size +0 -delete 2>/dev/null || true
for d in logs tmp cache data; do : > "$STAGE/$d/.keep"; done

# ------------------------------------------------------------------ 7. archive
log_info "== 7/7 writing archive"
mkdir -p "$OUT"
rm -f "$OUT/$NAME.tar.zst" "$OUT/$NAME.tar.zst.sha256"
tar -C "$STAGE_PARENT" --sort=name --owner=0 --group=0 --numeric-owner \
    -I 'zstd -T0 -12' -cf "$OUT/$NAME.tar.zst" windows-runner
(cd "$OUT" && sha256sum "$NAME.tar.zst" > "$NAME.tar.zst.sha256")
(( KEEP )) || rm -rf -- "$STAGE_PARENT"

log_info "release: $OUT/$NAME.tar.zst ($(du -h "$OUT/$NAME.tar.zst" | cut -f1))"
log_info "install on a machine:"
log_info "  tar -xf $NAME.tar.zst -C ~/Apps && ~/Apps/windows-runner/install.sh"
