#!/usr/bin/env bash
# Registers database connections for the runtime-diagnostics skill. Each connection becomes its own MCP
# server, "db-<name>" (prefix from RUNTIME_DIAGNOSTICS_MCP_PREFIX), registered in Claude Code, VS Code
# (GitHub Copilot) and Copilot CLI. Any number of connections of each type (applications, environments).
#
# Usage:
#   connection.sh add --type sqlserver|db2 --name <name> --host <host> --port <port> \
#                     --database <db> --user <user> [--ssl disable|require] [--db2-driver 11.5.9.0]
#   connection.sh list
#   connection.sh remove <name>
#
# The password is read from the terminal (no echo) or from CONNECTION_PASSWORD. It is stored only in the
# connection file, under ~/.config/runtime-diagnostics/connections, readable by the user only; the MCP
# configuration keeps the file path, never the password.
# Writes: dbhub (SQL Server) is configured read-only. The JDBC MCP (DB2) exposes write_query and
# create_table: this script denies them in Claude Code and leaves them out of Copilot CLI; in VS Code,
# untick them in the chat tools. The real protection is a monitoring user without write permission
# (templates in scripts/sql/<db>/01-*.sql).
# Host/port: the address this machine reaches (may be a tunnel on localhost).
# The JDBC MCP comes from Maven Central (MCP_JDBC, default io.quarkiverse.mcp.servers:mcp-server-jdbc:1.0.0.CR4);
# the first run downloads dependencies and may take a few minutes. MCP_JDBC also accepts the path of a
# local mcp-server-jdbc.jar.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/mcp/common.sh
source "$here/scripts/mcp/common.sh"

DBHUB_VERSION="${DBHUB_VERSION:-2.0.0}"
MCP_JDBC="${MCP_JDBC:-io.quarkiverse.mcp.servers:mcp-server-jdbc:1.0.0.CR4}"
DB2_ALLOWED="read_query,list_tables,describe_table,database_info"
DB2_BLOCKED="write_query,create_table"

usage() { sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

add() {
    local type="" name="" host="" port="" database="" user="" ssl="disable" driver="11.5.9.0"
    while [ $# -gt 0 ]; do
        case "$1" in
            --type) type="$2";; --name) name="$2";; --host) host="$2";; --port) port="$2";;
            --database) database="$2";; --user) user="$2";; --ssl) ssl="$2";; --db2-driver) driver="$2";;
            *) echo "unknown option: $1" >&2; usage;;
        esac; shift 2
    done
    [[ "$type" =~ ^(sqlserver|db2)$ ]] || { echo "--type must be sqlserver or db2" >&2; exit 1; }
    [[ "$name" =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "--name: lowercase letters, digits and hyphen (e.g. app-prod)" >&2; exit 1; }
    for v in host port database user; do [ -n "${!v}" ] || { echo "--$v is required" >&2; exit 1; }; done
    [[ "$port" =~ ^[0-9]+$ ]] || { echo "invalid --port" >&2; exit 1; }

    local password="${CONNECTION_PASSWORD:-}"
    if [ -z "$password" ]; then read -r -s -p "Password for $user at $host:$port/$database: " password; echo; fi
    [ -n "$password" ] || { echo "empty password" >&2; exit 1; }

    mkdir -p "$CONNECTIONS_DIR"; chmod 700 "$CONFIG_DIR" "$CONNECTIONS_DIR" 2>/dev/null || true
    local spec
    if [ "$type" = sqlserver ]; then
        local file="$CONNECTIONS_DIR/$name.toml" esc
        esc=$(printf '%s' "$password" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')
        umask 077
        cat > "$file" <<EOF
# Connection "$name" of the runtime-diagnostics skill (dbhub). Read-only.
[[sources]]
id = "$name"
type = "sqlserver"
host = "$host"
port = $port
database = "$database"
user = "$user"
password = "$esc"
sslmode = "$ssl"

[[tools]]
name = "execute_sql"
source = "$name"
readonly = true
EOF
        restrict_file "$file"
        spec=$(command_spec npx -y "@bytebase/dbhub@$DBHUB_VERSION" --transport stdio --config "$(native_path "$file")")
    else
        local file="$CONNECTIONS_DIR/$name.properties" esc jdbc
        esc=$(printf '%s' "$password" | sed -e 's/\\/\\\\/g')
        umask 077
        printf '# Connection "%s" of the runtime-diagnostics skill (JDBC MCP). Read-only.\njdbc.url=jdbc:db2://%s:%s/%s\njdbc.user=%s\njdbc.password=%s\n' \
            "$name" "$host" "$port" "$database" "$user" "$esc" > "$file"
        restrict_file "$file"
        jdbc="$MCP_JDBC"; [ -f "$jdbc" ] && jdbc=$(native_path "$jdbc")
        spec=$(command_spec jbang --quiet --java 17+ --deps "com.ibm.db2:jcc:$driver" "$jdbc" \
               | jq -c --arg loc "$(file_uri "$file")" '. + {env:{QUARKUS_CONFIG_LOCATIONS:$loc, MCP_TIMEOUT:"60000"}}')
    fi
    unset password esc
    if [ "$type" = db2 ]; then register_mcp "$MCP_PREFIX$name" "$spec" "$DB2_ALLOWED" "$DB2_BLOCKED"
    else register_mcp "$MCP_PREFIX$name" "$spec"; fi
    echo "Connection $name ($type) saved to $(native_path "$file"). Restart the client and validate with the check-access block."
}

list() {
    [ -d "$CONNECTIONS_DIR" ] || { echo "no connection registered"; return; }
    printf '%-24s %-10s %s\n' MCP TYPE TARGET
    for f in "$CONNECTIONS_DIR"/*.toml; do [ -e "$f" ] || continue
        printf '%-24s %-10s %s\n' "$MCP_PREFIX$(basename "$f" .toml)" sqlserver \
            "$(awk -F' = ' '/^(user|host|port|database) =/{gsub(/"/,"",$2); v[$1]=$2} END{print v["user"] "@" v["host"] ":" v["port"] "/" v["database"]}' "$f")"
    done
    for f in "$CONNECTIONS_DIR"/*.properties; do [ -e "$f" ] || continue
        printf '%-24s %-10s %s\n' "$MCP_PREFIX$(basename "$f" .properties)" db2 \
            "$(awk -F= '/^jdbc.user=/{u=$2} /^jdbc.url=/{sub(/^jdbc:db2:\/\//,"",$2); h=$2} END{print u "@" h}' "$f")"
    done
}

remove() {
    local name="${1:?name}"
    unregister_mcp "$MCP_PREFIX$name"
    rm -f "$CONNECTIONS_DIR/$name.toml" "$CONNECTIONS_DIR/$name.properties"
    echo "Connection $name removed."
}

case "${1:-}" in
    add) shift; add "$@";;
    list) list;;
    remove) shift; remove "$@";;
    *) usage;;
esac
