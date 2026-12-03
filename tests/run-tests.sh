#!/usr/bin/env bash
# Automated tests for windows-runner.
#
#   tests/run-tests.sh [--quick]     (--quick skips relocation copy test)
#
# Test programs are real Windows PE executables taken from the prefix
# (cmd.exe, whoami.exe) and copied OUTSIDE the project into directories with
# spaces in their names, so no cross compiler is required.
set -uo pipefail

ROOT="$(dirname -- "$(dirname -- "$(readlink -f -- "$0")")")"
QUICK=0; [[ "${1:-}" == --quick ]] && QUICK=1
export NO_COLOR=1

PASS=0 FAIL=0 SKIP=0
RESULTS=()
ok()   { PASS=$((PASS+1)); RESULTS+=("PASS  $1"); echo "PASS  $1"; }
bad()  { FAIL=$((FAIL+1)); RESULTS+=("FAIL  $1${2:+  -- $2}"); echo "FAIL  $1${2:+  -- $2}"; }
skip() { SKIP=$((SKIP+1)); RESULTS+=("SKIP  $1${2:+  -- $2}"); echo "SKIP  $1${2:+  -- $2}"; }

# Scratch area outside the project, on the same filesystem as the project's
# parent (so relocation can be tested without crossing into /tmp, which the
# runtime maps specially).
SCRATCH="$(mktemp -d "$(dirname -- "$ROOT")/.wr-test.XXXXXX")" || { echo "cannot create scratch dir"; exit 1; }
trap 'rm -rf -- "$SCRATCH"' EXIT
APPDIR="$SCRATCH/My Apps/dir with spaces"
mkdir -p "$APPDIR"

W="$ROOT/wine"
run() { "$W" "$@" 2>"$SCRATCH/stderr"; }   # stdout to caller, stderr captured

# ------------------------------------------------------------------ prerequisites
if [[ ! -x "$ROOT/runtime/rootfs/usr/bin/bash" || ! -f "$ROOT/runtime/wine/proton" ]]; then
    echo "runtime not built; run build/package.sh first"; exit 1
fi

# 1. prefix initialization / persistence
if "$W" --runner-init >/dev/null 2>&1 && [[ -f "$ROOT/prefix/pfx/system.reg" ]]; then
    ok "prefix initialization"
else
    bad "prefix initialization"
fi
SYS32="$ROOT/prefix/pfx/drive_c/windows/system32"
# Proton links builtin programs into the prefix with in-sandbox paths, so take
# the real PE files from the backend.
PEDIR="$ROOT/runtime/wine/files/lib/wine/x86_64-windows"
cp "$PEDIR/cmd.exe" "$APPDIR/test cmd.exe" 2>/dev/null
cp "$PEDIR/whoami.exe" "$APPDIR/" 2>/dev/null
[[ -f "$APPDIR/test cmd.exe" ]] || { bad "copy test executables" "cmd.exe not found in $PEDIR"; }

# 2. absolute path with spaces + exit status
run "$APPDIR/test cmd.exe" /c exit 42 >/dev/null; rc=$?
[[ $rc == 42 ]] && ok "exit status propagated (42)" || bad "exit status propagated" "got $rc"
run "$APPDIR/test cmd.exe" /c exit 0 >/dev/null; rc=$?
[[ $rc == 0 ]] && ok "exit status 0" || bad "exit status 0" "got $rc"

# 3. arguments with spaces and special characters are preserved
out="$(run "$APPDIR/test cmd.exe" /c echo "hello  world" 'a&b' | tr -d '\r')"
if [[ "$out" == *'"hello  world"'* ]]; then ok "argument with spaces preserved"; else bad "argument with spaces preserved" "output: $out"; fi

# 4. relative path, run from a different working directory
out="$(cd "$APPDIR" && "$W" "./test cmd.exe" /c echo rel-ok 2>/dev/null | tr -d '\r')"
[[ "$out" == *rel-ok* ]] && ok "relative EXE path" || bad "relative EXE path" "output: $out"
out="$(cd "$SCRATCH/My Apps" && "$W" "dir with spaces/test cmd.exe" /c echo rel2-ok 2>/dev/null | tr -d '\r')"
[[ "$out" == *rel2-ok* ]] && ok "relative EXE path from parent directory" || bad "relative EXE path from parent directory" "output: $out"

# 5. caller's working directory preserved (cmd's CD prints the Windows path)
out="$(cd "$SCRATCH/My Apps" && "$W" "$APPDIR/test cmd.exe" /c cd 2>/dev/null | tr -d '\r')"
[[ "$out" == *'My Apps' ]] && ok "caller working directory preserved" || bad "caller working directory preserved" "output: $out"
out="$(cd / && "$W" --runner-workdir=exe "$APPDIR/test cmd.exe" /c cd 2>/dev/null | tr -d '\r')"
[[ "$out" == *'dir with spaces' ]] && ok "--runner-workdir=exe" || bad "--runner-workdir=exe" "output: $out"

# 6. launcher via symlink from elsewhere
ln -s "$W" "$SCRATCH/wine-link"
out="$("$SCRATCH/wine-link" "$APPDIR/test cmd.exe" /c echo link-ok 2>/dev/null | tr -d '\r')"
[[ "$out" == *link-ok* ]] && ok "launcher started through a symlink" || bad "launcher started through a symlink" "output: $out"

# 7. missing file -> clear error and 127
run "$SCRATCH/does-not-exist.exe" >/dev/null; rc=$?
if [[ $rc == 127 ]] && grep -q 'file not found' "$SCRATCH/stderr"; then ok "missing EXE reported (127)"; else bad "missing EXE reported" "rc=$rc"; fi

# 8. Wine isolation: the bundled Wine is used, never the host's
out="$("$W" --runner-shell 'command -v wine; ls /usr/lib/wine /opt/wine* 2>/dev/null | head -1; echo "$WINE"' 2>/dev/null)"
if [[ "$out" != */usr/bin/wine* && "$out" == */run/runner/runtime/wine/files/bin/wine* ]]; then
    ok "host Wine not visible in sandbox, bundled Wine used"
else
    bad "Wine isolation" "$out"
fi
# all libraries the Wine loader needs resolve inside the sandbox
missing="$("$W" --runner-shell 'for f in "$WINE" "$WINESERVER" /run/runner/runtime/wine/files/lib/wine/x86_64-unix/*.so; do ldd "$f" 2>/dev/null | grep "not found" | grep -vE "^\s*(ntdll|win32u)\.so"; done | sort -u' 2>/dev/null)"
[[ -z "$missing" ]] && ok "runtime dependency resolution (ldd)" || bad "runtime dependency resolution" "$(echo "$missing" | tr '\n' ' ')"
# no host /usr leaks into the sandbox
out="$("$W" --runner-shell '. /etc/os-release; echo "$ID"' 2>/dev/null)"
[[ "$out" == debian ]] && ok "sandbox uses bundled Debian userspace" || bad "sandbox userspace" "$out"

# 9. DXVK / VKD3D-Proton installed in the prefix
if grep -aqi dxvk "$SYS32/d3d11.dll" 2>/dev/null && grep -aqi vkd3d "$SYS32/d3d12.dll" 2>/dev/null; then
    ok "DXVK (d3d11) and VKD3D-Proton (d3d12) in prefix"
else
    bad "DXVK/VKD3D-Proton in prefix"
fi
for dll in d3d9 dxgi d3d12core; do
    grep -aqiE 'dxvk|vkd3d' "$SYS32/$dll.dll" 2>/dev/null || { bad "DXVK/VKD3D $dll.dll"; continue; }
    ok "DXVK/VKD3D $dll.dll"
done

# 9b. Windows components (build/install-components.sh)
if [[ -f "$ROOT/prefix/pfx/winetricks.log" ]]; then
    for v in vcrun2022 vcrun2013 vcrun2012 vcrun2010 vcrun2008 corefonts; do
        grep -qx "$v" "$ROOT/prefix/pfx/winetricks.log" && ok "component $v installed" || bad "component $v installed"
    done
    for d in system32/msvcp140.dll syswow64/msvcp140.dll system32/msvcr120.dll; do
        f="$ROOT/prefix/pfx/drive_c/windows/$d"
        if [[ -f "$f" && ! -L "$f" ]] && ! grep -aq 'Wine builtin DLL' "$f"; then ok "Microsoft $d present"; else bad "Microsoft $d present"; fi
    done
else
    skip "Windows components" "run build/install-components.sh"
fi

# 10. Vulkan availability (whatever the host offers) + CPU fallback
info="$("$W" --runner-info 2>&1)"
if echo "$info" | grep -q 'deviceName'; then
    ok "Vulkan available: $(echo "$info" | grep -m1 deviceName | sed 's/.*= //')"
else
    bad "Vulkan availability" "no device"
fi
if [[ -e /dev/nvidiactl || -n "$(ls /sys/class/drm/renderD*/device/driver 2>/dev/null)" ]] && echo "$info" | grep -q 'DISCRETE_GPU\|INTEGRATED_GPU'; then
    echo "$info" | grep -q llvmpipe && bad "lavapipe hidden when a GPU exists" "llvmpipe listed" || ok "lavapipe hidden when a GPU exists"
fi
info_cpu="$("$W" --runner-gpu=cpu --runner-info 2>&1)"
if echo "$info_cpu" | grep -q 'llvmpipe'; then ok "CPU fallback (lavapipe) available"; else bad "CPU fallback (lavapipe)"; fi
if [[ -e /dev/nvidiactl ]]; then
    echo "$info" | grep -qi 'nvidia' && ok "NVIDIA host driver passthrough" || bad "NVIDIA host driver passthrough"
else
    skip "NVIDIA passthrough" "no NVIDIA GPU on this host"
fi

# 10b. audio: the PulseAudio/PipeWire socket is reachable from the sandbox
if [[ -S "${XDG_RUNTIME_DIR:-/nonexistent}/pulse/native" ]]; then
    out="$("$W" --runner-shell 'python3 -c "import socket,os; s=socket.socket(socket.AF_UNIX); s.connect(os.environ[\"PULSE_SERVER\"][5:]); print(\"audio-ok\")"' 2>&1)"
    [[ "$out" == *audio-ok* ]] && ok "audio socket (PulseAudio/PipeWire) reachable" || bad "audio socket reachable" "$out"
else
    skip "audio socket" "no PulseAudio/PipeWire socket on this host"
fi

# 11. multiple simultaneous launches share one wineserver and do not corrupt the prefix
( run "$APPDIR/test cmd.exe" /c "ping -n 3 127.0.0.1 >nul & exit 3" >/dev/null; echo $? > "$SCRATCH/rc1" ) &
( run "$APPDIR/test cmd.exe" /c "ping -n 2 127.0.0.1 >nul & exit 4" >/dev/null; echo $? > "$SCRATCH/rc2" ) &
run "$APPDIR/whoami.exe" >/dev/null; rc3=$?
wait
if [[ "$(cat "$SCRATCH/rc1")" == 3 && "$(cat "$SCRATCH/rc2")" == 4 && $rc3 == 0 ]]; then
    ok "parallel launches"
else
    bad "parallel launches" "rc: $(cat "$SCRATCH/rc1" 2>/dev/null) $(cat "$SCRATCH/rc2" 2>/dev/null) $rc3"
fi

# 12. prefix persistence across launches (registry write then read)
run "$APPDIR/test cmd.exe" /c reg add 'HKCU\Software\RunnerTest' /v Probe /d persisted /f >/dev/null
"$W" --runner-kill >/dev/null 2>&1
out="$(run "$APPDIR/test cmd.exe" /c reg query 'HKCU\Software\RunnerTest' /v Probe | tr -d '\r')"
[[ "$out" == *persisted* ]] && ok "prefix persistence" || bad "prefix persistence" "$out"
run "$APPDIR/test cmd.exe" /c reg delete 'HKCU\Software\RunnerTest' /f >/dev/null

# 13. logs: unique per run, debug mode writes more
n1="$(ls "$ROOT/logs" | wc -l)"
run "$APPDIR/test cmd.exe" /c exit 0 >/dev/null
run "$APPDIR/test cmd.exe" /c exit 0 >/dev/null
n2="$(ls "$ROOT/logs" | wc -l)"
(( n2 >= n1 + 2 || n2 >= 50 )) && ok "unique log file per run" || bad "unique log file per run" "$n1 -> $n2"
"$W" --runner-debug "$APPDIR/test cmd.exe" /c exit 0 >/dev/null 2>"$SCRATCH/dbg"
dbglog="$(ls -1t "$ROOT"/logs/*.log | head -1)"
if [[ "$(wc -l < "$dbglog")" -gt 30 ]] && grep -q 'debug:' "$SCRATCH/dbg"; then ok "debug logging"; else bad "debug logging" "$(wc -l < "$dbglog") lines"; fi

# 14. nothing written to global locations
if [[ ! -e "$HOME/.wine" || "$(stat -c %Y "$HOME/.wine" 2>/dev/null)" -lt "$(stat -c %Y "$SCRATCH")" ]]; then
    ok "~/.wine untouched"
else
    bad "~/.wine untouched" "$HOME/.wine was modified"
fi

# 15. missing host dependency is diagnosed (simulate missing bwrap)
# PATH with every host tool except bwrap
mkdir -p "$SCRATCH/nobwrap-bin"
for t in /usr/bin/* /bin/*; do
    n="${t##*/}"; [[ "$n" == bwrap || -e "$SCRATCH/nobwrap-bin/$n" ]] || ln -s "$t" "$SCRATCH/nobwrap-bin/$n"
done
out="$(PATH="$SCRATCH/nobwrap-bin" "$W" "$APPDIR/test cmd.exe" /c exit 0 2>&1)"; rc=$?
[[ $rc == 125 && "$out" == *bubblewrap* ]] && ok "missing bwrap diagnosed" || bad "missing bwrap diagnosed" "rc=$rc"

# 16. relocation: copy the whole project to a path with spaces and run there
if (( QUICK )); then
    skip "relocation" "--quick"
else
    NEW="$SCRATCH/moved copy/windows-runner"
    mkdir -p "$(dirname "$NEW")"
    if cp -a "$ROOT" "$NEW" 2>/dev/null; then
        rm -rf "$NEW/logs/"*
        out="$(cd "$SCRATCH" && "$NEW/wine" "$APPDIR/test cmd.exe" /c echo moved-ok 2>/dev/null | tr -d '\r')"; rc=$?
        if [[ "$out" == *moved-ok* ]] && ls "$NEW/logs/"*.log >/dev/null 2>&1; then
            ok "relocated copy works and keeps data inside itself"
        else
            bad "relocation" "rc=$rc out=$out"
        fi
        if grep -rIl --exclude-dir=logs --exclude-dir=tmp --exclude-dir=downloads --exclude-dir=work -F "$ROOT" "$NEW/config" "$NEW/prefix" "$NEW/runtime/wine/files/share/default_pfx" 2>/dev/null | head -3 | grep -q .; then
            bad "no absolute project path stored" "$(grep -rIl -F "$ROOT" "$NEW/config" "$NEW/prefix" 2>/dev/null | head -3 | tr '\n' ' ')"
        else
            ok "no absolute project path stored in config/prefix"
        fi
        "$NEW/wine" --runner-kill >/dev/null 2>&1
        rmdir "/dev/shm/windows-runner-$(id -u)-$(printf '%s' "$NEW" | sha256sum | cut -c1-12)" 2>/dev/null
    else
        bad "relocation" "copy failed"
    fi
fi

# 17. compiled test programs (build/build-tests.sh): exact argv, WoW64, Direct3D
TB="$ROOT/tests/bin"
if [[ -f "$TB/argv.exe" && -f "$TB/argv32.exe" && -f "$TB/d3dprobe.exe" ]]; then
    UDIR="$SCRATCH/ěščř složka"
    mkdir -p "$UDIR"; cp "$TB"/*.exe "$UDIR/"
    expected=$'[a b]\n[]\n[žluťoučký kůň]\n[q"x]\n[  lead]\n[exit=9]'
    out="$(cd "$SCRATCH" && "$W" "$UDIR/argv.exe" "a b" "" "žluťoučký kůň" 'q"x' "  lead" exit=9 2>/dev/null | tr -d '\r')"; rc=$?
    if [[ "$(head -6 <<<"$out")" == "$expected" && $rc == 9 ]]; then ok "exact argv incl. empty/unicode/quotes (64-bit)"
    else bad "exact argv (64-bit)" "rc=$rc out=$(head -6 <<<"$out" | tr '\n' '|')"; fi
    out="$(cd "$UDIR" && "$W" ./argv32.exe "a b" "" "žluťoučký kůň" 'q"x' "  lead" exit=9 2>/dev/null | tr -d '\r')"; rc=$?
    if [[ "$(head -6 <<<"$out")" == "$expected" && $rc == 9 && "$out" == *ptr=32* ]]; then ok "32-bit EXE via new WoW64"
    else bad "32-bit EXE via new WoW64" "rc=$rc"; fi
    [[ "$(grep cwd= <<<"$out")" == 'cwd=Z:'*'ěščř složka' ]] && ok "unicode working directory" || bad "unicode working directory" "$(grep cwd= <<<"$out")"

    # EXE and working directory inside /tmp (a path the sandbox owns itself)
    TD="$(mktemp -d /tmp/wr-test.XXXXXX)"; cp "$TB/argv.exe" "$TD/"
    out="$(cd "$TD" && "$W" ./argv.exe tmp-ok 2>/dev/null | tr -d '\r')"
    rm -rf "$TD"
    [[ "$out" == *'[tmp-ok]'* ]] && ok "EXE and cwd under /tmp" || bad "EXE and cwd under /tmp" "$out"

    out="$("$W" "$UDIR/d3dprobe.exe" 2>/dev/null | tr -d '\r')"; rc=$?
    if [[ $rc == 0 && "$out" == *"d3d9 ok"* && "$out" == *"d3d11 ok"* && "$out" == *"d3d12 ok"* ]]; then
        ok "Direct3D 9/11/12 device creation on GPU: $(grep -m1 '^adapter 0' <<<"$out" | sed 's/^adapter 0: //')"
    else
        bad "Direct3D on GPU" "rc=$rc $(tr '\n' '|' <<<"$out")"
    fi
    out="$("$W" --runner-gpu=cpu "$UDIR/d3dprobe.exe" --no-d3d12 2>/dev/null | tr -d '\r')"; rc=$?
    if [[ $rc == 0 && "$out" == *llvmpipe* && "$out" == *"d3d11 ok"* ]]; then ok "Direct3D 9/11 on CPU fallback (lavapipe)"
    else bad "Direct3D on CPU fallback" "rc=$rc $(tr '\n' '|' <<<"$out")"; fi
    lg="$(ls -1t "$ROOT"/logs/*d3dprobe*.log | sed -n 2p)"
    if DXVK_LOG_LEVEL=info "$W" "$UDIR/d3dprobe.exe" --no-d3d12 >/dev/null 2>&1 && grep -aq 'DXVK: v' "$(ls -1t "$ROOT"/logs/*d3dprobe*.log | head -1)"; then
        ok "DXVK active ($(grep -aom1 'DXVK: v[0-9.a-z-]*' "$(ls -1t "$ROOT"/logs/*d3dprobe*.log | head -1)"))"
    else
        bad "DXVK active"
    fi

    # A launcher that starts the real program detached and exits at once
    # (typical game launchers): the program must keep GPU access after the
    # launcher - and the runner invocation - have finished.
    printf '%s\r\n' 'start "" cmd /c "ping -n 3 127.0.0.1 >nul & d3dprobe.exe > probe-out.txt"' > "$UDIR/launch.bat"
    rm -f "$UDIR/probe-out.txt"
    "$W" --runner-workdir=exe "$UDIR/launch.bat" >/dev/null 2>&1
    for _ in $(seq 1 30); do grep -q 'd3d12' "$UDIR/probe-out.txt" 2>/dev/null && break; sleep 1; done
    out="$(tr -d '\r' < "$UDIR/probe-out.txt" 2>/dev/null)"
    if [[ "$out" == *"d3d11 ok"* && "$out" != *llvmpipe* ]]; then ok "detached child keeps GPU after launcher exit"
    else bad "detached child keeps GPU after launcher exit" "$(tr '\n' '|' <<<"$out")"; fi
else
    skip "compiled test programs" "run build/build-tests.sh"
fi

"$W" --runner-kill >/dev/null 2>&1
echo
echo "== summary: $PASS passed, $FAIL failed, $SKIP skipped"
(( FAIL == 0 ))
