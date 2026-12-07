# Tools, MCPs and common problems

This skill's installer offers **one** way to get the tools (the Grafana MCP and a read-only database MCP). The
investigation does not depend on it: in another environment, use whatever MCPs and tools exist
(`references/discovery.md`).

## What the installer sets up

| Item | What for | Where it lives |
|---|---|---|
| Skill | Claude Code and GitHub Copilot | folder in `~/.agents/skills` (read by Copilot) and link in `~/.claude/skills` |
| MCP `grafana` (mcp-grafana) | dashboards, PromQL, SQL through a datasource | `~/.local/bin/mcp-grafana`; `GRAFANA_URL` in the MCP config; token in the system credential store |
| MCP `databases` (`scripts/mcp/DbMcp.java`) | read-only SQL on every connection: SQL Server, DB2, PostgreSQL | connections in `~/.config/runtime-diagnostics/connections.json`; passwords in the system credential store |
| ssh / kubectl / oc (optional) | database tunnels, remote collection (`scripts/remote/run.sh`) | PATH |
| jbang + Java 17+ | runs the database MCP (drivers from Maven Central) | PATH (`INSTALL_JBANG=1 install.sh`, `install.ps1 -InstallJbang`) |
| jq, curl, Git Bash | `.sh` scripts | PATH |
| PowerShell 7 | `correlation.ps1` | PATH |
| Python 3 (optional) | `thread_dump_summary.py` | PATH (or `wsl python3`). On Windows, `python3`/`python` in `WindowsApps` may be the Store shortcut, not Python: check with `python3 --version` (it prints "Python não foi encontrado"/"was not found") and fall back to `py -3` or `wsl python3`. From Git Bash, run `MSYS_NO_PATHCONV=1 wsl python3 -I $(wsl wslpath -a "C:/.../thread_dump_summary.py") $(wsl wslpath -a "C:/.../dump.txt")`: without it Git Bash rewrites the `/mnt/c/...` paths into `C:/Program Files/Git/mnt/c/...` ("can't open file"); `2>/dev/null` hides WSL's proxy warning |
| Eclipse MAT (optional) | `heap_dump_report` | `MAT_HOME` or `ParseHeapDump` on the PATH |

**Clients.** Claude Code (`claude mcp add-json --scope user`) and GitHub Copilot — VS Code and Copilot CLI share
`~/.copilot/mcp-config.json` (`$COPILOT_HOME`), key `mcpServers`. Entries of this skill are removed from the VS Code
profile `mcp.json` (old "Local" mode) so they do not show up twice. Restrict with `CLIENTS=claude` or
`CLIENTS=copilot`.

**Secrets.** Never in the MCP configuration, a file or an environment variable of the user. They live in the system
credential store — Windows Credential Manager, macOS Keychain, Linux Secret Service (`secret-tool`) — under
`runtime-diagnostics:db:<connection>` and `runtime-diagnostics:grafana`. The MCP command is
`scripts/mcp/launch.{ps1,sh}`, which reads them at start-up and hands them only to the server process. The Grafana
scripts (`prometheus-csv.sh`, `sql-grafana.sh`, `compare-windows.sh`) read the token the same way, or from
`GRAFANA_SERVICE_ACCOUNT_TOKEN` when set, and pass it to curl through stdin, off the process list.

## Connections

A connection is **a server (or DB2 instance) and a login**, not a database. The single MCP `databases` serves all
of them; every tool takes `connection` and, optionally, `database`:

| Product | What one connection reaches |
|---|---|
| SQL Server | every database the login can open (`list_databases`); another database through the `database` argument or three-part names (`DB.schema.table`) |
| PostgreSQL | every database the login can connect to (`list_databases`), one by one through `database` |
| DB2 LUW | the databases listed in `--databases` (DB2 connects per database; the instance cannot list them over SQL) |

Schemas are not configured: `list_schemas`, `list_tables` (every schema unless one is given; tables, views,
aliases, nicknames) and `describe_table` cover all of them. Qualify names with the schema in queries.

```
./connection.sh add --type db2 --name core --host db2.example --port 50000 --user MONITOR --databases DB1,DB2
./connection.sh add --type sqlserver --name sales --host sql.example --port 1433 --user monitor
./connection.sh list
./connection.sh test core
./connection.sh remove core
```

On Windows, `.\connection.ps1 add -Type db2 -Name core -Server ... -Port ... -User ... -Databases DB1,DB2` (same
`list`, `test -Name`, `remove -Name`). `--databases` for SQL Server/PostgreSQL only sets the default database.
Tools: `list_connections`, `list_databases`, `list_schemas`, `list_tables`, `describe_table`, `query`. In the
investigation, confirm with the user which connection and database belong to the system under analysis before
concluding anything.

**Read-only, in three layers.** `query` runs one `SELECT`/`WITH`/`VALUES` statement and refuses write keywords
(`INSERT`, `DELETE`, `INTO`, `EXEC`, `CALL`, `SET`, `USE`, `DECLARE`…); the connection is opened read-only; every
call is rolled back. There are no write tools. Still use a monitoring login without write permission
(`scripts/sql/<database>/01-*.sql`): it is the only protection that does not depend on the tool.
Results are `{columns, rows, truncated}` (default 500 rows, `max_rows` up to `RD_MAX_ROWS`, 5000); CLOBs come back
as text; a query stops after `RD_QUERY_TIMEOUT` seconds (60). `scripts/rows-to-csv.sh` turns a result into CSV.

**First use.** The installer builds the server once (`jbang build scripts/mcp/DbMcp.java`): it downloads Jackson and
the SQL Server, DB2 and PostgreSQL drivers from Maven Central (behind a proxy, configure Maven/jbang for it). After
that a start takes a few seconds.

**Upgrading from the per-database version** (`db-<name>` servers, passwords in `connections/*.toml|.properties`):
add each server again with `connection add` (databases of the same server in one connection), check with
`connection test`, then delete the old folder and the old `db-*` entries (`claude mcp remove --scope user db-<name>`;
from `~/.copilot/mcp-config.json` and the VS Code profile `mcp.json`).

## Tunnels

Databases this machine does not reach directly (behind a bastion host, inside a cluster) get a tunnel in the
connection. Host and port of the connection become the local end (`127.0.0.1:<local port>`); the tunnel keeps the
real address:

```
./connection.sh add --type db2 --name core --host db2.internal --port 50000 --user MONITOR --databases DB1 \
                    --tunnel ssh --via me@bastion.example [--jump me@outer] [--local-port 50000]
./connection.sh set-tunnel sales --tunnel oc --namespace databases --target svc/mssql [--context prod]
./connection.sh set-tunnel core --tunnel ssh --via me@bastion.example --remote-host db2.internal --remote-port 50000
./connection.sh set-tunnel core --tunnel none          # back to a direct connection
./connection.sh tunnel core                             # opens it in this terminal; you type the credentials
```

(PowerShell: `-Tunnel ssh -Via me@bastion.example -RemoteHost … -RemotePort … -LocalPort …`, `-Tunnel oc -Namespace …
-Target …`.) What happens when the MCP needs the database and nothing listens on the local end:

1. **It opens the tunnel by itself when no prompt is needed**: SSH with a key in the agent (`ssh-agent`, Windows
   "OpenSSH Authentication Agent") and a known host key; `kubectl`/`oc` with an active login. The tunnel lives while
   the MCP lives. `--no-auto` disables this for a connection.
2. **Otherwise it answers with the exact command** (`ssh -N -L 127.0.0.1:<local>:<db host>:<db port> user@bastion`,
   `oc -n <ns> port-forward svc/<name> <local>:<port>`). Relay it to the user, who runs it in a terminal they keep
   open (or `connection tunnel <name>`), types the password, and asks again.
3. **Without a tunnel configured** it says whether nothing listens on `localhost` (a closed tunnel opened by hand) or
   the server is not reachable from this machine, and how to configure a tunnel for that connection.

`connection test` goes through the same path, so it is the way to check a tunnel. The first SSH connection to a
bastion must be made interactively once (it records the host key in `known_hosts`).

## Common problems

- **`CRYPT_E_NO_REVOCATION_CHECK` from curl on Windows**: schannel cannot reach the revocation list behind the proxy;
  the scripts use `--ssl-no-revoke` in Git Bash.
- **"no password for connection X"**: the credential store has no `runtime-diagnostics:db:X` for this user (another
  machine, another Windows account, a locked keyring on Linux): run `connection add` again.
- **Linux without a desktop session**: `secret-tool` needs an unlocked Secret Service (GNOME Keyring, KeePassXC);
  on a headless server unlock it in the session or use another machine.
- **i/o timeout on Grafana's SQL datasource**: Grafana runs on another network (e.g. a cluster); the database address
  must be the one Grafana reaches, which may differ from your machine's.
- **Provisioned datasource (Argo/GitOps) reverts to the old version**: change it in the provisioning repository, not
  through the API (the API returns 403 or gets overwritten).
- **SQL0551N / permission denied on a monitoring function**: the login lacks `SYSMON`/`VIEW SERVER STATE`; generate
  the DBA script (`scripts/sql/<database>/01-*.sql`).
- **Scripts with CRLF** do not run in bash: `.gitattributes` pins LF; after cloning with `autocrlf`,
  `git add --renormalize .`.
- **Project files in Cp1252 with CRLF** (common in legacy systems): when editing the analyzed system's code, keep its
  encoding and line endings (convert, edit and convert back).
