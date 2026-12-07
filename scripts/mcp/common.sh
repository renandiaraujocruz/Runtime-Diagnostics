#!/usr/bin/env bash
# Shared by install.sh and connection.sh: paths and MCP server registration in Claude Code,
# VS Code (GitHub Copilot) and Copilot CLI. Load with: source scripts/mcp/common.sh

export LC_ALL=C.UTF-8
SKILL_NAME=runtime-diagnostics
CONFIG_DIR="${RUNTIME_DIAGNOSTICS_CONFIG:-$HOME/.config/runtime-diagnostics}"
CONNECTIONS_DIR="$CONFIG_DIR/connections"
MCP_PREFIX="${RUNTIME_DIAGNOSTICS_MCP_PREFIX:-db-}"

on_windows() { [[ "$(uname -s)" == MINGW* || "$(uname -s)" == MSYS* || "$(uname -s)" == CYGWIN* ]]; }
native_path() { if on_windows; then cygpath -w "$1"; else printf '%s' "$1"; fi; }
file_uri() { local p; p=$(if on_windows; then cygpath -m "$1"; else printf '%s' "$1"; fi); [[ "$p" == /* ]] && printf 'file://%s' "$p" || printf 'file:///%s' "$p"; }

vscode_file() {
    if on_windows; then printf '%s/Code/User/mcp.json' "$(cygpath -u "$APPDATA")"
    elif [ "$(uname -s)" = Darwin ]; then printf '%s/Library/Application Support/Code/User/mcp.json' "$HOME"
    else printf '%s/.config/Code/User/mcp.json' "$HOME"; fi
}
copilot_cli_file() { printf '%s/.copilot/mcp-config.json' "$HOME"; }

# Atomic JSON edit (creates the file if missing)
edit_json() { # file jq-filter [jq args...]
    local file="$1" filter="$2"; shift 2
    mkdir -p "$(dirname "$file")"; [ -s "$file" ] || echo '{}' > "$file"
    local tmp; tmp=$(mktemp)
    jq "$@" "$filter" "$file" > "$tmp" && mv "$tmp" "$file"
}

claude_settings_file() { printf '%s/.claude/settings.json' "$HOME"; }

# register_mcp <name> <stdio-json> [allowed] [blocked]
#   json: {"command":..., "args":[...], "env":{...}}
#   allowed: tools enabled in Copilot CLI, comma separated (default: all)
#   blocked: tools denied in Claude Code (permissions.deny), e.g. write_query,create_table
# Registers in every client found. CLIENTS (claude,vscode,copilot) restricts.
register_mcp() {
    local name="$1" spec="$2" allowed="${3:-*}" blocked="${4:-}" clients="${CLIENTS:-claude,vscode,copilot}" done_in=()
    jq -e '.command | type == "string"' <<<"$spec" >/dev/null 2>&1 || { echo "ERROR: invalid MCP definition for $name: $spec" >&2; return 1; }
    local deny; deny=$(jq -nc --arg n "$name" --arg b "$blocked" '$b | split(",") | map(select(. != "") | "mcp__" + $n + "__" + .)')
    if [[ ",$clients," == *,claude,* ]] && command -v claude >/dev/null 2>&1; then
        claude mcp remove --scope user "$name" >/dev/null 2>&1 || true
        if claude mcp add-json --scope user "$name" "$(jq -c '{type:"stdio"} + .' <<<"$spec")" >/dev/null; then
            done_in+=("Claude Code")
            [ "$deny" = "[]" ] || edit_json "$(claude_settings_file)" '.permissions.deny = (((.permissions.deny // []) + $r) | unique)' --argjson r "$deny"
        fi
    fi
    if [[ ",$clients," == *,vscode,* ]] && [ -d "$(dirname "$(vscode_file)")" ]; then
        edit_json "$(vscode_file)" '.servers[$n] = ({type:"stdio"} + $s)' --arg n "$name" --argjson s "$spec" && done_in+=("VS Code/Copilot")
        [ -z "$blocked" ] || echo "WARNING: in VS Code, untick $blocked of server $name under 'Configure tools' in the chat (mcp.json does not filter tools)." >&2
    fi
    if [[ ",$clients," == *,copilot,* ]] && [ -d "$HOME/.copilot" ]; then
        edit_json "$(copilot_cli_file)" '.mcpServers[$n] = ({type:"local", tools:($p | split(","))} + $s)' --arg n "$name" --arg p "$allowed" --argjson s "$spec" && done_in+=("Copilot CLI")
    fi
    if [ ${#done_in[@]} -eq 0 ]; then echo "WARNING: no client (Claude Code, VS Code, Copilot CLI) found to register $name" >&2
    else echo "MCP $name registered in: ${done_in[*]}"; fi
}

unregister_mcp() {
    local name="$1"
    command -v claude >/dev/null 2>&1 && claude mcp remove --scope user "$name" >/dev/null 2>&1 || true
    [ -s "$(claude_settings_file)" ] && edit_json "$(claude_settings_file)" \
        'if .permissions.deny then .permissions.deny |= map(select(startswith("mcp__" + $n + "__") | not)) else . end' --arg n "$name" || true
    [ -s "$(vscode_file)" ] && edit_json "$(vscode_file)" 'del(.servers[$n])' --arg n "$name" || true
    [ -s "$(copilot_cli_file)" ] && edit_json "$(copilot_cli_file)" 'del(.mcpServers[$n])' --arg n "$name" || true
}

# Command to run a .cmd/.exe from PATH: on Windows MCP clients do not go through a shell.
# Arguments go through jq's input (one per line): with --args, values such as "-y" would be read
# as jq's own options.
command_spec() { # prog args... -> JSON {command,args}
    local list
    list=$(printf '%s\n' "$@" | jq -R . | jq -sc .)
    if on_windows; then jq -nc --argjson a "$list" '{command:"cmd", args:(["/c"] + $a)}'
    else jq -nc --argjson a "$list" '{command:$a[0], args:$a[1:]}'; fi
}

restrict_file() { # makes the file readable by the current user only
    chmod 600 "$1" 2>/dev/null || true
    if on_windows; then icacls "$(cygpath -w "$1")" /inheritance:r /grant:r "$USERNAME:(R,W)" >/dev/null 2>&1 || true; fi
}
