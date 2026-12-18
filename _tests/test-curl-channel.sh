#!/usr/bin/env bash
# test-curl-channel.sh — behavior tests for _install/install-by-curl.sh
#   (official_installers.conf loader + executor) and _scripts/provision.sh
# Usage: bash _tests/test-curl-channel.sh

set -euo pipefail
# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/curl-channel-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

# make_mock_curl <dir> — write a fake curl skeleton into <dir>/curl that sets
# $url (the last non-option argument) and $dest (the --output target). The
# caller appends its body, then chmod +x.
make_mock_curl() {
    local dir="$1"
    mkdir -p "$dir"
    cat > "$dir/curl" <<'CURL_HEAD'
#!/usr/bin/env bash
url="" ; dest=""
args=("$@")
for ((i=0; i<${#args[@]}; i++)); do
    case "${args[i]}" in
        --output) dest="${args[i+1]}"; ((i++)) ;;
        --proto|--tlsv1.2|--fail|--silent|--show-error|--location|--retry|--connect-timeout|--max-time) ;;
        --*) ;;
        "") ;;
        *) url="${args[i]}" ;;
    esac
done
CURL_HEAD
}

# MOCK_BIN's curl resolves each URL to a fixture named after its last path
# segment and logs its flags.
MOCK_BIN="$TMP/bin"
FIXTURES="$TMP/fixtures"
mkdir -p "$FIXTURES"
make_mock_curl "$MOCK_BIN"
for name in install install.sh sh.rustup.rs; do
    cat > "$FIXTURES/$name" <<'EOF'
#!/usr/bin/env sh
printf '%s\n' "$*" >> "$INSTALLER_RAN"
[ -z "${INSTALLER_FAIL:-}" ] || exit 1
# FIRST_FAIL makes only the first installer to run fail; later ones still run.
if [ -n "${FIRST_FAIL:-}" ]; then
    if [ -e "$FIRST_FAIL" ]; then
        exit 0
    fi
    : > "$FIRST_FAIL"
    exit 1
fi
EOF
done
cat >> "$MOCK_BIN/curl" <<'EOF'
printf '%s\n' "$*" >> "$CURL_LOG"
src="$FIXTURES/$(basename "$url")"
[[ -f "$src" ]] || { echo "mock curl: 404 $url" >&2; exit 22; }
# CURL_PARTIAL_FAIL writes a few bytes then reports failure. The partial body
# creates a marker file when executed.
if [[ -n "${CURL_PARTIAL_FAIL:-}" ]]; then
    tmpbody="$(mktemp "${TMPDIR:-/tmp}/partial-body.XXXXXX")"
    {
        printf '#!%s\n' "$(command -v sh)"
        printf "touch '%s'\n" "${CURL_PARTIAL_MARKER:?}"
    } > "$tmpbody"
    if [[ -n "$dest" ]]; then cp "$tmpbody" "$dest"; else cat "$tmpbody"; fi
    rm -f -- "$tmpbody"
    exit 18
fi
if [[ -n "$dest" ]]; then cp "$src" "$dest"; else cat "$src"; fi
EOF
chmod +x "$MOCK_BIN/curl"
export CURL_LOG="$TMP/curl.log"
export INSTALLER_RAN="$TMP/installer-ran.log"
export FIXTURES

# Real conf (the shipped rows), used unless a test points elsewhere.
export OFFICIAL_INSTALLERS_CONF="$ROOT/_scripts/official_installers.conf"
# Number of data rows in the shipped conf.
ROW_COUNT="$(grep -cv '^[[:space:]]*#\|^[[:space:]]*$' "$OFFICIAL_INSTALLERS_CONF")"
# The shipped conf's first row, so positional assertions follow the conf order.
FIRST_BIN="$(grep -v '^[[:space:]]*#\|^[[:space:]]*$' "$OFFICIAL_INSTALLERS_CONF" | head -1 | awk '{print $2}')"
# The detect seat for each shipped row, rooted at a given HOME.
row_seats() {
    local home="$1" def bin _url detect _interp _rest
    while read -r def bin _url detect _interp _rest; do
        [[ -z "$def" || "$def" == \#* ]] && continue
        case "$detect" in
            path)      printf '%s/.local/bin/%s\n' "$home" "$bin" ;;
            home:*)    printf '%s/%s\n' "$home" "${detect#home:}" ;;
            xdg-data:*) printf '%s/.local/share/%s\n' "$home" "${detect#xdg-data:}" ;;
        esac
    done < "$OFFICIAL_INSTALLERS_CONF"
}

CURL_HOME="$TMP/curl-home"
mkdir -p "$CURL_HOME"
: > "$CURL_LOG"
HOME="$CURL_HOME" PATH="$MOCK_BIN:/usr/bin:/bin" \
    bash "$ROOT/_install/install-by-curl.sh" >"$TMP/curl-a.out" 2>&1 \
    || { cat "$TMP/curl-a.out"; fail "the official-installers channel must succeed against the fixture mirror"; }

# Every shipped row installs without prompting on a clean machine, with the
# flags that keep it out of our dotfiles.
grep -q -- '--skip-shell' "$INSTALLER_RAN" || fail "fnm must be installed with --skip-shell"
grep -q -- '-y --no-modify-path' "$INSTALLER_RAN" || fail "rustup must be installed with -y --no-modify-path"
[[ "$(wc -l < "$INSTALLER_RAN" | tr -d ' ')" == "$ROW_COUNT" ]] \
    || fail "every conf row's installer must run exactly once"

# Hardened transfer flags on every request.
while IFS= read -r args; do
    [[ "$args" == *"--proto =https"* ]] || fail "curl must require HTTPS"
    [[ "$args" == *"--tlsv1.2"* ]] || fail "curl must require TLS 1.2 or newer"
    [[ "$args" == *"--fail"* && "$args" == *"--show-error"* && "$args" == *"--location"* ]] \
        || fail "curl must use hardened failure and redirect handling"
    [[ "$args" == *"--retry"* && "$args" == *"--connect-timeout"* ]] \
        || fail "curl must retry transient failures"
done < "$CURL_LOG"

# Idempotent: each row's detect location counts as installed.
: > "$CURL_LOG"; : > "$INSTALLER_RAN"
while IFS= read -r seat; do
    mkdir -p "$(dirname "$seat")"
    touch "$seat"; chmod +x "$seat"
done < <(row_seats "$CURL_HOME")
HOME="$CURL_HOME" PATH="$MOCK_BIN:$CURL_HOME/.local/bin:/usr/bin:/bin" \
    bash "$ROOT/_install/install-by-curl.sh" >"$TMP/curl-a-idempotent.out" 2>&1 \
    || fail "a fully installed set must be a clean skip"
[[ ! -s "$INSTALLER_RAN" ]] || fail "installed tools must not be reinstalled"

# A failing installer must not abort the remaining rows.
: > "$CURL_LOG"; : > "$INSTALLER_RAN"
while IFS= read -r seat; do rm -f "$seat"; done < <(row_seats "$CURL_HOME")
if HOME="$CURL_HOME" PATH="$MOCK_BIN:/usr/bin:/bin" DOTFILES_NON_INTERACTIVE=1 \
    INSTALLER_FAIL=1 bash "$ROOT/_install/install-by-curl.sh" >"$TMP/curl-a-fail.out" 2>&1; then
    fail "a failing official installer must fail the channel"
fi
[[ "$(wc -l < "$INSTALLER_RAN" | tr -d ' ')" == "$ROW_COUNT" ]] \
    || fail "a failing installer must not skip the remaining rows"
grep -q 'installer failed' "$TMP/curl-a-fail.out" \
    || fail "a failing installer must be reported"

# A first-row failure must not block the rows after it.
: > "$CURL_LOG"; : > "$INSTALLER_RAN"
while IFS= read -r seat; do rm -f "$seat"; done < <(row_seats "$CURL_HOME")
if HOME="$CURL_HOME" PATH="$MOCK_BIN:/usr/bin:/bin" DOTFILES_NON_INTERACTIVE=1 \
    FIRST_FAIL="$TMP/first-fail.marker" \
    bash "$ROOT/_install/install-by-curl.sh" >"$TMP/curl-first-fail.out" 2>&1; then
    fail "a first-row failure must still fail the channel"
fi
[[ "$(wc -l < "$INSTALLER_RAN" | tr -d ' ')" == "$ROW_COUNT" ]] \
    || fail "a first-row failure must not skip the remaining rows"
grep -q "$FIRST_BIN: its installer failed" "$TMP/curl-first-fail.out" \
    || fail "the first row's failure must be reported"
while read -r bin; do
    [[ "$bin" == "$FIRST_BIN" ]] && continue
    ! grep -q "$bin: its installer failed" "$TMP/curl-first-fail.out" \
        || fail "later rows must still succeed after the first row fails"
done < <(grep -v '^[[:space:]]*#\|^[[:space:]]*$' "$OFFICIAL_INSTALLERS_CONF" | awk '{print $2}')

# ── download / execute boundary ──────────────────────────────────
TMPDIR_FOR_TEST="$TMP/tmpdir"
mkdir -p "$TMPDIR_FOR_TEST"
: > "$CURL_LOG"; : > "$INSTALLER_RAN"
while IFS= read -r seat; do rm -f "$seat"; done < <(row_seats "$CURL_HOME")
PARTIAL_MARKER="$TMP/partial-ran"
if HOME="$CURL_HOME" PATH="$MOCK_BIN:/usr/bin:/bin" TMPDIR="$TMPDIR_FOR_TEST" \
    CURL_PARTIAL_FAIL=1 CURL_PARTIAL_MARKER="$PARTIAL_MARKER" \
    bash "$ROOT/_install/install-by-curl.sh" >"$TMP/curl-partial.out" 2>&1; then
    fail "a partial download must fail the channel"
fi
[[ ! -e "$PARTIAL_MARKER" ]] \
    || fail "a partial download must not execute the truncated installer"
[[ ! -s "$INSTALLER_RAN" ]] \
    || fail "a partial download must not run any installer"
grep -q 'download failed' "$TMP/curl-partial.out" \
    || fail "a partial download must be reported as a download failure"
[[ -z "$(find "$TMPDIR_FOR_TEST" -type f -print 2>/dev/null)" ]] \
    || fail "a failed download must not leave its temp file behind"

: > "$CURL_LOG"; : > "$INSTALLER_RAN"
HOME="$CURL_HOME" PATH="$MOCK_BIN:/usr/bin:/bin" TMPDIR="$TMPDIR_FOR_TEST" \
    bash "$ROOT/_install/install-by-curl.sh" >"$TMP/curl-tmp-ok.out" 2>&1 \
    || fail "the channel must succeed when the installers succeed"
[[ -z "$(find "$TMPDIR_FOR_TEST" -type f -print 2>/dev/null)" ]] \
    || fail "a successful install must not leave its temp file behind"

: > "$CURL_LOG"; : > "$INSTALLER_RAN"
while IFS= read -r seat; do rm -f "$seat"; done < <(row_seats "$CURL_HOME")
if HOME="$CURL_HOME" PATH="$MOCK_BIN:/usr/bin:/bin" TMPDIR="$TMPDIR_FOR_TEST" \
    INSTALLER_FAIL=1 bash "$ROOT/_install/install-by-curl.sh" >"$TMP/curl-tmp-fail.out" 2>&1; then
    fail "a failing installer must fail the channel"
fi
[[ -z "$(find "$TMPDIR_FOR_TEST" -type f -print 2>/dev/null)" ]] \
    || fail "a failed installer must not leave its temp file behind"

# ── conf loading / validation ────────────────────────────────────
# assert_conf_reject <desc> <conf content> — loading that conf must fail.
assert_conf_reject() {
    local desc="$1" content="$2" conf="$TMP/reject.conf"
    printf '%s\n' "$content" > "$conf"
    if OFFICIAL_INSTALLERS_CONF="$conf" bash -c '
        source "$1/_scripts/common.sh"
        source "$1/_scripts/provision.sh"
        source "$1/_install/install-by-curl.sh"
        official_manifest_load
    ' _ "$ROOT" >/dev/null 2>&1; then
        fail "$desc"
    fi
}

# The shipped conf must load cleanly.
bash -c '
    source "$1/_scripts/common.sh"
    source "$1/_scripts/provision.sh"
    source "$1/_install/install-by-curl.sh"
    official_manifest_load
' _ "$ROOT" >/dev/null 2>&1 || fail "the shipped official_installers.conf must load"

assert_conf_reject "a missing field must be rejected" 'y x https://x/u'
assert_conf_reject "an empty detect must be rejected" 'y x https://x/u "" sh'
assert_conf_reject "an unknown default must be rejected" 'maybe x https://x/u path sh'
assert_conf_reject "a non-https url must be rejected" 'y x http://x/u path sh'
assert_conf_reject "an unknown detect root must be rejected" 'y x https://x/u cargo:foo sh'
assert_conf_reject "an absolute detect path must be rejected" 'y x https://x/u home:/abs/path sh'
assert_conf_reject "an escaping detect path must be rejected" 'y x https://x/u home:../escape sh'
assert_conf_reject "a dot detect path must be rejected" 'y x https://x/u home:. sh'
assert_conf_reject "a // in detect path must be rejected" 'y x https://x/u home:a//b sh'
assert_conf_reject "a duplicate bin must be rejected" 'y x https://x/1 path sh
y x https://x/2 path sh'
assert_conf_reject "a bin with a slash must be rejected" 'y a/b https://x/u path sh'

# argv runs from the fifth field to end of line; whitespace splits it.
ARGV_BIN="$TMP/argv-bin"
ARGV_LOG="$TMP/argv.log"
mkdir -p "$ARGV_BIN"
for name in rec-a rec-b rec-c; do
    cat > "$ARGV_BIN/$name" <<'EOF'
#!/usr/bin/env bash
{
    printf 'name=%s argc=%d\n' "$(basename "$0")" "$#"
    for a in "$@"; do printf '[%s]\n' "$a"; done
} >> "$ARGV_LOG"
EOF
    chmod +x "$ARGV_BIN/$name"
done
# Absolute interpreter paths bypass command -v, so every row is missing and installs.
cat > "$TMP/argv.conf" <<EOF
y one https://x/1 path $ARGV_BIN/rec-a -s -- --flag
y two https://x/2 path $ARGV_BIN/rec-b
y three https://x/3 path $ARGV_BIN/rec-c --x
EOF
: > "$ARGV_LOG"
HOME="$TMP/argv-home" PATH="/usr/bin:/bin" ARGV_LOG="$ARGV_LOG" \
    OFFICIAL_INSTALLERS_CONF="$TMP/argv.conf" bash -c '
    source "$1/_scripts/common.sh"
    source "$1/_scripts/provision.sh"
    source "$1/_install/install-by-curl.sh"
    fetch() { :; }
    official_install_manifest
' _ "$ROOT" >"$TMP/argv-run.out" 2>&1 \
    || { cat "$TMP/argv-run.out"; fail "the argv run must succeed"; }
cat > "$TMP/argv.expected" <<'EOF'
name=rec-a argc=3
[-s]
[--]
[--flag]
name=rec-b argc=0
name=rec-c argc=1
[--x]
EOF
diff -u "$TMP/argv.expected" "$ARGV_LOG" > "$TMP/argv.diff" \
    || { cat "$TMP/argv.diff"; fail "the interpreter must receive exactly the declared argv"; }

# Rows sharing one interpreter with different argument counts must not bleed
# into each other.
cat > "$TMP/shared-argv.conf" <<'EOF'
y one https://x/1 path sh -s -- --one
y two https://x/2 path sh
y three https://x/3 path sh -s -- --three
EOF
SHARED_LOG="$TMP/shared-argv.log"
: > "$SHARED_LOG"
# A recording sh on PATH intercepts every row's interpreter.
SHARED_BIN="$TMP/shared-bin"
mkdir -p "$SHARED_BIN"
cat > "$SHARED_BIN/sh" <<'EOF'
#!/usr/bin/env bash
{
    printf 'argc=%d\n' "$#"
    for a in "$@"; do printf '[%s]\n' "$a"; done
} >> "$SHARED_LOG"
EOF
chmod +x "$SHARED_BIN/sh"
SHARED_LOG="$SHARED_LOG" HOME="$TMP/shared-home" PATH="$SHARED_BIN:/usr/bin:/bin" \
    OFFICIAL_INSTALLERS_CONF="$TMP/shared-argv.conf" bash -c '
    source "$1/_scripts/common.sh"
    source "$1/_scripts/provision.sh"
    source "$1/_install/install-by-curl.sh"
    fetch() { :; }
    official_install_manifest
' _ "$ROOT" >"$TMP/shared-argv.out" 2>&1 \
    || { cat "$TMP/shared-argv.out"; fail "the shared-interpreter run must succeed"; }
cat > "$TMP/shared-argv.expected" <<'EOF'
argc=3
[-s]
[--]
[--one]
argc=0
argc=3
[-s]
[--]
[--three]
EOF
diff -u "$TMP/shared-argv.expected" "$SHARED_LOG" > "$TMP/shared-argv.diff" \
    || { cat "$TMP/shared-argv.diff"; fail "rows sharing an interpreter must keep their own argv"; }

# ── prompt policy (y/n) ─────────────────────────────────────────
PROMPT_MOCK="$TMP/prompt-bin"
PROMPT_HOME="$TMP/prompt-home"
PROMPT_LOG="$TMP/prompt.log"
mkdir -p "$PROMPT_MOCK" "$PROMPT_HOME"
make_mock_curl "$PROMPT_MOCK"
cat >> "$PROMPT_MOCK/curl" <<'EOF'
printf 'DOWNLOAD\n' >> "$PROMPT_LOG"
printf '#!/bin/sh\nprintf "INTERPRETER\\n" >> "$PROMPT_LOG"\n' > "$dest"
EOF
chmod +x "$PROMPT_MOCK/curl"
cat > "$TMP/prompt.conf" <<'EOF'
y auto https://x/auto path sh
n opt  https://x/opt  path sh
EOF

# n rows: skipped non-interactively, installed with -y, skipped on "n", installed on "y".
prompt_run() {
    local reply="$1" assume="$2"
    : > "$PROMPT_LOG"
    HOME="$PROMPT_HOME" PATH="$PROMPT_MOCK:/usr/bin:/bin" PROMPT_LOG="$PROMPT_LOG" \
        OFFICIAL_INSTALLERS_CONF="$TMP/prompt.conf" bash -c '
        source "$1/_scripts/common.sh"
        source "$1/_scripts/provision.sh"
        source "$1/_install/install-by-curl.sh"
        official_install_manifest "$2"
    ' _ "$ROOT" "$assume" <<<"$reply" >/dev/null 2>&1
}

# Non-interactive: y installs, n skips.
prompt_run "" 0 || exit 1
grep -q 'DOWNLOAD' "$PROMPT_LOG" || fail "the y row must install non-interactively"

# -y answers the n row too.
DOTFILES_NON_INTERACTIVE=1 prompt_run "" 1 \
    || fail "the channel must succeed with -y"
[[ "$(grep -c DOWNLOAD "$PROMPT_LOG")" == 2 ]] \
    || fail "-y must install the n row as well"

# Declining n leaves only the y row installed.
prompt_run "n" 0 || fail "declining a prompt must not fail the channel"
[[ "$(grep -c DOWNLOAD "$PROMPT_LOG")" == 1 ]] \
    || fail "answering n must skip the n row"

# Accepting n installs both.
prompt_run "y" 0 || fail "answering y must install"
[[ "$(grep -c DOWNLOAD "$PROMPT_LOG")" == 2 ]] \
    || fail "answering y must install the n row"

# ── pre-flight interpreter check ──────────────────────────────────
INT_MOCK="$TMP/int-bin"
INT_HOME="$TMP/int-home"
INT_LOG="$TMP/int.log"
mkdir -p "$INT_MOCK" "$INT_HOME"
make_mock_curl "$INT_MOCK"
cat >> "$INT_MOCK/curl" <<'EOF'
printf 'DOWNLOAD\n' >> "$INT_LOG"
printf '#!/bin/sh\nexit 0\n' > "$dest"
EOF
chmod +x "$INT_MOCK/curl"
cat > "$TMP/int.conf" <<'EOF'
y ok  https://x/ok  path sh
y bad https://x/bad path no-such-interpreter-xyz
EOF
: > "$INT_LOG"
if INT_LOG="$INT_LOG" HOME="$INT_HOME" PATH="$INT_MOCK:/usr/bin:/bin" \
    OFFICIAL_INSTALLERS_CONF="$TMP/int.conf" bash -c '
    source "$1/_scripts/common.sh"
    source "$1/_scripts/provision.sh"
    source "$1/_install/install-by-curl.sh"
    official_install_manifest
' _ "$ROOT" >"$TMP/int.out" 2>&1; then
    fail "a missing interpreter must fail the channel before any download"
fi
[[ ! -s "$INT_LOG" ]] \
    || fail "a missing interpreter must be detected before the first download"
grep -q 'interpreter not found' "$TMP/int.out" \
    || fail "a missing interpreter must be reported"

# An installed row needs no interpreter.
mkdir -p "$INT_HOME/.local/bin"
printf '#!/bin/sh\n' > "$INT_HOME/.local/bin/already"
chmod +x "$INT_HOME/.local/bin/already"
cat > "$TMP/int-installed.conf" <<'EOF'
y already https://x/already path no-such-interpreter-xyz
EOF
: > "$INT_LOG"
INT_LOG="$INT_LOG" HOME="$INT_HOME" PATH="$INT_MOCK:/usr/bin:/bin" \
    OFFICIAL_INSTALLERS_CONF="$TMP/int-installed.conf" bash -c '
    source "$1/_scripts/common.sh"
    source "$1/_scripts/provision.sh"
    source "$1/_install/install-by-curl.sh"
    official_install_manifest
' _ "$ROOT" >"$TMP/int-installed.out" 2>&1 \
    || fail "an installed row must not be blocked by a missing interpreter"
[[ ! -s "$INT_LOG" ]] || fail "an installed row must not download"

# A directory at the detect seat is not an installed tool, even when it is +x.
DIR_HOME="$TMP/dir-seat-home"
mkdir -p "$DIR_HOME/.local/bin/adir"
chmod +x "$DIR_HOME/.local/bin/adir"
cat > "$TMP/dir-seat.conf" <<'EOF'
y adir https://x/adir path sh
EOF
: > "$INT_LOG"
INT_LOG="$INT_LOG" HOME="$DIR_HOME" PATH="$INT_MOCK:/usr/bin:/bin" \
    OFFICIAL_INSTALLERS_CONF="$TMP/dir-seat.conf" bash -c '
    source "$1/_scripts/common.sh"
    source "$1/_scripts/provision.sh"
    source "$1/_install/install-by-curl.sh"
    official_install_manifest
' _ "$ROOT" >"$TMP/dir-seat.out" 2>&1 \
    || { cat "$TMP/dir-seat.out"; fail "a directory at the detect seat must not block the install"; }
grep -q 'DOWNLOAD' "$INT_LOG" \
    || fail "a directory at the detect seat must not read as installed"

# An n row skipped non-interactively needs no interpreter...
cat > "$TMP/int-prompt.conf" <<'EOF'
n optional https://x/optional path no-such-interpreter-xyz
EOF
: > "$INT_LOG"
INT_LOG="$INT_LOG" HOME="$INT_HOME" PATH="$INT_MOCK:/usr/bin:/bin" \
    DOTFILES_NON_INTERACTIVE=1 OFFICIAL_INSTALLERS_CONF="$TMP/int-prompt.conf" \
    bash -c '
    source "$1/_scripts/common.sh"
    source "$1/_scripts/provision.sh"
    source "$1/_install/install-by-curl.sh"
    official_install_manifest
' _ "$ROOT" >"$TMP/int-prompt-skip.out" 2>&1 \
    || fail "a skipped n row must not need its interpreter"
[[ ! -s "$INT_LOG" ]] || fail "a skipped n row must not download"
! grep -q 'interpreter not found' "$TMP/int-prompt-skip.out" \
    || fail "a skipped n row must not report a missing interpreter"

# ...but once approved (-y), it surfaces before any download.
: > "$INT_LOG"
if INT_LOG="$INT_LOG" HOME="$INT_HOME" PATH="$INT_MOCK:/usr/bin:/bin" \
    OFFICIAL_INSTALLERS_CONF="$TMP/int-prompt.conf" \
    bash -c '
    source "$1/_scripts/common.sh"
    source "$1/_scripts/provision.sh"
    source "$1/_install/install-by-curl.sh"
    official_install_manifest 1
' _ "$ROOT" >"$TMP/int-prompt-approved.out" 2>&1; then
    fail "an approved n row with a missing interpreter must fail"
fi
[[ ! -s "$INT_LOG" ]] || fail "an approved n row must not download when its interpreter is missing"
grep -q 'interpreter not found' "$TMP/int-prompt-approved.out" \
    || fail "an approved n row must report the missing interpreter"

# official_install_script runs left of `|| rc=1`, where bash disables -e, so mktemp is
# checked explicitly.
MKTEMP_FAIL_HOME="$TMP/mktemp-fail-home"
mkdir -p "$MKTEMP_FAIL_HOME"
if HOME="$MKTEMP_FAIL_HOME" PATH="$MOCK_BIN:/usr/bin:/bin" \
    TMPDIR="$TMP/does-not-exist" \
    bash -c '
    source "$1/_scripts/provision.sh"
    source "$1/_scripts/common.sh"
    source "$1/_install/install-by-curl.sh"
    fetch() { printf "FETCH_CALLED\n"; }
    official_install_script fnm https://x/1 sh || rc=1
    exit "${rc:-0}"
' _ "$ROOT" >"$TMP/mktemp-fail.out" 2>&1; then
    fail "a missing temp dir must fail official_install_script"
fi
grep -q 'FETCH_CALLED' "$TMP/mktemp-fail.out" \
    && fail "no download may start when the temp file cannot be created"
grep -q 'cannot create a temp file' "$TMP/mktemp-fail.out" \
    || fail "a missing temp dir must be reported"

# ── interrupted run ──────────────────────────────────────────────
# A run killed mid-flight must not leave its installer script behind. The
# installer runs in its own session so SIGTERM reaches the whole process group,
# as Ctrl-C or a terminal hangup would.
SLOW_MOCK="$TMP/slow-bin"
SLOW_HOME="$TMP/slow-home"
SLOW_TMP="$TMP/slow-tmp"
SLOW_READY="$TMP/slow-ready"
mkdir -p "$SLOW_MOCK" "$SLOW_HOME" "$SLOW_TMP"
make_mock_curl "$SLOW_MOCK"
cat >> "$SLOW_MOCK/curl" <<'EOF'
{
    printf '#!/bin/sh\n'
    printf 'touch "%s"\n' "$SLOW_READY"
    printf 'sleep 30\n'
} > "$dest"
EOF
chmod +x "$SLOW_MOCK/curl"
cat > "$TMP/slow.conf" <<'EOF'
y slow https://x/slow path sh
EOF
command -v python3 >/dev/null 2>&1 \
    || { echo "python3 is required by the interrupted-run test" >&2; exit 1; }
SLOW_MOCK="$SLOW_MOCK" SLOW_HOME="$SLOW_HOME" SLOW_TMP="$SLOW_TMP" \
SLOW_READY="$SLOW_READY" ROOT="$ROOT" OFFICIAL_INSTALLERS_CONF="$TMP/slow.conf" python3 - <<'PY'
import os, signal, subprocess, sys, time

root = os.environ["ROOT"]
slow_tmp = os.environ["SLOW_TMP"]
ready = os.environ["SLOW_READY"]
env = {
    "HOME": os.environ["SLOW_HOME"],
    "PATH": os.environ["SLOW_MOCK"] + ":/usr/bin:/bin",
    "TMPDIR": slow_tmp,
    "SLOW_READY": ready,
    "OFFICIAL_INSTALLERS_CONF": os.environ["OFFICIAL_INSTALLERS_CONF"],
}


def temp_files():
    return [f for f in os.listdir(slow_tmp) if f.startswith("install-by-curl.")]


def reap_group(proc):
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    proc.wait(timeout=5)


with open(os.path.join(slow_tmp, os.pardir, "curl-sig.out"), "w") as log:
    proc = subprocess.Popen(
        ["bash", os.path.join(root, "_install", "install-by-curl.sh")],
        cwd=slow_tmp,
        env=env,
        start_new_session=True,
        stdout=log,
        stderr=subprocess.STDOUT,
    )
try:
    deadline = time.time() + 5
    while not os.path.exists(ready) and time.time() < deadline:
        time.sleep(0.1)
    if not os.path.exists(ready):
        sys.exit("FAIL: the installer must reach its waiting state before the signal")
    if not temp_files():
        sys.exit("FAIL: the temp file must exist while the installer is running")

    os.killpg(proc.pid, signal.SIGTERM)
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        sys.exit("FAIL: the interrupted run must terminate on SIGTERM")
    if proc.returncode == 0:
        sys.exit("FAIL: an interrupted run must not exit cleanly")

    deadline = time.time() + 5
    while temp_files() and time.time() < deadline:
        time.sleep(0.1)
    if temp_files():
        sys.exit("FAIL: an interrupted run must not leave its temp file behind")
finally:
    reap_group(proc)

# reap_group must also clear a group whose outermost process already exited.
stub = os.path.join(slow_tmp, "early-exit.sh")
with open(stub, "w") as f:
    f.write("#!/usr/bin/env bash\nsleep 30 &\nexit 3\n")
os.chmod(stub, 0o755)
p2 = subprocess.Popen(["bash", stub], start_new_session=True,
                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
p2.wait(timeout=5)
reap_group(p2)
deadline = time.time() + 5
while time.time() < deadline:
    try:
        os.killpg(p2.pid, 0)
    except ProcessLookupError:
        break
    time.sleep(0.1)
else:
    sys.exit("FAIL: group cleanup must not depend on the outermost process being alive")
PY

echo "PASS curl channel tests"
