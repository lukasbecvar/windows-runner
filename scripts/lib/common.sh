# shellcheck shell=bash
# Common helpers shared by the launcher and build scripts.
# Requires RUNNER_ROOT to be set by the caller.

: "${RUNNER_ROOT:?RUNNER_ROOT must be set before sourcing common.sh}"

RUNNER_NAME="windows-runner"

# Fixed paths *inside* the sandbox. Because these never change, nothing
# stored in the prefix or caches depends on where the project lives on the host.
C_ROOT="/run/runner"
C_RUNTIME="$C_ROOT/runtime"
C_PREFIX="$C_ROOT/prefix"
C_HOSTGPU="/run/runner-host"

_runner_color() { [[ -t 2 && -z "${NO_COLOR:-}" ]]; }

log_info() {
    if _runner_color; then printf '\033[1;34m[runner]\033[0m %s\n' "$*" >&2
    else printf '[runner] %s\n' "$*" >&2; fi
}
log_warn() {
    if _runner_color; then printf '\033[1;33m[runner] warning:\033[0m %s\n' "$*" >&2
    else printf '[runner] warning: %s\n' "$*" >&2; fi
}
log_error() {
    if _runner_color; then printf '\033[1;31m[runner] error:\033[0m %s\n' "$*" >&2
    else printf '[runner] error: %s\n' "$*" >&2; fi
}
log_debug() {
    [[ "${RUNNER_DEBUG:-0}" == 1 ]] || return 0
    printf '[runner] debug: %s\n' "$*" >&2
}
die() { log_error "$*"; exit "${RUNNER_EXIT_INTERNAL:-125}"; }

# Exit codes used by the launcher itself (chosen to not collide with common
# application exit codes; 125-127 follow the env(1)/shell convention).
RUNNER_EXIT_INTERNAL=125
RUNNER_EXIT_NOT_FOUND=127
