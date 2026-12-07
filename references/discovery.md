# Discovering tools and sources

The skill does not assume server, MCP or dashboard names. Discover what exists, confirm the target and ask only for
what cannot be discovered.

## 1. Session MCPs

Look at your own tool list and classify each MCP **by capability**:

| Capability | Signs in the tool list | First call |
|---|---|---|
| Metrics / dashboards | dashboard search, PromQL/LogQL query, datasource listing | list datasources and search for diagnostic dashboards |
| Database | `execute_sql`, `read_query`, `query`, `list_tables`, `describe_table` | version query (below) |
| Logs / traces | Loki/Elastic/Tempo/Jaeger query | list the application's labels/services |
| Issue tracker / repository | create/read issues, merge requests | only when recording fixes |

Version query to identify the database: SQL Server `SELECT @@VERSION`; DB2 `SELECT service_level FROM
TABLE(sysproc.env_get_inst_info())`; PostgreSQL `SELECT version()`; Oracle `SELECT banner FROM v$version`; MySQL
`SELECT version()`.

With **more than one** candidate database, Grafana or environment (different applications and environments live side
by side), confirm with the user which system is under analysis before concluding anything. Write tools exposed by an
MCP are not used in the investigation.

If the MCP does not answer: the skill's `databases` MCP explains it (a tunnel it could not open, with the command the
user must run, or a server not reachable from this machine, with how to configure a tunnel); for other MCPs,
"connection refused" on `localhost` usually means a closed tunnel/port-forward: ask the user to open it. Common installation problems are in `references/tools.md`.

## 2. Local tools

Check the PATH (`command -v` in bash, `Get-Command` in PowerShell) for the runtime's diagnostic tools (for the JVM:
`jcmd`, `jstack`, `jmap`, `ParseHeapDump` or `MAT_HOME` for Eclipse MAT), plus `python3`/`python`/`py`, `pwsh`, `jq`,
`curl`, database clients (`sqlcmd`, `db2`, `psql`, `sqlplus`, `mysql`), `kubectl`, `ssh`. To collect on the
application's machine, ask whether you have access (SSH, `kubectl exec`, wsadmin) before assuming it.

## 3. Skills, extensions and canvases

Other installed AI clients may bring ready-made analyzers:

- **Skills** available in the session (the list the client shows).
- **Extensions/canvases** in folders such as `~/.copilot/extensions/*` (respect `COPILOT_HOME` if set). Read each
  one's `README.md` or manifest to learn what it analyzes.

If one of them fits the artifact at hand (thread dumps, javacores, heap dumps, GC logs, profiles, metrics), **suggest
it to the user**, saying what it adds (visualization, comparison between cases) — do not run it without their
agreement.

## 4. What to record

In `00-context.md`, the sources table: source, kind, access (MCP/CLI/file/user), available window, notes — and the
**gaps** (missing tool, permission or artifact, and who can provide it).
