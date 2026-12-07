#!/usr/bin/env bash
# Registers database connections for the runtime-diagnostics skill.
# One connection = one server (or DB2 instance) and one login. Every connection is served by a single MCP server,
# "databases" (name from RUNTIME_DIAGNOSTICS_MCP_NAME), registered in Claude Code and GitHub Copilot (VS Code and
# Copilot CLI, ~/.copilot/mcp-config.json). Its tools take the connection and, optionally, the database:
# SQL Server and PostgreSQL reach every database the login can open; DB2 opens one connection per database, so
# list the instance's databases in --databases.
#
# Usage:
#   connection.sh add --type sqlserver|db2|postgresql --name <name> --host <host> --port <port> --user <user> \
#                     [--databases DB1,DB2] [--ssl disable|require|verify]
#   connection.sh list | test <name> | remove <name>
#   connection.sh register          rewrites the MCP entry (after moving the skill, for example)
#
# The password is read from the terminal (no echo) or from CONNECTION_PASSWORD and stored only in the system
# credential store (Windows Credential Manager, macOS Keychain, Linux Secret Service) as
# runtime-diagnostics:db:<name>. connections.json keeps host, port, login and databases, never the password.
# Read-only: the server only runs single SELECT/WITH/VALUES statements, on a read-only connection, and rolls back
# every call; the real boundary is a login without write permission (templates in scripts/sql/<db>/01-*.sql).
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/mcp/common.sh
source "$here/scripts/mcp/common.sh"

usage() { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
register() { register_mcp "$DB_MCP_NAME" "$(launch_spec db)"; }

add() {
    local type="" name="" host="" port="" user="" databases="" ssl="disable"
    while [ $# -gt 0 ]; do
        case "$1" in
            --type) type="$2";; --name) name="$2";; --host) host="$2";; --port) port="$2";;
            --user) user="$2";; --databases|--database) databases="$2";; --ssl) ssl="$2";;
            *) echo "unknown option: $1" >&2; usage;;
        esac; shift 2
    done
    [[ "$type" =~ ^(sqlserver|db2|postgresql)$ ]] || { echo "--type must be sqlserver, db2 or postgresql" >&2; exit 1; }
    [[ "$name" =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "--name: lowercase letters, digits and hyphen (e.g. app-prod)" >&2; exit 1; }
    for v in host port user; do [ -n "${!v}" ] || { echo "--$v is required" >&2; exit 1; }; done
    [[ "$port" =~ ^[0-9]+$ ]] || { echo "invalid --port" >&2; exit 1; }
    [[ "$ssl" =~ ^(disable|require|verify)$ ]] || { echo "--ssl must be disable, require or verify" >&2; exit 1; }
    if [ "$type" = db2 ]; then
        [ -n "$databases" ] || { echo "DB2: --databases is required (every database of the instance you want to reach)" >&2; exit 1; }
        databases=$(printf '%s' "$databases" | tr '[:lower:]' '[:upper:]')
    fi
    [ "$(secret_backend)" != none ] || { _no_store; exit 1; }

    local entry
    entry=$(jq -nc --arg t "$type" --arg h "$host" --arg p "$port" --arg u "$user" --arg d "$databases" --arg s "$ssl" '
        {type:$t, host:$h, port:($p|tonumber), user:$u, database:($d | split(",") | map(select(. != "")) | .[0] // ""), ssl:$s}
        + (if $t == "db2" then {databases:($d | split(",") | map(select(. != "")))} else {} end)')

    local password="${CONNECTION_PASSWORD:-}"
    if [ -z "$password" ]; then read -r -s -p "Password for $user at $host:$port: " password; echo; fi
    [ -n "$password" ] || { echo "empty password" >&2; exit 1; }
    printf '%s' "$password" | secret_set "db:$name" "$user"
    unset password

    mkdir -p "$CONFIG_DIR"
    edit_json "$CONNECTIONS_FILE" '.connections[$n] = $c' --arg n "$name" --argjson c "$entry"
    register
    echo "Connection $name ($type) saved; password in the credential store ($SKILL_NAME:db:$name)."
    echo "Check it with: $0 test $name   (then restart the AI client)"
}

connection_json() { jq -c --arg n "$1" '.connections[$n] // empty' "$CONNECTIONS_FILE" 2>/dev/null; }

list() {
    [ -s "$CONNECTIONS_FILE" ] || { echo "no connection registered"; return; }
    printf '%-14s %-10s %-30s %-30s %s\n' CONNECTION TYPE TARGET DATABASES PASSWORD
    jq -r '.connections // {} | to_entries[] | [.key, .value.type, "\(.value.user)@\(.value.host):\(.value.port)",
            (if .value.databases then (.value.databases | join(",")) else "\(.value.database) + every one the login opens" end)] | @tsv' "$CONNECTIONS_FILE" |
    while IFS=$'\t' read -r n t target dbs; do
        printf '%-14s %-10s %-30s %-30s %s\n' "$n" "$t" "$target" "$dbs" "$(secret_exists "db:$n" && echo stored || echo MISSING)"
    done
    echo "MCP server: $DB_MCP_NAME"
}

test_connection() {
    local name="${1:?name}" c probe
    c=$(connection_json "$name"); [ -n "$c" ] || { echo "unknown connection: $name" >&2; exit 1; }
    case "$(jq -r .type <<<"$c")" in
        db2) probe='VALUES CURRENT SERVER';; sqlserver) probe='SELECT DB_NAME() AS db, SUSER_NAME() AS login';; *) probe='SELECT current_database()';;
    esac
    {
        echo '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"connection.sh","version":"1"}}}'
        jq -c --arg n "$name" --arg q "$probe" '(.databases // [.database]) | to_entries[] |
            {jsonrpc:"2.0", id:(.key + 1), method:"tools/call", params:{name:"query", arguments:{connection:$n, database:.value, sql:$q}}}' <<<"$c"
        [ "$(jq -r .type <<<"$c")" = db2 ] || jq -nc --arg n "$name" '{jsonrpc:"2.0", id:99, method:"tools/call", params:{name:"list_databases", arguments:{connection:$n}}}'
    } | if on_windows; then
            powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$(cygpath -w "$MCP_DIR/launch.ps1")" db 2>/dev/null
        else bash "$MCP_DIR/launch.sh" db 2>/dev/null; fi |
        jq -r 'select(.id != 0) | "[\(if .result.isError then "FAIL" else "ok" end)] \(.result.content[0].text)"'
}

remove() {
    local name="${1:?name}"
    edit_json "$CONNECTIONS_FILE" 'del(.connections[$n])' --arg n "$name"
    secret_remove "db:$name"
    if [ "$(jq '.connections | length' "$CONNECTIONS_FILE")" -eq 0 ]; then unregister_mcp "$DB_MCP_NAME"; else register; fi
    echo "Connection $name removed (configuration and credential store)."
}

case "${1:-}" in
    add) shift; add "$@";;
    list) list;;
    test) shift; test_connection "$@";;
    remove) shift; remove "$@";;
    register) register;;
    *) usage;;
esac
