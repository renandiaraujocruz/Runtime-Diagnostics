#!/usr/bin/env bash
# Registers database connections for the runtime-diagnostics skill, and configures and opens their tunnels.
# One connection = one server (or DB2 instance) and one login. Every connection is served by a single MCP server,
# "databases" (name from RUNTIME_DIAGNOSTICS_MCP_NAME), registered in Claude Code and GitHub Copilot (VS Code and
# Copilot CLI, ~/.copilot/mcp-config.json). Its tools take the connection and, optionally, the database:
# SQL Server and PostgreSQL reach every database the login can open; DB2 opens one connection per database, so
# list the instance's databases in --databases.
#
# Usage:
#   connection.sh add --type sqlserver|db2|postgresql --name <name> --host <host> --port <port> --user <user> \
#                     [--databases DB1,DB2] [--ssl disable|require|verify] [tunnel options]
#   connection.sh set-tunnel <name> --tunnel ssh|kubectl|oc|none [tunnel options]
#   connection.sh tunnel <name>     opens the tunnel in this terminal (type the credentials; Ctrl+C closes it)
#   connection.sh list | test <name> | remove <name>
#   connection.sh register          rewrites the MCP entry (after moving the skill, for example)
# Tunnel options: --tunnel ssh --via user@bastion [--via-port 22] [--jump user@host]
#                 --tunnel kubectl|oc --target svc/<name>|pod/<name> [--namespace ns] [--context ctx]
#                 [--remote-host h] [--remote-port p] [--local-port p] [--no-auto]
#   With a tunnel, --host/--port (or --remote-host/--remote-port) are the database address as the bastion or
#   cluster sees it; the connection points to 127.0.0.1:<local port>. The MCP opens the tunnel by itself when that
#   needs no prompt (SSH key or agent, kubectl/oc already logged in); otherwise it answers with the command to run.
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

usage() { sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
register() { register_mcp "$DB_MCP_NAME" "$(launch_spec db)"; }

# tunnel options -> JSON fields used by tunnel_json
T_TYPE="" T_VIA="" T_VIA_PORT=22 T_JUMP="" T_TARGET="" T_NS="" T_CTX="" T_RHOST="" T_RPORT="" T_LPORT="" T_AUTO=true
tunnel_option() { # returns 0 when it consumed the option
    case "$1" in
        --tunnel) T_TYPE="$2";; --via) T_VIA="$2";; --via-port) T_VIA_PORT="$2";; --jump) T_JUMP="$2";;
        --target) T_TARGET="$2";; --namespace) T_NS="$2";; --context) T_CTX="$2";;
        --remote-host) T_RHOST="$2";; --remote-port) T_RPORT="$2";; --local-port) T_LPORT="$2";;
        *) return 1;;
    esac
}
# Applies the tunnel to a connection (JSON on stdin): the database address moves into the tunnel and the
# connection points to the local end.
apply_tunnel() { # remote_host remote_port local_port < connection-json
    [[ "$T_TYPE" =~ ^(ssh|kubectl|oc)$ ]] || { echo "--tunnel must be ssh, kubectl, oc or none" >&2; exit 1; }
    if [ "$T_TYPE" = ssh ]; then
        [ -n "$T_VIA" ] || { echo "--via user@bastion is required for --tunnel ssh" >&2; exit 1; }
        [ -n "$1" ] || { echo "--remote-host (the database host as the bastion sees it) is required" >&2; exit 1; }
    else [ -n "$T_TARGET" ] || { echo "--target svc/<name> or pod/<name> is required for --tunnel $T_TYPE" >&2; exit 1; }; fi
    jq -c --arg t "$T_TYPE" --arg via "$T_VIA" --arg vp "$T_VIA_PORT" --arg j "$T_JUMP" --arg tg "$T_TARGET" --arg ns "$T_NS" \
          --arg ctx "$T_CTX" --arg rh "$1" --arg rp "$2" --arg lp "$3" --argjson auto "$T_AUTO" '
        .host = "127.0.0.1" | .port = ($lp | tonumber)
        | .tunnel = ({type:$t, remote_port:($rp | tonumber)} + (if $rh != "" then {remote_host:$rh} else {} end)
            + (if $t == "ssh" then {via:$via} + (if $vp != "22" then {via_port:($vp|tonumber)} else {} end)
                                   + (if $j != "" then {jump:$j} else {} end)
               else {target:$tg} + (if $ns != "" then {namespace:$ns} else {} end) + (if $ctx != "" then {context:$ctx} else {} end) end)
            + (if $auto then {} else {auto:false} end))'
}
tunnel_command() { # connection-json -> one argument per line
    jq -r '.port as $lp | .tunnel as $t |
        if $t.type == "ssh" then
            ["ssh", "-N", "-L", "127.0.0.1:\($lp):\($t.remote_host):\($t.remote_port)", "-o", "ExitOnForwardFailure=yes",
             "-o", "ServerAliveInterval=30"] + (if $t.via_port then ["-p", ($t.via_port | tostring)] else [] end)
             + (if $t.jump then ["-J", $t.jump] else [] end) + [$t.via]
        else [$t.type] + (if $t.context then ["--context", $t.context] else [] end) + (if $t.namespace then ["-n", $t.namespace] else [] end)
             + ["port-forward", "--address", "127.0.0.1", $t.target, "\($lp):\($t.remote_port)"] end | .[]' <<<"$1"
}

add() {
    local type="" name="" host="" port="" user="" databases="" ssl="disable"
    while [ $# -gt 0 ]; do
        if [ "$1" = --no-auto ]; then T_AUTO=false; shift; continue; fi
        tunnel_option "$1" "${2:-}" && { shift 2; continue; }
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
    if [ -n "$T_TYPE" ] && [ "$T_TYPE" != none ]; then
        entry=$(apply_tunnel "${T_RHOST:-$host}" "${T_RPORT:-$port}" "${T_LPORT:-${T_RPORT:-$port}}" <<<"$entry")
    fi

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

set_tunnel() {
    local name="${1:?name}" c; shift
    while [ $# -gt 0 ]; do
        if [ "$1" = --no-auto ]; then T_AUTO=false; shift; continue; fi
        tunnel_option "$1" "${2:-}" || { echo "unknown option: $1" >&2; usage; }; shift 2
    done
    c=$(connection_json "$name"); [ -n "$c" ] || { echo "unknown connection: $name" >&2; exit 1; }
    if [ "$T_TYPE" = none ]; then
        c=$(jq -c --arg rh "$T_RHOST" 'if .tunnel then .host = (if $rh != "" then $rh else .tunnel.remote_host end) | .port = .tunnel.remote_port | del(.tunnel) else . end' <<<"$c")
        [ "$(jq -r .host <<<"$c")" != null ] || { echo "--remote-host is required" >&2; exit 1; }
    else
        local is_local has rh rp lp
        is_local=$(jq -r '.host | IN("localhost","127.0.0.1","::1")' <<<"$c"); has=$(jq -r 'has("tunnel")' <<<"$c")
        rh="${T_RHOST:-$(jq -r 'if .tunnel.remote_host then .tunnel.remote_host elif (.host | IN("localhost","127.0.0.1","::1")) then "" else .host end' <<<"$c")}"
        rp="${T_RPORT:-$(jq -r '.tunnel.remote_port // .port' <<<"$c")}"
        lp="$T_LPORT"; if [ -z "$lp" ]; then if [ "$has" = true ] || [ "$is_local" = true ]; then lp=$(jq -r .port <<<"$c"); else lp="$rp"; fi; fi
        c=$(apply_tunnel "$rh" "$rp" "$lp" <<<"$c")
    fi
    edit_json "$CONNECTIONS_FILE" '.connections[$n] = $c' --arg n "$name" --argjson c "$c"
    if [ "$T_TYPE" = none ]; then echo "Tunnel of $name removed"; else echo "Tunnel of $name: $(tunnel_command "$c" | paste -sd' ')"; fi
    echo "Restart the AI client to load the change."
}

open_tunnel() {
    local name="${1:?name}" c cmd=()
    c=$(connection_json "$name"); [ -n "$c" ] || { echo "unknown connection: $name" >&2; exit 1; }
    [ "$(jq -r 'has("tunnel")' <<<"$c")" = true ] || { echo "$name has no tunnel: configure it with set-tunnel" >&2; exit 1; }
    while IFS= read -r a; do cmd+=("$a"); done < <(tunnel_command "$c")
    echo "Opening the tunnel of $name (keep this terminal open; Ctrl+C closes it):"
    echo "  ${cmd[*]}"
    exec "${cmd[@]}"
}

list() {
    [ -s "$CONNECTIONS_FILE" ] || { echo "no connection registered"; return; }
    printf '%-14s %-10s %-30s %-30s %-34s %s\n' CONNECTION TYPE TARGET DATABASES TUNNEL PASSWORD
    jq -r '.connections // {} | to_entries[] | [.key, .value.type, "\(.value.user)@\(.value.host):\(.value.port)",
            (if .value.databases then (.value.databases | join(",")) else "\(.value.database) + every one the login opens" end),
            (.value.tunnel as $t | if $t == null then "-" elif $t.type == "ssh" then "ssh \($t.via) -> \($t.remote_host):\($t.remote_port)"
             else "\($t.type) \($t.target):\($t.remote_port)" end)] | @tsv' "$CONNECTIONS_FILE" |
    while IFS=$'\t' read -r n t target dbs tun; do
        printf '%-14s %-10s %-30s %-30s %-34s %s\n' "$n" "$t" "$target" "$dbs" "$tun" "$(secret_exists "db:$n" && echo stored || echo MISSING)"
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
    set-tunnel) shift; set_tunnel "$@";;
    tunnel) shift; open_tunnel "$@";;
    list) list;;
    test) shift; test_connection "$@";;
    remove) shift; remove "$@";;
    register) register;;
    *) usage;;
esac
