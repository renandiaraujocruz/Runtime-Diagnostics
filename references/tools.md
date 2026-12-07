# Tools, MCPs and common problems

This skill's installer offers **one** way to get the tools (the Grafana MCP and one MCP per database). The
investigation does not depend on it: in another environment, use whatever MCPs and tools exist
(`references/discovery.md`).

## What the installer sets up

| Item | What for | Where it lives |
|---|---|---|
| Skill | Claude Code and GitHub Copilot | folder in `~/.agents/skills` (read by Copilot) and link in `~/.claude/skills` |
| Python 3 (optional) | `thread_dump_summary.py` | PATH (or `wsl python3`) |
| Eclipse MAT (optional) | `heap_dump_report` | `MAT_HOME` or `ParseHeapDump` on the PATH |
| MCP `grafana` (mcp-grafana) | dashboards, PromQL, SQL through a datasource | `~/.local/bin/mcp-grafana`; `GRAFANA_URL` in the MCP config; token in the user variable `GRAFANA_SERVICE_ACCOUNT_TOKEN` |
| MCP `db-<name>` (one per connection) | SQL Server through dbhub; DB2 through the JDBC MCP (Quarkus) | credentials in `~/.config/runtime-diagnostics/connections/<name>.toml` or `.properties`, readable by the user only |
| jq, curl, Git Bash | `.sh` scripts | PATH |
| PowerShell 7 | `correlation.ps1` | PATH |

Clients updated: Claude Code (`claude mcp add-json --scope user`), VS Code/GitHub Copilot (user `mcp.json`, key
`servers`) and Copilot CLI (`~/.copilot/mcp-config.json`, key `mcpServers`). Restrict with `CLIENTS=claude,vscode`.

## Several connections

Each database (application or environment) is a connection with its own name:

```
./connection.sh add --type db2 --name app-prod --host db2.example --port 50001 --database DB1 --user MONITOR
./connection.sh add --type sqlserver --name other-app-prod --host sql.example --port 1433 --database DB2 --user monitor
./connection.sh list
./connection.sh remove app-prod
```

On Windows, `.\connection.ps1 add -Type db2 -Name app-prod -Server ... -Port ... -Database ... -User ...`. The tools
show up as `mcp__db-<name>__execute_sql` (SQL Server) and `mcp__db-<name>__read_query` (DB2). The `db-` prefix comes
from `RUNTIME_DIAGNOSTICS_MCP_PREFIX`. In the investigation, confirm with the user which connection belongs to the
system under analysis before concluding anything.

**Writes.** dbhub is configured `readonly`. The DB2 JDBC MCP also offers `write_query` and `create_table`: the
registration denies them in Claude Code (`permissions.deny` in `~/.claude/settings.json`) and leaves them out of the
Copilot CLI tool list; in VS Code, untick them in the chat's "Configure tools". Never use those tools in the
investigation, and always use a monitoring user without write permission — that is the protection that does not
depend on the client.

**First DB2 use.** The JDBC MCP comes from Maven Central (`io.quarkiverse.mcp.servers:mcp-server-jdbc`, version pinned
in `MCP_JDBC`); the first run downloads the dependencies and may take a few minutes, which exceeds the client's
startup timeout. Run it once in a terminal to warm the cache
(`jbang --java 17+ --deps com.ibm.db2:jcc:11.5.9.0 io.quarkiverse.mcp.servers:mcp-server-jdbc:1.0.0.CR4`, Ctrl+C after
the banner) or point `MCP_JDBC` to a local `mcp-server-jdbc.jar` before registering. jbang's
`jdbc@quarkiverse/quarkus-mcp-servers` catalog depends on GitHub and may fail behind a proxy.

Host and port are the ones your machine reaches: a tunnel (`ssh -L`, `kubectl port-forward`, NAT) on `localhost`
works the same. If the MCP answers "connection refused" on `localhost`, the tunnel is closed.

## Common problems

- **`CRYPT_E_NO_REVOCATION_CHECK` from curl on Windows**: schannel cannot reach the revocation list behind the proxy;
  the scripts use `--ssl-no-revoke` in Git Bash.
- **i/o timeout on Grafana's SQL datasource**: Grafana runs on another network (e.g. a cluster); the database address
  must be the one Grafana reaches, which may differ from your machine's.
- **Provisioned datasource (Argo/GitOps) reverts to the old version**: change it in the provisioning repository, not
  through the API (the API returns 403 or gets overwritten).
- **dbhub in read-only mode refuses `DECLARE`/`USE`**: write queries as a single `SELECT`/`WITH`.
- **JDBC MCP: "URI is not hierarchical"**: `QUARKUS_CONFIG_LOCATIONS` needs `file:///C:/...` on Windows (three
  slashes). `connection.sh`/`.ps1` already build it that way.
- **Scripts with CRLF** do not run in bash: `.gitattributes` pins LF; after cloning with `autocrlf`,
  `git add --renormalize .`.
- **Project files in Cp1252 with CRLF** (common in legacy systems): when editing the analyzed system's code, keep its
  encoding and line endings (convert, edit and convert back).
