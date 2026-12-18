#!/usr/bin/env bash
# _install/install-by-curl.sh — official-installers executor.
# Rows live in _scripts/official_installers.conf; curl is the transport.

set -euo pipefail

SCRIPT_DIR="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/../_scripts/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/../_scripts/provision.sh"

OFFICIAL_INSTALLERS_CONF="${OFFICIAL_INSTALLERS_CONF:-$SCRIPT_DIR/../_scripts/official_installers.conf}"

OFFICIAL_DEFAULTS=()
OFFICIAL_BINS=()
OFFICIAL_URLS=()
OFFICIAL_DETECTS=()
# The interpreter and its arguments are one argv stored flat with per-row
# start/length (no nested arrays: bash 3.2).
OFFICIAL_CMDS=()
OFFICIAL_CMD_START=()
OFFICIAL_CMD_LEN=()

# Row format: <default> <bin> <url> <detect> <interpreter> [args...]
# The text after the fourth field is the argv: read -a word-splits it with the
# default IFS, so runs of whitespace collapse and no quoting is interpreted.
official_manifest_load() {
    [[ -f "$OFFICIAL_INSTALLERS_CONF" ]] \
        || { warn "official_installers.conf not found: $OFFICIAL_INSTALLERS_CONF"; return 1; }
    OFFICIAL_DEFAULTS=()
    OFFICIAL_BINS=()
    OFFICIAL_URLS=()
    OFFICIAL_DETECTS=()
    OFFICIAL_CMDS=()
    OFFICIAL_CMD_START=()
    OFFICIAL_CMD_LEN=()
    local line def bin url detect interp rest lineno=0
    local -a argv
    while IFS= read -r line || [[ -n "$line" ]]; do
        lineno=$((lineno + 1))
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        [[ -z "$line" || "$line" == \#* ]] && continue
        read -r def bin url detect interp rest <<<"$line"
        if [[ -z "$def" || -z "$bin" || -z "$url" || -z "$detect" || -z "$interp" ]]; then
            warn "official_installers.conf:$lineno: expected <default> <bin> <url> <detect> <interpreter> [args...]"
            return 1
        fi
        argv=()
        if [[ -n "$rest" ]]; then
            read -r -a argv <<<"$rest"
        fi
        OFFICIAL_DEFAULTS+=("$def")
        OFFICIAL_BINS+=("$bin")
        OFFICIAL_URLS+=("$url")
        OFFICIAL_DETECTS+=("$detect")
        OFFICIAL_CMD_START+=("${#OFFICIAL_CMDS[@]}")
        OFFICIAL_CMD_LEN+=("$(( ${#argv[@]} + 1 ))")
        if (( ${#argv[@]} )); then
            OFFICIAL_CMDS+=("$interp" "${argv[@]}")
        else
            OFFICIAL_CMDS+=("$interp")
        fi
    done < "$OFFICIAL_INSTALLERS_CONF"
    official_manifest_validate
}

# official_detect_validate <bin> <detect> — path | home:<relative-path> | xdg-data:<relative-path>
official_detect_validate() {
    local bin="$1" detect="$2" rel part rest
    case "$detect" in
        path) return 0 ;;
        home:*) rel="${detect#home:}" ;;
        xdg-data:*) rel="${detect#xdg-data:}" ;;
        *) warn "official_installers.conf: $bin: unknown detect root in '$detect' (expected path | home:<relative-path> | xdg-data:<relative-path>)"; return 1 ;;
    esac
    [[ -n "$rel" ]] \
        || { warn "official_installers.conf: $bin: detect path must not be empty: $detect"; return 1; }
    [[ "$rel" != /* ]] \
        || { warn "official_installers.conf: $bin: detect path must be relative: $detect"; return 1; }
    rest="$rel"
    while [[ -n "$rest" ]]; do
        part="${rest%%/*}"
        [[ -n "$part" ]] \
            || { warn "official_installers.conf: $bin: detect path must not contain an empty segment: $detect"; return 1; }
        case "$part" in
            .|..) warn "official_installers.conf: $bin: detect path must not contain . or ..: $detect"; return 1 ;;
        esac
        if [[ "$rest" == */* ]]; then
            rest="${rest#*/}"
        else
            rest=""
        fi
    done
    return 0
}

official_manifest_validate() {
    ((${#OFFICIAL_BINS[@]})) || { warn "official_installers.conf is empty"; return 1; }
    local n=${#OFFICIAL_BINS[@]}
    (( ${#OFFICIAL_DEFAULTS[@]} == n && ${#OFFICIAL_URLS[@]} == n \
       && ${#OFFICIAL_DETECTS[@]} == n && ${#OFFICIAL_CMD_START[@]} == n \
       && ${#OFFICIAL_CMD_LEN[@]} == n )) \
        || { warn "official_installers.conf: arrays are misaligned"; return 1; }
    local i j bin
    for i in "${!OFFICIAL_BINS[@]}"; do
        bin="${OFFICIAL_BINS[i]}"
        case "${OFFICIAL_DEFAULTS[i]}" in
            y|n) ;;
            *) warn "official_installers.conf: $bin: default must be y or n, got '${OFFICIAL_DEFAULTS[i]}'"; return 1 ;;
        esac
        [[ -n "$bin" && "$bin" != */* && "$bin" != . && "$bin" != .. ]] \
            || { warn "official_installers.conf: bin '$bin' must be a plain name"; return 1; }
        [[ "${OFFICIAL_URLS[i]}" == https://* ]] \
            || { warn "official_installers.conf: $bin: url must be https://, got '${OFFICIAL_URLS[i]}'"; return 1; }
        official_detect_validate "$bin" "${OFFICIAL_DETECTS[i]}" || return 1
        [[ -n "${OFFICIAL_CMDS[OFFICIAL_CMD_START[i]]}" ]] \
            || { warn "official_installers.conf: $bin: interpreter must be non-empty"; return 1; }
        for ((j = 0; j < i; j++)); do
            [[ "${OFFICIAL_BINS[j]}" == "$bin" ]] \
                && { warn "official_installers.conf: duplicate bin '$bin'"; return 1; }
        done
    done
    return 0
}

# official_detect_path <detect> — print the extra detection path, or nothing.
official_detect_path() {
    local detect="$1" rel
    case "$detect" in
        path) return 0 ;;
        home:*) rel="${detect#home:}"; printf '%s/%s\n' "$HOME" "$rel" ;;
        xdg-data:*) rel="${detect#xdg-data:}"; printf '%s/%s\n' "${XDG_DATA_HOME:-$HOME/.local/share}" "$rel" ;;
    esac
}

# official_bin_dir — the common local bin directory checked for every row.
official_bin_dir() {
    printf '%s/.local/bin\n' "$HOME"
}

# official_interpreter_available <name> — is the interpreter resolvable?
official_interpreter_available() {
    command -v "$1" >/dev/null 2>&1
}

# official_installed <bin> <seat> [extra-seat...] — on PATH, or an executable
# FILE at one of the seats. A directory also carries +x, so -f is required.
official_installed() {
    local cmd="$1"; shift
    command -v "$cmd" >/dev/null 2>&1 && return 0
    local p
    for p in "$@"; do
        [[ -n "$p" && -f "$p" && -x "$p" ]] && return 0
    done
    return 1
}

# The interpreter of each y row must exist before any download starts.
official_manifest_preflight() {
    local bin_dir i bin extra interp
    bin_dir="$(official_bin_dir)"
    for i in "${!OFFICIAL_BINS[@]}"; do
        [[ "${OFFICIAL_DEFAULTS[i]}" == y ]] || continue
        bin="${OFFICIAL_BINS[i]}"
        extra="$(official_detect_path "${OFFICIAL_DETECTS[i]}")"
        official_installed "$bin" "$bin_dir/$bin" ${extra:+"$extra"} && continue
        interp="${OFFICIAL_CMDS[OFFICIAL_CMD_START[i]]}"
        official_interpreter_available "$interp" \
            || { warn "official_installers.conf: $bin: interpreter not found: $interp"; return 1; }
    done
    return 0
}

# Download to a file, then run the interpreter, so a partial transfer cannot
# execute a truncated installer. A subshell owns the temp file and removes it on
# any exit, including signals; callers' own traps are untouched.
official_install_script() {
    local bin="$1" url="$2"
    shift 2
    (
        set -euo pipefail
        local tmp=""
        trap 'rm -f -- "${tmp:-}"' EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM
        tmp="$(mktemp "${TMPDIR:-/tmp}/install-by-curl.XXXXXX")" || {
            warn "$bin: cannot create a temp file"
            exit 1
        }
        info "installing $bin via its official installer..."
        if ! fetch "$url" "$tmp"; then
            warn "$bin: download failed; rerun this script to retry"
            exit 1
        fi
        local rc=0
        "$@" < "$tmp" || rc=$?
        if (( rc == 0 )); then
            ok "$bin installed"
            exit 0
        fi
        warn "$bin: its installer failed; rerun this script to retry"
        exit 1
    )
}

# official_install_manifest [assume_yes]
# y rows install unasked; n rows ask [y/N] (non-interactive skips). assume_yes
# answers the questions, it does not change the y/n defaults.
official_install_manifest() {
    local assume_yes="${1:-0}"
    official_manifest_load || return 1
    official_manifest_preflight || return 1

    local bin_dir i rc=0 bin url detect def extra path reply start len j
    bin_dir="$(official_bin_dir)"
    local -a cmd
    for i in "${!OFFICIAL_BINS[@]}"; do
        bin="${OFFICIAL_BINS[i]}"
        url="${OFFICIAL_URLS[i]}"
        detect="${OFFICIAL_DETECTS[i]}"
        def="${OFFICIAL_DEFAULTS[i]}"
        path="$bin_dir/$bin"
        extra="$(official_detect_path "$detect")"

        if official_installed "$bin" "$path" ${extra:+"$extra"}; then
            info "$bin already installed; skipping"
            continue
        fi
        clean_stale_installs "$path"

        if [[ "$def" == n ]]; then
            if (( assume_yes )); then
                :
            elif [[ -n "${DOTFILES_NON_INTERACTIVE:-}" ]]; then
                continue
            else
                read -rp "$bin not found; install it? [y/N]: " reply || reply=""
                [[ "$reply" =~ ^[Yy](es)?$ ]] || continue
            fi
        fi

        start="${OFFICIAL_CMD_START[i]}"
        len="${OFFICIAL_CMD_LEN[i]}"
        cmd=()
        for ((j = 0; j < len; j++)); do
            cmd+=("${OFFICIAL_CMDS[start + j]}")
        done

        # An n row is checked here, after it has been approved.
        if [[ "$def" == n ]] && ! official_interpreter_available "${cmd[0]}"; then
            warn "official_installers.conf: $bin: interpreter not found: ${cmd[0]}"
            rc=1
            continue
        fi

        official_install_script "$bin" "$url" "${cmd[@]}" || rc=1
    done
    return "$rc"
}

usage() {
    echo "usage: ${0##*/} [-y|--yes]"
}

main() {
    local assume_yes=0
    case "${1:-}" in
        -y|--yes) assume_yes=1 ;;
        "") ;;
        -h|--help) usage; return 0 ;;
        *) warn "unknown argument: $1"; usage >&2; return 2 ;;
    esac
    official_install_manifest "$assume_yes"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
