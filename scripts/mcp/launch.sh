#!/usr/bin/env bash
# Starts an MCP server of the runtime-diagnostics skill with its secrets taken from the system credential store
# (macOS Keychain, Linux Secret Service; on Windows use launch.ps1). The secrets go only into the environment of
# the server process: never into the MCP configuration, a file or the command line.
#   launch.sh db                       read-only database server (DbMcp.java through jbang), every connection of
#                                      connections.json; password of each in RD_PASSWORD_<NAME>
#   launch.sh grafana <bin> [args...]  mcp-grafana with GRAFANA_SERVICE_ACCOUNT_TOKEN from the store
# Diagnostics go to stderr (the client's MCP log); stdout belongs to the protocol.
set -euo pipefail
# shellcheck source=scripts/mcp/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"
log() { echo "runtime-diagnostics launch: $*" >&2; }

case "${1:-}" in
    db)
        export RD_CONNECTIONS="$CONNECTIONS_FILE"
        [ -f "$CONNECTIONS_FILE" ] || log "no $CONNECTIONS_FILE; add a connection with connection.sh add"
        if [ -f "$CONNECTIONS_FILE" ]; then
            while IFS= read -r name; do
                var="RD_PASSWORD_$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]' | tr -c 'A-Z0-9' '_')"
                if value=$(secret_get "db:$name"); then export "$var=$value"
                else log "no password for $name in the credential store ($SKILL_NAME:db:$name)"; fi
            done < <(jq -r '.connections // {} | keys[]' "$CONNECTIONS_FILE")
            unset value
        fi
        command -v jbang >/dev/null 2>&1 || { log "jbang not found on PATH (install.sh --install-jbang)"; exit 1; }
        exec jbang --quiet "$MCP_DIR/DbMcp.java" ;;
    grafana)
        shift; [ $# -gt 0 ] || { log "usage: launch.sh grafana <mcp-grafana> [args...]"; exit 1; }
        if token=$(secret_get grafana); then export GRAFANA_SERVICE_ACCOUNT_TOKEN="$token"
        elif [ -n "${GRAFANA_SERVICE_ACCOUNT_TOKEN:-}" ]; then log "token taken from GRAFANA_SERVICE_ACCOUNT_TOKEN; move it to the credential store with install.sh --set-grafana-token"
        else log "no Grafana token: run install.sh --set-grafana-token"; exit 1; fi
        unset token
        exec "$@" ;;
    *) log "usage: launch.sh db | grafana <bin> [args...]"; exit 1 ;;
esac
