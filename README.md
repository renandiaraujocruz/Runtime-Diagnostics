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

Prerequisites: Git (on Windows, Git Bash), jq, curl. Optional, depending on use: jbang (database MCP;
downloads Java by itself), PowerShell 7 (statistical analysis), Python 3 (thread dump summary) and Eclipse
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

Add `-SetGrafanaToken` (Windows) or `SET_GRAFANA_TOKEN=1` to store the Grafana token in the system credential store (a
service account with the Viewer role is enough to query); a token found in `GRAFANA_SERVICE_ACCOUNT_TOKEN` is moved
there. Without `GRAFANA_URL` the Grafana MCP is not registered; the rest
of the skill still works.

## Database connections

One connection per **server** (or DB2 instance) and login; it reaches every database and schema the login can open.
All connections are served by one read-only MCP server, `databases`:

```bash
./connection.sh add --type sqlserver --name sales --host sql.example --port 1433 --user monitor
./connection.sh add --type db2 --name core --host db2.example --port 50000 --user MONITOR --databases DB1,DB2
./connection.sh list
./connection.sh test core
```

The password is asked for in the terminal and stored only in the system credential store (Windows Credential
Manager, macOS Keychain, Linux Secret Service); the MCP configuration and `~/.config/runtime-diagnostics/connections.json`
never hold it. DB2 connects per database, so list the instance's databases in `--databases`. Use a monitoring login:
the templates for the DBA are in `scripts/sql/<database>/`. Details and limits in `references/tools.md`.

A database reachable only through a bastion host or a cluster gets a tunnel (`--tunnel ssh --via user@bastion`, or
`--tunnel kubectl|oc --target svc/<name>`): the MCP opens it by itself when that needs no prompt (SSH key, active
login), otherwise it answers with the command to run, and `connection.sh tunnel <name>` runs it so you type the
credentials.

## Remote collection and self-improvement

`scripts/remote/run.sh` runs known, reviewable collection scripts (thread dumps, `jstat`, histograms, heap dump, host
snapshot) on a server or container through ssh, kubectl or oc, with the credentials typed by you in the terminal and
nothing installed on the target (`references/remote-collection.md`). When an investigation meets a stack or tool the
skill does not cover, the agent proposes adding it (`references/extending.md`).

## Layout

| Path | Contents |
|---|---|
| `SKILL.md` | phased method and rules |
| `lenses/` | how to analyze: triage, RED/USE metrics, database, causality, window comparison; JVM thread dump, heap, GC log, Java antipatterns |
| `references/` | how to operate: discovery, tools and installation, Grafana, SQL Server, DB2, WebSphere, JBoss/WildFly |
| `templates/` | context, evidence, finding, hypothesis, report, validation plan |
| `scripts/sql/sqlserver`, `scripts/sql/db2` | permissions, collection, queries with the same block names, hourly series and counters in the same format |
| `scripts/thread_dump_summary.py`, `scripts/thread-dump.sh` | HotSpot and javacore thread dump summary (Python; awk fallback) |
| `scripts/heap_dump_report.{sh,ps1}` | headless Eclipse MAT on `.hprof`, or growth between histograms |
| `scripts/*.sh`, `scripts/correlation.ps1` | analysis on the common CSV formats (`time,series,value` and `key,metric,value`) |
| `scripts/remote/` | known collections on remote servers and containers (thread dumps, jstat, histograms, heap dump, host snapshot) through ssh, kubectl or oc |
| `install.*`, `connection.*`, `scripts/mcp/` | installation, connection registration, the read-only database MCP and the launchers that read the credential store |

## Adding a runtime

1. Add `lenses/<runtime>-<topic>.md` (collection, pre-processing, what to look for) for each evidence kind the
   runtime has (thread/goroutine dumps, heap profiles, GC traces…).
2. Add parsers to `scripts/` when the raw output is too large to read directly.
3. Add the runtime's metric names to `lenses/app-metrics-red-use.md` and a row to the Phase 2 table in `SKILL.md`.

## Notes

Copilot reads personal skills from both `~/.copilot/skills` and `~/.agents/skills`; the skill lives only in the
second one and the installer removes any old link from the first, so it does not show up twice.
