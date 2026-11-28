#!/usr/bin/env bash
# Tests for the installer's terminal selection (--terminals / ZES_TERMINALS),
# per-terminal status lines, and the Ghostty ghostty.local block.
#
# Everything runs against a throwaway HOME; no real terminal config is touched.
# Run: bash assets/tests/test-install-terminals.sh

# shellcheck disable=SC2034
set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
INSTALLER="$TEST_DIR/../auto-install/install.sh"

FAILS=0
CHECKS=0

pass() { CHECKS=$((CHECKS + 1)); }
fail() {
    CHECKS=$((CHECKS + 1))
    FAILS=$((FAILS + 1))
    echo "FAIL: $1"
    [[ -n "${2:-}" ]] && printf '      %s\n' "$2"
}

assert_eq() { # desc expected actual
    if [[ "$2" == "$3" ]]; then pass; else fail "$1" "expected [$2], got [$3]"; fi
}

assert_contains() { # desc haystack needle
    if [[ "$2" == *"$3"* ]]; then pass; else fail "$1" "[$3] not found in: $2"; fi
}

assert_not_contains() { # desc haystack needle
    if [[ "$2" != *"$3"* ]]; then pass; else fail "$1" "[$3] unexpectedly found in: $2"; fi
}

new_home() {
    HOME="$(mktemp -d)"
    export HOME
    unset XDG_CONFIG_HOME
    CREATE_BACKUPS="n"
}

count_lines() { # file pattern
    grep -cE "$2" "$1" 2>/dev/null || true
}

# Load the installer's modules without running main (the file skips main when sourced).
# shellcheck disable=SC1090
source "$INSTALLER" --local >/dev/null 2>&1 || {
    echo "FAIL: could not source $INSTALLER"
    exit 1
}

LOCAL_CONFIG() { printf '%s' "$HOME/.config/ghostty.local"; }
MAIN_CONFIG() { printf '%s' "$HOME/.config/ghostty/config"; }

# ── --terminals list parsing ───────────────────────────────────────────────
_zes_parse_terminals_list "ghostty,kitty" >/dev/null
assert_eq "parses a plain list" "ghostty kitty" "${TERMINALS_REQUESTED[*]}"

_zes_parse_terminals_list " Ghostty , KITTY,ghostty ,," >/dev/null
assert_eq "trims, lowercases and drops duplicates" "ghostty kitty" "${TERMINALS_REQUESTED[*]}"

out="$(_zes_parse_terminals_list "ghostty,bogus" 2>&1)"
rc=$?
assert_eq "an unknown terminal is an error" "1" "$rc"
assert_contains "the error names the bad value" "$out" "bogus"
assert_contains "the error lists the valid values" "$out" "windows-terminal"

_zes_parse_terminals_list "ghostty,bogus" >/dev/null 2>&1
assert_eq "a failed parse leaves no partial selection" "0" "${#TERMINALS_REQUESTED[@]}"

_zes_parse_terminals_list " , " >/dev/null 2>&1
assert_eq "an empty list is an error" "1" "$?"

# ── Ghostty block: first run, second run, import ───────────────────────────
new_home
DETECTED_OS="linux"
USER_WANTS_REVERSED_COPY="n"

out="$(_zes_configure_terminal_reported ghostty 2>&1)"
assert_contains "first run reports configured" "$out" "terminal ghostty: configured"
assert_eq "keybinds go to ghostty.local" "1" "$(count_lines "$(LOCAL_CONFIG)" '^keybind = ctrl\+shift\+c=csi:67;6u$')"
assert_eq "the block is delimited by markers" "1" "$(count_lines "$(LOCAL_CONFIG)" '^# >>> Zsh Edit-Select >>>$')"
assert_eq "the import is added to the main config once" "1" "$(count_lines "$(MAIN_CONFIG)" '^config-file = \?~/\.config/ghostty\.local$')"
assert_eq "the main config gets no keybinds" "0" "$(count_lines "$(MAIN_CONFIG)" '^keybind')"

out="$(_zes_configure_terminal_reported ghostty 2>&1)"
assert_contains "second run reports unchanged" "$out" "terminal ghostty: unchanged"
assert_eq "second run keeps one block" "1" "$(count_lines "$(LOCAL_CONFIG)" '^# >>> Zsh Edit-Select >>>$')"
assert_eq "second run keeps one import" "1" "$(count_lines "$(MAIN_CONFIG)" 'ghostty\.local')"

# ── Ghostty block: existing content survives, changed block is replaced ────
new_home
DETECTED_OS="linux"
mkdir -p "$HOME/.config/ghostty"
printf 'font-size = 14\n' >"$(MAIN_CONFIG)"
printf '# my own keybinds\nkeybind = ctrl+t=new_tab\n' >"$(LOCAL_CONFIG)"

USER_WANTS_REVERSED_COPY="n"
_zes_configure_terminal_reported ghostty >/dev/null 2>&1
assert_eq "own lines in ghostty.local survive" "1" "$(count_lines "$(LOCAL_CONFIG)" '^keybind = ctrl\+t=new_tab$')"
assert_eq "own lines in the main config survive" "1" "$(count_lines "$(MAIN_CONFIG)" '^font-size = 14$')"

USER_WANTS_REVERSED_COPY="y"
out="$(_zes_configure_terminal_reported ghostty 2>&1)"
assert_contains "a changed block reports configured" "$out" "terminal ghostty: configured"
assert_eq "the changed block replaces the old one" "1" "$(count_lines "$(LOCAL_CONFIG)" '^# >>> Zsh Edit-Select >>>$')"
assert_eq "the reversed-copy keybind is written" "1" "$(count_lines "$(LOCAL_CONFIG)" '^keybind = ctrl\+c=csi:67;6u$')"
assert_eq "the old copy keybind is gone" "0" "$(count_lines "$(LOCAL_CONFIG)" '^keybind = ctrl\+shift\+c=csi:67;6u$')"
assert_eq "own lines still survive after a rewrite" "1" "$(count_lines "$(LOCAL_CONFIG)" '^keybind = ctrl\+t=new_tab$')"

# ── Ghostty block: macOS lines, cmd+c stays active ─────────────────────────
new_home
DETECTED_OS="macos"
out="$(_zes_configure_terminal_reported ghostty 2>&1)"
assert_contains "macOS run reports configured" "$out" "terminal ghostty: configured"
assert_eq "cmd+c is an active keybind" "1" "$(count_lines "$(LOCAL_CONFIG)" '^keybind = cmd\+c=csi:99;9u$')"
assert_eq "mouse integration is enabled" "1" "$(count_lines "$(LOCAL_CONFIG)" '^copy-on-select = clipboard$')"

# ── An existing import is respected ────────────────────────────────────────
new_home
DETECTED_OS="linux"
mkdir -p "$HOME/.config/ghostty"
printf 'config-file = ?~/.config/ghostty.local\n' >"$(MAIN_CONFIG)"
_zes_configure_terminal_reported ghostty >/dev/null 2>&1
assert_eq "an existing import is not duplicated" "1" "$(count_lines "$(MAIN_CONFIG)" 'ghostty\.local')"

# ── Removal: block goes, file and import stay ──────────────────────────────
new_home
DETECTED_OS="linux"
mkdir -p "$HOME/.config/ghostty"
printf 'keybind = ctrl+t=new_tab\n' >"$(LOCAL_CONFIG)"
_zes_configure_terminal_reported ghostty >/dev/null 2>&1
_zes_ghostty_remove_block
assert_eq "remove succeeds" "0" "$?"
assert_eq "the block is gone" "0" "$(count_lines "$(LOCAL_CONFIG)" 'Zsh Edit-Select')"
assert_eq "our keybinds are gone" "0" "$(count_lines "$(LOCAL_CONFIG)" 'csi:67;6u')"
assert_eq "own lines survive removal" "1" "$(count_lines "$(LOCAL_CONFIG)" '^keybind = ctrl\+t=new_tab$')"
assert_eq "the import stays after removal" "1" "$(count_lines "$(MAIN_CONFIG)" 'ghostty\.local')"

# ── Unbalanced markers are never touched ───────────────────────────────────
new_home
DETECTED_OS="linux"
mkdir -p "$HOME/.config"
printf '# >>> Zsh Edit-Select >>>\nkeybind = ctrl+t=new_tab\n' >"$(LOCAL_CONFIG)"
before="$(cat "$(LOCAL_CONFIG)")"
out="$(_zes_configure_terminal_reported ghostty 2>&1)"
assert_contains "an unbalanced block is reported as failed" "$out" "terminal ghostty: failed"
assert_eq "an unbalanced file is left as it was" "$before" "$(cat "$(LOCAL_CONFIG)")"

# ── Status lines for failure and skip ──────────────────────────────────────
TERMINAL_STATUS_FAILURES=0
out="$(_zes_configure_terminal_reported nosuchterminal 2>&1)"
assert_contains "an unhandled terminal is failed" "$out" "terminal nosuchterminal: failed"

TERMINAL_STATUS_FAILURES=0
_zes_configure_terminal_reported nosuchterminal >/dev/null 2>&1
assert_eq "a failed terminal is counted" "1" "$TERMINAL_STATUS_FAILURES"

DETECTED_OS="macos"
out="$(_zes_configure_terminal_reported foot 2>&1)"
assert_contains "foot on macOS is skipped" "$out" "terminal foot: skipped"

# ── configure_terminals with an explicit list ──────────────────────────────
new_home
DETECTED_OS="linux"
DETECTED_TERMINALS=()
TERMINALS_REQUESTED=(ghostty)
out="$(configure_terminals 2>&1)"
assert_contains "an explicit list works without detection" "$out" "terminal ghostty: configured"
assert_not_contains "no menu is shown for an explicit list" "$out" "Select a terminal configuration action"
TERMINALS_REQUESTED=()

# ── Command line: invalid values stop before anything is changed ───────────
new_home
out="$(bash "$INSTALLER" --local --mode integrate --non-interactive --terminals bogus 2>&1 </dev/null)"
rc=$?
assert_eq "an invalid --terminals value exits non-zero" "1" "$rc"
assert_contains "the CLI error names the value" "$out" "Unknown terminal: bogus"
assert_eq "an invalid run writes no Ghostty config" "no" "$([[ -e "$(LOCAL_CONFIG)" ]] && echo yes || echo no)"

out="$(ZES_TERMINALS=bogus bash "$INSTALLER" --local --mode integrate --non-interactive 2>&1 </dev/null)"
assert_eq "an invalid ZES_TERMINALS value exits non-zero" "1" "$?"

# ── Command line: a valid run end to end (throwaway HOME) ──────────────────
new_home
out="$(bash "$INSTALLER" --local --mode integrate --non-interactive --terminals ghostty 2>&1 </dev/null)"
assert_eq "a valid --terminals run exits zero" "0" "$?"
assert_contains "the CLI run reports ghostty" "$out" "terminal ghostty: configured"
assert_eq "the CLI run writes the block" "1" "$(count_lines "$(LOCAL_CONFIG)" '^# >>> Zsh Edit-Select >>>$')"

out="$(bash "$INSTALLER" --local --mode integrate --non-interactive --terminals ghostty 2>&1 </dev/null)"
assert_contains "a second CLI run reports unchanged" "$out" "terminal ghostty: unchanged"

new_home
out="$(ZES_TERMINALS=ghostty bash "$INSTALLER" --local --mode integrate --non-interactive 2>&1 </dev/null)"
assert_contains "ZES_TERMINALS selects the terminal" "$out" "terminal ghostty: configured"

new_home
out="$(ZES_TERMINALS=kitty bash "$INSTALLER" --local --mode integrate --non-interactive --terminals ghostty 2>&1 </dev/null)"
assert_contains "the flag wins over ZES_TERMINALS" "$out" "terminal ghostty: configured"
assert_not_contains "the flag replaces the env list" "$out" "terminal kitty:"

# A terminal that fails makes the run exit non-zero.
new_home
mkdir -p "$HOME/.config"
printf '# >>> Zsh Edit-Select >>>\nkeybind = ctrl+t=new_tab\n' >"$(LOCAL_CONFIG)"
out="$(bash "$INSTALLER" --local --mode integrate --non-interactive --terminals ghostty 2>&1 </dev/null)"
assert_eq "a failed terminal exits non-zero" "1" "$?"
assert_contains "the failed terminal is reported" "$out" "terminal ghostty: failed"

echo ""
if [[ $FAILS -eq 0 ]]; then
    echo "All $CHECKS checks passed."
    exit 0
fi
echo "$FAILS of $CHECKS checks failed."
exit 1
