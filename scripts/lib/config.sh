# shellcheck shell=bash
# Minimal TOML-subset reader for config/runner.toml.
#
# Supported syntax (enough for this project, deliberately not full TOML):
#   [section]
#   key = "string" | 'string' | true | false | 123
#   key = ["a", "b"]           (single-line arrays of strings)
#   # comments, blank lines
# Values are stored in the associative array RUNNER_CFG with keys
# "section.key" (or just "key" before any section). Arrays are stored
# newline-separated.

declare -gA RUNNER_CFG=()

config_load() {
    local file="$1" section="" line key val
    [[ -f "$file" ]] || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        # strip leading/trailing whitespace
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        [[ -z "$line" || "$line" == \#* ]] && continue
        if [[ "$line" =~ ^\[([A-Za-z0-9_.-]+)\]$ ]]; then
            section="${BASH_REMATCH[1]}"
            continue
        fi
        if [[ "$line" =~ ^([A-Za-z0-9_-]+)[[:space:]]*=[[:space:]]*(.*)$ ]]; then
            key="${BASH_REMATCH[1]}"
            val="$(_config_parse_value "${BASH_REMATCH[2]}")" ||
                { log_warn "config: cannot parse value of '$key' in $file"; continue; }
            RUNNER_CFG["${section:+$section.}$key"]="$val"
        else
            log_warn "config: ignoring unrecognized line in $file: $line"
        fi
    done < "$file"
}

_config_parse_value() {
    local raw="$1" out="" item
    # drop trailing comment outside of quotes (simple heuristic: only when
    # the value does not start with a quote or bracket containing '#')
    case "$raw" in
        \"*|\'*|\[*) ;;
        *) raw="${raw%%#*}"; raw="${raw%"${raw##*[![:space:]]}"}" ;;
    esac
    if [[ "$raw" =~ ^\"(([^\"\\]|\\.)*)\"[[:space:]]*(#.*)?$ ]]; then
        printf '%s' "${BASH_REMATCH[1]}" | sed 's/\\"/"/g; s/\\\\/\\/g'
    elif [[ "$raw" =~ ^\'([^\']*)\'[[:space:]]*(#.*)?$ ]]; then
        printf '%s' "${BASH_REMATCH[1]}"
    elif [[ "$raw" =~ ^\[(.*)\][[:space:]]*(#.*)?$ ]]; then
        local body="${BASH_REMATCH[1]}"
        while [[ "$body" =~ ^[[:space:],]*\"(([^\"\\]|\\.)*)\"(.*)$ ]]; do
            item="${BASH_REMATCH[1]}"
            body="${BASH_REMATCH[3]}"
            out+="${item}"$'\n'
        done
        printf '%s' "${out%$'\n'}"
    elif [[ "$raw" =~ ^(true|false|-?[0-9]+)$ ]]; then
        printf '%s' "$raw"
    else
        return 1
    fi
}

# config_get KEY DEFAULT
config_get() {
    if [[ -v "RUNNER_CFG[$1]" ]]; then printf '%s' "${RUNNER_CFG[$1]}"
    else printf '%s' "${2-}"; fi
}

# config_bool KEY DEFAULT(true|false) -> exit status 0 if true
config_bool() {
    local v; v="$(config_get "$1" "$2")"
    [[ "$v" == true || "$v" == 1 || "$v" == yes ]]
}
