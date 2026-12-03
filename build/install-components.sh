#!/usr/bin/env bash
# Install Windows components into the default prefix.
#
# Microsoft components are NOT shipped with this project. They are downloaded
# on the building machine by the winetricks bundled with GE-Proton, from the
# official Microsoft (or, for core fonts, the original Microsoft installer
# archive) URLs, and checked against the SHA-256 sums recorded in winetricks.
# By installing them you accept Microsoft's license terms for each component.
# See README.MD, "Licensing".
#
#   build/install-components.sh [--with-dotnet48] [VERB...]
#
# Already installed components (recorded in prefix/pfx/winetricks.log) are skipped.
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

WINE="$RUNNER_ROOT/wine"
VERBS=()
EXTRA=()
for a in "$@"; do
    case "$a" in
        --with-dotnet48) EXTRA+=(dotnet48) ;;
        -*) die "unknown option $a" ;;
        *) VERBS+=("$a") ;;
    esac
done
(( ${#VERBS[@]} )) || read -r -a VERBS <<< "$WINDOWS_COMPONENTS"
VERBS+=("${EXTRA[@]}")

"$WINE" --runner-init >/dev/null 2>&1 || die "prefix initialization failed (see logs/)"
WTLOG="$RUNNER_ROOT/prefix/pfx/winetricks.log"

failed=()
for v in "${VERBS[@]}"; do
    if [[ -f "$WTLOG" ]] && grep -qx "$v" "$WTLOG"; then
        log_info "$v: already installed"
        continue
    fi
    log_info "$v: installing (downloads from the official source on first use)"
    # downloads occasionally fail (mirror hiccups, rate limits): retry
    done_ok=0
    for attempt in 1 2 3; do
        if NO_COLOR=1 "$WINE" --runner-winetricks -q "$v" > >(sed 's/^/    /') 2>&1 &&
           grep -qx "$v" "$WTLOG" 2>/dev/null; then
            done_ok=1; break
        fi
        (( attempt < 3 )) && { log_warn "$v: attempt $attempt failed, retrying in 15 s"; sleep 15; }
    done
    if (( done_ok )); then
        log_info "$v: done"
    else
        log_warn "$v: FAILED (see the newest winetricks-* log in logs/)"
        failed+=("$v")
    fi
done
# Some installers (dotnet*) switch the prefix to an old Windows version and
# leave it there; Proton's default is Windows 10, which modern programs need.
if printf '%s\n' "${VERBS[@]}" | grep -q '^dotnet'; then
    log_info "restoring Windows version to Windows 10"
    NO_COLOR=1 "$WINE" --runner-winetricks -q win10 >/dev/null 2>&1 || log_warn "could not reset the Windows version"
fi
"$WINE" --runner-kill >/dev/null 2>&1 || true

if (( ${#failed[@]} )); then
    log_warn "components that failed: ${failed[*]}"
    exit 1
fi
log_info "all components installed: ${VERBS[*]}"
