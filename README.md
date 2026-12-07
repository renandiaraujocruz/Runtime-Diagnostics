# runtime-diagnostics

A skill for Claude Code and GitHub Copilot that runs performance and stability diagnostics of running applications
and the databases they use (slowness, locks, deadlocks, CPU, memory, exhausted pools) and teaches how to operate the
evidence tools: thread dumps and javacores (HotSpot and OpenJ9/IBM), heap dumps and histograms, GC logs, metrics
through Grafana/Prometheus, database telemetry (ready queries for SQL Server and DB2, sources for PostgreSQL, Oracle
and MySQL), statistical proof of cause and effect, and before/after comparison.

The JVM is covered today; other runtimes are added as `lenses/<runtime>-*.md` plus scripts, reusing the shared
method, database and metrics lenses, templates and data formats.

The skill assumes no environment: it discovers the MCP servers, tools, skills and extensions/canvases available in
the session, or asks. It grew out of a real investigation that took a system from ~210 deadlocks/hour and 2 s
response time to zero deadlocks and 0.03 s.

**Execution.** Read-only by default (`EXPLAIN` is an allowed exception). Collections (dumps) and changes to the
environment are run by the agent only if it has access and the user authorizes them; otherwise it hands over the
command or the script with a rollback to the responsible team. The output goes to one folder per investigation
(`00-context.md`, `01-evidence.md`, `02-hypotheses.md`, `03-report.md`, `04-validation-plan.md`), in the user's
language.

## Installation

Prerequisites: Git (on Windows, Git Bash), jq, curl. Optional, depending on use: Node.js 20+ (SQL Server MCP), jbang
(DB2 MCP; downloads Java by itself), PowerShell 7 (statistical analysis), Python 3 (thread dump summary) and Eclipse
MAT (heap dumps).

```bash
git clone https://github.com/renandiaraujocruz/Runtime-Diagnostics.git ~/.agents/skills/runtime-diagnostics
GRAFANA_URL=https://grafana.example ~/.agents/skills/runtime-diagnostics/install.sh
```

Windows:

```powershell
git clone https://github.com/renandiaraujocruz/Runtime-Diagnostics.git "$env:USERPROFILE\.agents\skills\runtime-diagnostics"
powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\.agents\skills\runtime-diagnostics\install.ps1" -GrafanaUrl https://grafana.example
```

Set the Grafana token as the user variable `GRAFANA_SERVICE_ACCOUNT_TOKEN` (a service account with the Viewer role is
enough to query). Without `GRAFANA_URL` the Grafana MCP is not registered; the rest
of the skill still works.

## Database connections

One connection per database/environment, as many as you need:

```bash
./connection.sh add --type db2 --name app-prod --host db2.example --port 50001 --database DB1 --user MONITOR
./connection.sh add --type sqlserver --name app-staging --host localhost --port 1433 --database DB2 --user monitor
./connection.sh list
```

The password is asked for in the terminal and stored only in the connection file
(`~/.config/runtime-diagnostics/connections`), readable by the user only. Each connection becomes the MCP server
`db-<name>` in Claude Code, VS Code and Copilot CLI (prefix configurable with `RUNTIME_DIAGNOSTICS_MCP_PREFIX`). Use a
monitoring user: the templates for the DBA are in `scripts/sql/<database>/`.

## Layout

| Path | Contents |
|---|---|
| `SKILL.md` | phased method and rules |
| `lenses/` | how to analyze: triage, RED/USE metrics, database, causality, window comparison; JVM thread dump, heap, GC log, Java antipatterns |
| `references/` | how to operate: discovery, tools and installation, Grafana, SQL Server, DB2, WebSphere |
| `templates/` | context, evidence, finding, hypothesis, report, validation plan |
| `scripts/sql/sqlserver`, `scripts/sql/db2` | permissions, collection, queries with the same block names, hourly series and counters in the same format |
| `scripts/thread_dump_summary.py`, `scripts/thread-dump.sh` | HotSpot and javacore thread dump summary (Python; awk fallback) |
| `scripts/heap_dump_report.{sh,ps1}` | headless Eclipse MAT on `.hprof`, or growth between histograms |
| `scripts/*.sh`, `scripts/correlation.ps1` | analysis on the common CSV formats (`time,series,value` and `key,metric,value`) |
| `install.*`, `connection.*` | installation and connection registration |

## Adding a runtime

1. Add `lenses/<runtime>-<topic>.md` (collection, pre-processing, what to look for) for each evidence kind the
   runtime has (thread/goroutine dumps, heap profiles, GC traces…).
2. Add parsers to `scripts/` when the raw output is too large to read directly.
3. Add the runtime's metric names to `lenses/app-metrics-red-use.md` and a row to the Phase 2 table in `SKILL.md`.

## Notes

Copilot reads personal skills from both `~/.copilot/skills` and `~/.agents/skills`; the skill lives only in the
second one and the installer removes any old link from the first, so it does not show up twice.
