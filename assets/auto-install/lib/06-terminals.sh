#!/usr/bin/env bash
# Copyright (c) 2025 Michael Matta
# Homepage: https://github.com/Michael-Matta1/zsh-edit-select
#
# auto-install module: Terminal configuration orchestration
# Part of the zsh-edit-select auto-installer.
# Loaded by assets/auto-install/install.sh -- do not run directly.
# shellcheck shell=bash
# shellcheck disable=SC2034

# Sourcing guard -- prevent re-declaration errors if sourced more than once.
[[ -n "${_ZES_MOD_TERMINALS_LOADED:-}" ]] && return 0
readonly _ZES_MOD_TERMINALS_LOADED=1

# ── Terminal selection (--terminals / ZES_TERMINALS) ───────────────────────
readonly _ZES_SELECTABLE_TERMINALS="kitty alacritty wezterm foot konsole iterm2 ghostty vscode windows-terminal"

# Parse a comma-separated terminal list into TERMINALS_REQUESTED.
# Unknown names are an error; duplicates are dropped; order is kept.
_zes_parse_terminals_list() {
    local raw="$1"
    local item existing
    local -a items=()

    TERMINALS_REQUESTED=()
    IFS=',' read -r -a items <<<"$raw"

    for item in "${items[@]}"; do
        item="${item#"${item%%[![:space:]]*}"}"
        item="${item%"${item##*[![:space:]]}"}"
        item="$(printf '%s' "$item" | tr '[:upper:]' '[:lower:]')"
        [[ -z "$item" ]] && continue

        case " $_ZES_SELECTABLE_TERMINALS " in
        *" $item "*) ;;
        *)
            print_error "Unknown terminal: $item"
            echo "Valid values: ${_ZES_SELECTABLE_TERMINALS// /, }"
            TERMINALS_REQUESTED=()
            return 1
            ;;
        esac

        for existing in "${TERMINALS_REQUESTED[@]}"; do
            [[ "$existing" == "$item" ]] && continue 2
        done
        TERMINALS_REQUESTED+=("$item")
    done

    if [[ ${#TERMINALS_REQUESTED[@]} -eq 0 ]]; then
        print_error "--terminals requires at least one terminal"
        echo "Valid values: ${_ZES_SELECTABLE_TERMINALS// /, }"
        return 1
    fi
}

# One machine-readable line per terminal: "terminal <name>: <status>".
_zes_emit_terminal_status() {
    local terminal="$1"
    local status="$2"

    printf 'terminal %s: %s\n' "$terminal" "$status"
    if [[ "$status" == "failed" ]]; then
        TERMINAL_STATUS_FAILURES=$((TERMINAL_STATUS_FAILURES + 1))
    fi
    return 0
}

# ── Ghostty: keybinds live in a machine-local include file ─────────────────
# Written to <config dir>/ghostty.local between markers; the main Ghostty
# config only gets one `config-file = ?...` import line.
readonly _ZES_GHOSTTY_BLOCK_BEGIN="# >>> Zsh Edit-Select >>>"
readonly _ZES_GHOSTTY_BLOCK_END="# <<< Zsh Edit-Select <<<"

_zes_ghostty_local_path() {
    printf '%s' "${XDG_CONFIG_HOME:-$HOME/.config}/ghostty.local"
}

_zes_ghostty_main_config_path() {
    printf '%s' "${XDG_CONFIG_HOME:-$HOME/.config}/ghostty/config"
}

# Print FILE without our block (markers included). Needs both markers.
_zes_ghostty_strip_block() {
    awk -v b="$_ZES_GHOSTTY_BLOCK_BEGIN" -v e="$_ZES_GHOSTTY_BLOCK_END" '
        $0 == b { skip = 1; next }
        $0 == e { skip = 0; next }
        !skip { print }
    ' "$1"
}

# Print our block of FILE (markers included).
_zes_ghostty_extract_block() {
    awk -v b="$_ZES_GHOSTTY_BLOCK_BEGIN" -v e="$_ZES_GHOSTTY_BLOCK_END" '
        $0 == b { inblock = 1 }
        inblock { print }
        $0 == e { inblock = 0 }
    ' "$1"
}

# Succeed when FILE has both markers, begin first. Fail with a message if only
# one marker is present, so a half block is never silently extended or removed.
_zes_ghostty_block_state() {
    local file="$1"
    local has_begin=0 has_end=0

    [[ -f "$file" ]] || return 1
    grep -qxF "$_ZES_GHOSTTY_BLOCK_BEGIN" "$file" 2>/dev/null && has_begin=1
    grep -qxF "$_ZES_GHOSTTY_BLOCK_END" "$file" 2>/dev/null && has_end=1

    if [[ $has_begin -eq 1 && $has_end -eq 1 ]]; then
        return 0
    fi
    if [[ $has_begin -eq 1 || $has_end -eq 1 ]]; then
        print_error "Unbalanced Zsh Edit-Select markers in $file; fix or remove them by hand"
        return 2
    fi
    return 1
}

# Make sure the main Ghostty config imports the local file (once).
# Prints "added" or "present" on stdout.
_zes_ghostty_ensure_import() {
    local main_config local_config reference
    main_config="$(_zes_ghostty_main_config_path)"
    local_config="$(_zes_ghostty_local_path)"

    if [[ -f "$main_config" ]] &&
        grep -Eq '^[[:space:]]*config-file[[:space:]]*=.*ghostty\.local' "$main_config" 2>/dev/null; then
        echo "present"
        return 0
    fi

    if ! mkdir -p "$(dirname "$main_config")" 2>/dev/null; then
        print_error "Failed to create Ghostty config directory: $(dirname "$main_config")" >&2
        return 1
    fi
    [[ -f "$main_config" ]] || : >"$main_config"
    backup_config "$main_config" >&2

    reference="$local_config"
    # Ghostty expands a literal leading "~/" itself, so keep it unexpanded.
    # shellcheck disable=SC2088
    [[ "$reference" == "$HOME/"* ]] && reference="~/${reference#"$HOME"/}"

    local last_byte=""
    [[ -s "$main_config" ]] && last_byte="$(tail -c1 "$main_config")"

    {
        [[ -n "$last_byte" ]] && echo ""
        echo ""
        echo "# zsh-edit-select: machine-local keybinds"
        echo "config-file = ?$reference"
    } >>"$main_config" || return 1

    echo "added"
}

# Write the given config lines as our block into ghostty.local and make sure
# the main config imports it. Sets ZES_LAST_TERMINAL_STATUS to configured or
# unchanged. Rewrites the file atomically; an existing block is replaced.
_zes_ghostty_install_block() {
    local local_config new_block existing_block stripped tmp line import_state
    local block_state=0
    local_config="$(_zes_ghostty_local_path)"

    if ! mkdir -p "$(dirname "$local_config")" 2>/dev/null; then
        print_error "Failed to create directory for $local_config"
        return 1
    fi

    new_block="$_ZES_GHOSTTY_BLOCK_BEGIN"
    for line in "$@"; do
        new_block+=$'\n'"$line"
    done
    new_block+=$'\n'"$_ZES_GHOSTTY_BLOCK_END"

    _zes_ghostty_block_state "$local_config" || block_state=$?
    if [[ $block_state -eq 2 ]]; then
        return 1
    fi

    existing_block=""
    [[ $block_state -eq 0 ]] && existing_block="$(_zes_ghostty_extract_block "$local_config")"

    local block_changed=0
    if [[ "$existing_block" != "$new_block" ]]; then
        block_changed=1
        [[ -f "$local_config" ]] && backup_config "$local_config"

        stripped=""
        [[ $block_state -eq 0 ]] && stripped="$(_zes_ghostty_strip_block "$local_config")"
        [[ $block_state -ne 0 && -f "$local_config" ]] && stripped="$(cat "$local_config")"

        tmp="$(mktemp "${local_config}.XXXXXX")" || {
            print_error "Failed to create a temporary file next to $local_config"
            return 1
        }
        {
            [[ -n "$stripped" ]] && printf '%s\n\n' "$stripped"
            printf '%s\n' "$new_block"
        } >"$tmp" && mv "$tmp" "$local_config" || {
            rm -f "$tmp"
            print_error "Failed to write $local_config"
            return 1
        }
    fi

    import_state="$(_zes_ghostty_ensure_import)" || return 1

    if [[ $block_changed -eq 1 || "$import_state" == "added" ]]; then
        ZES_LAST_TERMINAL_STATUS="configured"
    else
        ZES_LAST_TERMINAL_STATUS="unchanged"
    fi
}

_zes_ghostty_report_result() {
    local local_config
    local_config="$(_zes_ghostty_local_path)"

    if [[ "$ZES_LAST_TERMINAL_STATUS" == "unchanged" ]]; then
        print_info "Ghostty already fully configured for zsh-edit-select ($local_config)"
    else
        print_success "Ghostty configured successfully ($local_config)" "ghostty_config"
        print_info "Restart Ghostty completely for the keybinds to take effect."
    fi
}

# Remove our block from ghostty.local. The file and the import stay.
_zes_ghostty_remove_block() {
    local local_config tmp stripped block_state=0
    local_config="$(_zes_ghostty_local_path)"

    _zes_ghostty_block_state "$local_config" || block_state=$?
    [[ $block_state -eq 1 ]] && return 0
    [[ $block_state -eq 2 ]] && return 1

    backup_config "$local_config"
    stripped="$(_zes_ghostty_strip_block "$local_config")"
    tmp="$(mktemp "${local_config}.XXXXXX")" || return 1
    {
        [[ -n "$stripped" ]] && printf '%s\n' "$stripped"
        true
    } >"$tmp" && mv "$tmp" "$local_config" || {
        rm -f "$tmp"
        return 1
    }
}

_zes_call_terminal_handler() {
    local handler="$1"

    if declare -f "$handler" >/dev/null 2>&1; then
        "$handler"
        return $?
    fi

    print_warning "Terminal handler is unavailable: $handler"
    return 1
}

_zes_record_selected_terminal() {
    local terminal="$1"
    local existing

    [[ -z "$terminal" ]] && return 0

    for existing in "${TERMINALS_SELECTED_FOR_CONFIG[@]}"; do
        [[ "$existing" == "$terminal" ]] && return 0
    done

    TERMINALS_SELECTED_FOR_CONFIG+=("$terminal")
}

_zes_configure_terminal_for_os() {
    local terminal="$1"

    case "$terminal" in
    kitty)
        if [[ "$DETECTED_OS" == "macos" ]]; then
            _zes_call_terminal_handler configure_kitty_macos
        else
            _zes_call_terminal_handler configure_kitty
        fi
        ;;
    alacritty)
        if [[ "$DETECTED_OS" == "macos" ]]; then
            _zes_call_terminal_handler configure_alacritty_macos
        else
            _zes_call_terminal_handler configure_alacritty
        fi
        ;;
    wezterm)
        if [[ "$DETECTED_OS" == "macos" ]]; then
            _zes_call_terminal_handler configure_wezterm_macos
        else
            _zes_call_terminal_handler configure_wezterm
        fi
        ;;
    foot)
        if [[ "$DETECTED_OS" == "macos" ]]; then
            print_info "Foot is Linux-only; skipping on macOS."
            ZES_LAST_TERMINAL_STATUS="skipped"
            return 0
        fi
        _zes_call_terminal_handler configure_foot
        ;;
    konsole)
        if [[ "$DETECTED_OS" != "linux" ]]; then
            print_info "Konsole profile configuration is supported on native Linux only; skipping."
            ZES_LAST_TERMINAL_STATUS="skipped"
            return 0
        fi
        if ! _zes_call_terminal_handler configure_konsole; then
            FAILED_STEPS["konsole_config"]="Konsole profile, keytab, or shortcut configuration failed"
            return 1
        fi
        ;;
    ghostty)
        if [[ "$DETECTED_OS" == "macos" ]]; then
            _zes_call_terminal_handler configure_ghostty_macos
        else
            _zes_call_terminal_handler configure_ghostty
        fi
        ;;
    iterm2)
        if [[ "$DETECTED_OS" == "macos" ]]; then
            _zes_call_terminal_handler configure_iterm2_macos
        else
            print_info "iTerm2 configuration is only available on macOS."
            ZES_LAST_TERMINAL_STATUS="skipped"
        fi
        ;;
    vscode)
        _zes_call_terminal_handler configure_vscode
        ;;
    windows-terminal)
        _zes_call_terminal_handler configure_windows_terminal
        ;;
    *)
        print_warning "No automated terminal handler for: $terminal"
        return 1
        ;;
    esac
}

# Configure one terminal and report "terminal <name>: <status>". A handler can
# set ZES_LAST_TERMINAL_STATUS (configured, unchanged or skipped); otherwise a
# successful handler counts as configured and a failing one as failed.
_zes_configure_terminal_reported() {
    local terminal="$1"
    local rc=0
    local status

    ZES_LAST_TERMINAL_STATUS=""
    _zes_configure_terminal_for_os "$terminal" || rc=$?

    status="$ZES_LAST_TERMINAL_STATUS"
    if [[ $rc -ne 0 ]]; then
        status="failed"
    elif [[ -z "$status" ]]; then
        status="configured"
    fi

    _zes_emit_terminal_status "$terminal" "$status"
    return $rc
}

configure_terminals() {
    # Track only terminals the user actually chose to configure in this run.
    TERMINALS_SELECTED_FOR_CONFIG=()

    # An explicit list (--terminals / ZES_TERMINALS) replaces detection and the
    # menu: exactly these terminals are configured, detected or not.
    if [[ ${#TERMINALS_REQUESTED[@]} -gt 0 ]]; then
        local requested
        print_info "Configuring the requested terminals: ${TERMINALS_REQUESTED[*]}"
        for requested in "${TERMINALS_REQUESTED[@]}"; do
            _zes_record_selected_terminal "$requested"
            _zes_configure_terminal_reported "$requested" || true
        done
        return 0
    fi

    if [[ ${#DETECTED_TERMINALS[@]} -eq 0 ]]; then
        print_info "No terminals to configure"
        return
    fi

    local -a selectable_terminals=()
    local -a ignored_terminals=()
    local -a manual_terminals=()
    local terminal

    for terminal in "${DETECTED_TERMINALS[@]}"; do
        case "$terminal" in
        kitty | alacritty | wezterm | foot | konsole | iterm2 | ghostty | vscode | windows-terminal)
            selectable_terminals+=("$terminal")
            ;;
        gnome-terminal | xfce4-terminal | terminator | tilix)
            ignored_terminals+=("$terminal")
            ;;
        *)
            manual_terminals+=("$terminal")
            ;;
        esac
    done

    if [[ ${#manual_terminals[@]} -gt 0 ]]; then
        print_info "Detected terminals that may require manual configuration:"
        for terminal in "${manual_terminals[@]}"; do
            print_substep "$terminal (see README.md)"
        done
    fi

    if [[ ${#ignored_terminals[@]} -gt 0 ]]; then
        print_info "Ignoring non-configurable terminals for this step:"
        for terminal in "${ignored_terminals[@]}"; do
            print_substep "$terminal"
        done
    fi

    if [[ ${#selectable_terminals[@]} -eq 0 ]]; then
        print_info "No configurable terminals were detected for this installer step."
        return
    fi

    # In non-interactive mode, configure every supported detected terminal.
    if [[ $NON_INTERACTIVE -eq 1 ]]; then
        print_info "Non-interactive mode: configuring all supported detected terminals."
        for terminal in "${selectable_terminals[@]}"; do
            _zes_record_selected_terminal "$terminal"
            _zes_configure_terminal_reported "$terminal" || true
        done
        return
    fi

    local -a pending_terminals=("${selectable_terminals[@]}")

    while true; do
        if [[ ${#pending_terminals[@]} -eq 0 ]]; then
            print_success "All selected terminal configurations have been completed." "terminals_config"
            break
        fi

        local -a menu_options=()
        local -a option_terminals=()

        for terminal in "${pending_terminals[@]}"; do
            case "$terminal" in
            kitty) menu_options+=("Kitty") ;;
            alacritty) menu_options+=("Alacritty") ;;
            wezterm) menu_options+=("WezTerm") ;;
            foot) menu_options+=("Foot") ;;
            konsole) menu_options+=("Konsole") ;;
            iterm2) menu_options+=("iTerm2") ;;
            ghostty) menu_options+=("Ghostty") ;;
            vscode) menu_options+=("VS Code (Integrated Terminal)") ;;
            windows-terminal) menu_options+=("Windows Terminal (WSL)") ;;
            *) menu_options+=("$terminal") ;;
            esac
            option_terminals+=("$terminal")
        done

        menu_options+=("Configure all listed terminals")
        menu_options+=("Finish terminal configuration and continue installation")

        ask_choice "Select a terminal configuration action:" "${menu_options[@]}"
        local choice="$CHOICE_RESULT"
        local first_terminal_index=1
        local configure_all_index=$(( ${#option_terminals[@]} + 1 ))
        local finish_index=$(( ${#option_terminals[@]} + 2 ))

        if [[ "$choice" -eq "$configure_all_index" ]]; then
            for terminal in "${pending_terminals[@]}"; do
                _zes_record_selected_terminal "$terminal"
                _zes_configure_terminal_reported "$terminal" || true
            done
            pending_terminals=()
            continue
        fi

        if [[ "$choice" -eq "$finish_index" ]]; then
            print_info "Terminal configuration step completed."
            break
        fi

        local selected_terminal_index=$((choice - first_terminal_index))
        local selected_terminal="${option_terminals[$selected_terminal_index]}"
        _zes_record_selected_terminal "$selected_terminal"
        _zes_configure_terminal_reported "$selected_terminal" || true

        local -a next_pending=()
        local t
        for t in "${pending_terminals[@]}"; do
            [[ "$t" == "$selected_terminal" ]] && continue
            next_pending+=("$t")
        done
        pending_terminals=("${next_pending[@]}")

        if [[ ${#pending_terminals[@]} -gt 0 ]]; then
            if ! ask_yes_no "Would you like to configure another detected terminal?" "y"; then
                print_info "Terminal configuration step completed."
                break
            fi
        fi
    done
}


backup_config() {
    backup_file "$1"
}
