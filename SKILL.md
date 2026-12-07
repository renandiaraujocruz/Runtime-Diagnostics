---
name: runtime-diagnostics
description: >
  Performance and stability diagnostics of running applications and the databases they use: slowness, hangs,
  timeouts, locks and deadlocks, high CPU, memory leaks, exhausted thread or connection pools. Also covers operating
  the evidence tools: collecting and analyzing thread dumps/javacores, heap dumps and histograms, GC logs; querying
  metrics (Grafana/Prometheus or similar) and database telemetry (SQL Server, DB2, PostgreSQL, Oracle, MySQL) through
  MCP servers or exports; proving cause and effect between metrics; comparing before and after a fix; generating
  permission and collection scripts for the DBA. Use whenever a task needs to collect, process or interpret this kind
  of runtime evidence, even without naming the skill.
---

# Runtime diagnostics (application runtime + database)

Order matters more than tools: **measure, find who causes it and who suffers, prove the relationship, confirm it in
the code and measure again in comparable windows.** This skill says how to operate the tools of each step and how to
read what they show; it assumes no environment: it discovers what exists or asks.

**Runtimes.** The JVM (HotSpot, OpenJ9/IBM J9; any application server) is covered today. Other runtimes are added as
`lenses/<runtime>-*.md` plus their scripts; the method, the database, metrics and causality lenses, the templates and
the data formats are shared. When the runtime under analysis has no lens yet, apply the same method with the
runtime's own tools and say that the runtime-specific part is not covered.

**Language.** Everything the user reads (questions, progress notes, report) is written in the language the user
started the conversation in. Script output in English is translated when shown.

`SKILL_DIR` = the folder of this file (resolve links). Relative paths below start from it.

## Layout

| Folder | Contents |
|---|---|
| `lenses/` | **how to analyze** each kind of evidence: triage, metrics (RED/USE), database, causality, window comparison; JVM: thread dump, heap, GC log, Java antipatterns |
| `references/` | **how to operate** each tool: discovery, tools, MCPs and tunnels, remote collection, Grafana, SQL Server, DB2, WebSphere, JBoss/WildFly, extending the skill |
| `templates/` | context, evidence, finding, hypothesis, report, validation plan |
| `scripts/` | collection and analysis (ready SQL for SQL Server and DB2, remote JVM/host collection in `remote/`, dump parsers, correlation, window comparison) |

## Rules that do not change

- **Read-only by default.** Read queries (`SELECT`, catalog, monitoring views), bounded windows and results with a
  limit. **Exception: `EXPLAIN`** is allowed, including on databases that write the plan to explain tables (DB2) —
  tell the user when that happens; never run the analyzed statement if it writes. Write tools an MCP exposes
  (`write_query`, `create_table`, …) are not used to investigate. The skill's own `databases` MCP has none.
- **Collection** (thread dump, javacore, heap dump, histogram, enabling a log): if you have access, **ask and run it**
  with the user's authorization; without access, hand over the exact command and when to run it. A heap dump pauses
  the process and contains sensitive data: say so first. On remote servers and containers use the known scripts of
  `scripts/remote/` through `run.sh` (ssh, kubectl, oc): show the script and the command, run only after explicit
  authorization, in a terminal where **the user types the credentials** (`references/remote-collection.md`).
- **Changes to the environment** (index, parameter, restart, new panel, fix script, issue): produce the script or
  text with a **rollback** and an explanation of gain and cost. Run it only with access **and** the user's explicit
  authorization for that action; otherwise, hand it to the responsible team.
- **Credentials never show**: do not print them, write them to a file or paste them into an issue. They live in the
  system credential store (`references/tools.md`); never ask the user to paste a password into the chat.
- **Personal data** in dumps, logs and query texts: quote only what is needed, masked.
- **Evidence or label**: every claim cites its evidence (query + window, dump excerpt, `file:line`) or is marked
  `[inference]` with the reasoning. **State the size of the evidence**: 15 minutes after a restart is not a stable
  hour; correlation is not causation. If the conclusion is likely but not proven, write that.
- **Time**: check each source's time zone (some sources are in UTC, some in local time, some in epoch) and convert
  everything to the user's local time before comparing.

## Phase 0 — Discovery and access

Discover before asking (details in `references/discovery.md`):

1. **Session MCPs** (your tool list): metrics (Grafana, Prometheus…), databases, logs, traces, issue tracker. Classify
   them by capability, not by name. For each database, identify the product with a version query. A database MCP
   may serve several servers, databases and schemas (the skill's `databases`: `list_connections`,
   `list_databases`, `list_schemas`).
2. **Local tools** on the PATH: the runtime's diagnostic tools (JVM: `jcmd`, `jstack`, `jmap`, Eclipse MAT
   `ParseHeapDump`), `python3`, `pwsh`, `jq`, `curl`, database clients.
3. **Other skills and extensions/canvases** installed in the AI clients (for example `~/.copilot/extensions/*`,
   respecting `COPILOT_HOME`). If one of them analyzes the kind of artifact at hand (dumps, metrics), **suggest it to
   the user**, saying what it adds.
4. **Which target is the system under analysis**: with more than one candidate connection, Grafana or environment,
   confirm with the user. Run a trivial query on each source you will use. When a database is not reachable, the
   `databases` MCP says why: a tunnel it could not open (relay the command it gives; the user runs it and types the
   credentials) or a server this machine does not reach (suggest configuring a tunnel for that connection,
   `references/tools.md` → "Tunnels").
5. **Monitoring permissions**: SQL Server and DB2 have a ready check (`references/sqlserver.md`, `references/db2.md` →
   "Check access"); other databases, `lenses/database.md`. If a permission or collection is missing, generate the
   script for the DBA from `scripts/sql/<database>/01-*.sql` and `02-*.sql`, explaining what each item grants and
   what it costs.
6. Record what is **missing** (tool, access, artifact) and carry on with what there is. Also record what **the skill
   does not cover** (a runtime, database, server, metrics source or procedure without a lens, reference or script):
   kind "skill" in the gaps of `00-context.md`.

Open the **investigation folder** (`RUN_DIR`): the client's session folder if there is one
(`<session>/diagnostics/<YYYY-MM-DD>-<slug>/`), otherwise `~/.agents/diagnostics-runs/<YYYY-MM-DD>-<slug>/`, or the
destination the user names. Write `00-context.md` (`templates/context.md`): symptom, window, recent changes,
available and missing sources, initial hypotheses. Show the user a 5-line summary and carry on.

## Phase 1 — Triage: is there a problem now? since when? what kind?

`lenses/triage.md`. Use the diagnostic dashboards that already exist in Grafana (search by diagnostic tags and
titles, `references/grafana.md`); do not create or import dashboards during the investigation. Without dashboards,
use the database triage blocks and the metrics directly. Classify: **lock**, **resource** (CPU/I/O/latch),
**network/client** or **outside the database**.

## Phase 2 — Evidence by source

For each source, the lens says what to look for; the reference says how to operate it:

| Source | Lens | How to operate |
|---|---|---|
| Database: who causes and who suffers, expensive queries, deadlocks, isolation | `lenses/database.md` | `references/sqlserver.md`, `references/db2.md`, `scripts/sql/<database>/` |
| Application and server metrics (RED/USE, pools, runtime) | `lenses/app-metrics-red-use.md` | `references/grafana.md`, `references/websphere.md`, `references/jboss.md` |
| JVM thread dump / javacore | `lenses/jvm-thread-dump.md` | collect: `scripts/remote/run.sh jvm-thread-dumps`; analyze: `scripts/thread_dump_summary.py`, `scripts/thread-dump.sh` |
| JVM heap dump / histogram / native memory | `lenses/jvm-heap.md` | collect: `run.sh jvm-histogram`, `jvm-heap-dump`, `jvm-info`; analyze: `scripts/heap_dump_report.{sh,ps1}` |
| JVM GC log / GC behaviour | `lenses/jvm-gc-log.md` | `run.sh jvm-gc-sample` when there is no GC log |
| Host or container (CPU per thread, memory, limits) | `lenses/app-metrics-red-use.md` (USE) | `run.sh os-snapshot` |
| Other runtimes | `lenses/<runtime>-*.md` when present | the runtime's own tools |
| Logs and traces | errors grouped by signature, first/last occurrence, request ids | logs/traces MCP, if any |

Write `01-evidence.md` (`templates/evidence.md`): the **correlated timeline**, the queries run (query/tool + window,
so they can be reproduced) and the gaps. Raw outputs and CSVs go in `RUN_DIR/evidence/`.

## Phase 3 — Hypotheses and proof of cause and effect

1. Write the hypotheses in `02-hypotheses.md` (`templates/hypothesis.md`): mechanism, evidence for and against,
   **discriminating test**.
2. Proof in two layers (`lenses/causality.md`): reading **who moved first** and, when the decision depends on it, the
   statistical proof with `scripts/correlation.ps1` (Spearman, lag, Granger, partial correlation) per server and per
   minute.

## Phase 4 — Confirm in the code and in the dump

The mechanism must show up in a second, independent piece of evidence: the dump during the peak showing where the
threads are, and the code that explains it (`lenses/java-antipatterns.md` has the symptom, how to confirm it and the
fix for real JVM patterns). When searching the code, cite `file:line`.

## Phase 5 — Fix and measure

- Database fixes: a script for the DBA (indexes, procedures, parameters) with rollback.
- Application fixes: one issue and one branch per problem, with whatever issue and version control tools the session
  has.
- Application server stopgaps: runtime settings, pools, concurrency (`references/websphere.md`, `references/jboss.md` or equivalent).
- Measurement: `lenses/window-comparison.md` — three equal windows (**now, before the change, same hour on the
  previous day**). Record before/after in `04-validation-plan.md` (`templates/validation-plan.md`) and in every issue.

## Deliverable

`03-report.md` (`templates/report.md`) in the user's language: executive summary, priorities, confirmed causes
(evidence, mechanism, origin, fix), hypotheses with status and confidence, secondary findings, action plan by team
(database / application server / development), before and after in a table, limits of the analysis, open questions
and next steps. For the DBA, each parameter with gain and cost. Findings follow `templates/finding.md` (ID `DIAG-NN`,
kind, evidence, impact, confidence, recommendation).

When closing, show the user the summary, the priorities and the `RUN_DIR` path. **Self-improvement**: if the gaps
include kind "skill", propose adding that support to the skill — what (files) and with which content from this
investigation, generalized — and do it only if the user agrees (`references/extending.md`). **Resuming**: with new data or
validation results, add an "Updates" section to `00-context.md`, redo from the affected phase and keep the previous
report as `03-report.v<N>.md`.

## Common data format

The analysis scripts do not know which source the data came from; the queries deliver the same format:

| File | Columns | Produced by |
|---|---|---|
| Time series | `time,series,value` | `hourly-series.sql` (SQL Server/DB2), `prometheus-csv.sh` |
| Counters | `key,metric,value` | `counters.sql` (SQL Server/DB2) |

- MCP result (JSON with rows) → CSV: `scripts/rows-to-csv.sh file.json > out.csv`.
- SQL through a Grafana datasource (no database MCP): `scripts/sql-grafana.sh <uid> file.sql`.
- Rate between two counter samples: `scripts/rates.sh before.csv after.csv <seconds>`.
- `.sh` scripts run in bash (on Windows, Git Bash); `.ps1` in PowerShell 7; `.py` with `python3`/`python`/`py -3`
  or, on Windows without Python, `wsl python3` with paths converted by `wslpath`.
- New panels only when a view that will recur in other investigations is missing, added to an existing dashboard —
  with authorization, like any change.
