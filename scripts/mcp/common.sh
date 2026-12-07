#!/usr/bin/env bash
# Shared by install.sh, connection.sh and launch.sh: paths, secrets in the system credential store and MCP
# server registration in Claude Code and GitHub Copilot (VS Code and Copilot CLI).
# Load with: source scripts/mcp/common.sh

export LC_ALL=C.UTF-8
SKILL_NAME=runtime-diagnostics
MCP_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CONFIG_DIR="${RUNTIME_DIAGNOSTICS_CONFIG:-$HOME/.config/runtime-diagnostics}"
CONNECTIONS_FILE="$CONFIG_DIR/connections.json"   # no secrets: those live in the credential store
DB_MCP_NAME="${RUNTIME_DIAGNOSTICS_MCP_NAME:-databases}"

on_windows() { [[ "$(uname -s)" == MINGW* || "$(uname -s)" == MSYS* || "$(uname -s)" == CYGWIN* ]]; }
native_path() { if on_windows; then cygpath -w "$1"; else printf '%s' "$1"; fi; }

# ---------- secrets: Windows Credential Manager, macOS Keychain, Linux Secret Service ----------
# Names: db:<connection>, grafana. The secret travels through stdin/stdout, never on a command line.
secret_backend() {
    if on_windows; then echo windows
    elif [ "$(uname -s)" = Darwin ]; then echo keychain
    elif command -v secret-tool >/dev/null 2>&1; then echo secret-service
    else echo none; fi
}
_ps_secrets() { powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$(cygpath -w "$MCP_DIR/secrets.ps1")" "$@"; }
_no_store() { echo "ERROR: no credential store: install libsecret-tools (secret-tool) and a Secret Service (GNOME Keyring, KeePassXC)" >&2; return 1; }
secret_set() { # name [user] < secret
    local name="$1" user="${2:-}" value
    IFS= read -r -d '' value || true; value="${value%$'\n'}"
    [ -n "$value" ] || { echo "ERROR: empty secret for $name" >&2; return 1; }
    case "$(secret_backend)" in
        windows) printf '%s' "$value" | _ps_secrets set "$name" "$user" ;;
        keychain) # security -i reads the command from stdin: the secret stays off the process list
            local q="${value//\\/\\\\}"; q="${q//\"/\\\"}"
            printf 'add-generic-password -U -s "%s" -a "%s" -l "%s" -w "%s"\n' "$SKILL_NAME:$name" "${user:-$name}" "$SKILL_NAME:$name" "$q" | security -i >/dev/null ;;
        secret-service) printf '%s' "$value" | secret-tool store --label="$SKILL_NAME:$name" service "$SKILL_NAME" account "$name" ;;
        *) _no_store ;;
    esac
}
secret_get() { # name -> stdout (status 1 when missing)
    case "$(secret_backend)" in
        windows) _ps_secrets get "$1" 2>/dev/null ;;
        keychain) security find-generic-password -s "$SKILL_NAME:$1" -w 2>/dev/null ;;
        secret-service) secret-tool lookup service "$SKILL_NAME" account "$1" 2>/dev/null ;;
        *) return 1 ;;
    esac
}
secret_remove() {
    case "$(secret_backend)" in
        windows) _ps_secrets remove "$1" ;;
        keychain) security delete-generic-password -s "$SKILL_NAME:$1" >/dev/null 2>&1 || true ;;
        secret-service) secret-tool clear service "$SKILL_NAME" account "$1" 2>/dev/null || true ;;
    esac
}
secret_exists() { secret_get "$1" >/dev/null; }

# Grafana token for the scripts: environment first, then the credential store
grafana_token() { if [ -n "${GRAFANA_SERVICE_ACCOUNT_TOKEN:-}" ]; then printf '%s' "$GRAFANA_SERVICE_ACCOUNT_TOKEN"; else secret_get grafana; fi; }

# ---------- MCP registration ----------
# GitHub Copilot (VS Code and Copilot CLI) reads user-level servers from $COPILOT_HOME/mcp-config.json
# (default ~/.copilot/mcp-config.json). The VS Code profile mcp.json belongs to the old "Local" mode: entries
# of this skill are removed from it so they do not show up twice.
copilot_file() { printf '%s/mcp-config.json' "${COPILOT_HOME:-$HOME/.copilot}"; }
legacy_vscode_file() {
    if on_windows; then printf '%s/Code/User/mcp.json' "$(cygpath -u "$APPDATA")"
    elif [ "$(uname -s)" = Darwin ]; then printf '%s/Library/Application Support/Code/User/mcp.json' "$HOME"
    else printf '%s/.config/Code/User/mcp.json' "$HOME"; fi
}
claude_settings_file() { printf '%s/.claude/settings.json' "$HOME"; }

# Atomic JSON edit (creates the file if missing)
edit_json() { # file jq-filter [jq args...]
    local file="$1" filter="$2"; shift 2
    mkdir -p "$(dirname "$file")"; [ -s "$file" ] || echo '{}' > "$file"
    local tmp; tmp=$(mktemp)
    jq "$@" "$filter" "$file" > "$tmp" && mv "$tmp" "$file"
}

# MCP command that goes through launch.sh/launch.ps1, which reads the secrets from the store
launch_spec() { # kind [args...] -> JSON {command,args}
    local list
    list=$(printf '%s\n' "$@" | jq -R . | jq -sc .)
    if on_windows; then
        local shell=powershell.exe; command -v pwsh.exe >/dev/null 2>&1 && shell=pwsh.exe
        jq -nc --arg s "$shell" --arg f "$(cygpath -w "$MCP_DIR/launch.ps1")" --argjson a "$list" \
            '{command:$s, args:(["-NoProfile","-NonInteractive","-ExecutionPolicy","Bypass","-File",$f] + $a)}'
    else jq -nc --arg f "$MCP_DIR/launch.sh" --argjson a "$list" '{command:"bash", args:([$f] + $a)}'; fi
}

# register_mcp <name> <stdio-json>   json: {"command":..., "args":[...], "env":{...}}
# CLIENTS (claude,copilot) restricts.
register_mcp() {
    local name="$1" spec="$2" clients="${CLIENTS:-claude,copilot}" done_in=()
    jq -e '.command | type == "string"' <<<"$spec" >/dev/null 2>&1 || { echo "ERROR: invalid MCP definition for $name: $spec" >&2; return 1; }
    if [[ ",$clients," == *,claude,* ]] && command -v claude >/dev/null 2>&1; then
        claude mcp remove --scope user "$name" >/dev/null 2>&1 || true
        claude mcp add-json --scope user "$name" "$(jq -c '{type:"stdio"} + .' <<<"$spec")" >/dev/null && done_in+=("Claude Code")
    fi
    if [[ ",$clients," == *,copilot,* || ",$clients," == *,vscode,* ]]; then
        edit_json "$(copilot_file)" '.mcpServers[$n] = ({type:"stdio", tools:["*"]} + $s)' --arg n "$name" --argjson s "$spec" \
            && done_in+=("GitHub Copilot (VS Code and CLI, $(copilot_file))")
        [ -s "$(legacy_vscode_file)" ] && edit_json "$(legacy_vscode_file)" 'del(.servers[$n])' --arg n "$name" || true
    fi
    if [ ${#done_in[@]} -eq 0 ]; then echo "WARNING: no client found to register $name" >&2
    else echo "MCP $name registered in: ${done_in[*]}"; fi
}

unregister_mcp() {
    local name="$1"
    command -v claude >/dev/null 2>&1 && claude mcp remove --scope user "$name" >/dev/null 2>&1 || true
    # deny rules left by older versions of the skill
    [ -s "$(claude_settings_file)" ] && edit_json "$(claude_settings_file)" \
        'if .permissions.deny then .permissions.deny |= map(select(startswith("mcp__" + $n + "__") | not)) else . end' --arg n "$name" || true
    [ -s "$(copilot_file)" ] && edit_json "$(copilot_file)" 'del(.mcpServers[$n])' --arg n "$name" || true
    [ -s "$(legacy_vscode_file)" ] && edit_json "$(legacy_vscode_file)" 'del(.servers[$n])' --arg n "$name" || true
}
