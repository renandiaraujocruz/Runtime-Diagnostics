# Extending the skill (self-improvement)

The skill grows from real investigations. Whenever an investigation used a stack or tool the skill does not cover,
or the agent had to work out by itself something that will recur, the agent **proposes** adding it to the skill.

## When to propose

At the end of an investigation (or when a phase closes and the gap is clear), if any of these happened:

- a **runtime** without `lenses/<runtime>-*.md` (Node.js, .NET, Go, Python, PHP…);
- a **database** without `references/<database>.md` and `scripts/sql/<database>/` (Oracle, PostgreSQL, MySQL…), or a
  query that answered a question the existing blocks do not;
- an **application server, platform or metrics source** without a reference (Liberty, JBoss, Tomcat, Kubernetes
  events, Datadog, Dynatrace, Elastic…);
- a **collection command** run by hand on a server more than once → a new `scripts/remote/` script;
- a **pitfall** that cost time (wrong unit, time zone, permission, driver behaviour) → the "Pitfalls" section of
  the matching reference;
- an **antipattern** confirmed in code → `lenses/java-antipatterns.md` (or the runtime's lens).

Do not propose when the gap is specific to one environment only (names of servers, schemas, dashboards, teams) or
when the evidence was too thin to generalize.

## How to propose

In the user's language, in one short block at the end of the report (`templates/report.md`, "Limits of the
analysis") and in the closing message:

> The skill does not cover **<stack/tool>** yet. From this investigation I can add: **<files>** with **<what:
> commands that worked, queries, how to read them, pitfalls>**. Do you want me to add it?

Record each gap in `00-context.md` ("Gaps", kind "skill") as it appears, so none is lost.

## How to add it (only with the user's authorization)

1. **Generalize**: remove host, schema, application and team names, internal URLs, people and any data; use
   placeholders (`<app>`, `MY_SCHEMA`, `app01.example`). Public examples only.
2. **Put it in the right place**, following the existing files as the model:

   | What | Where |
   |---|---|
   | how to analyze an evidence kind of a runtime | `lenses/<runtime>-<topic>.md` |
   | how to operate a tool or product | `references/<tool>.md` |
   | SQL for a database | `scripts/sql/<database>/` with the same block names (`-- @block`) and the common formats (`time,series,value`, `key,metric,value`) |
   | collection on a server | `scripts/remote/<name>.sh` (POSIX sh, uses `_lib.sh`, results via `rd_emit`, header with purpose and impact) |
   | analysis script | `scripts/` (bash or PowerShell 7, reads the common CSV formats) |

3. **Wire it up**: the tables of `SKILL.md` (Phase 2 sources, layout) and `README.md`; `references/tools.md` when it
   needs installation.
4. **English** in the files (the skill is public); the user still reads everything in their language.
5. **Test** what can be tested (`bash -n`, a run against the session's sources) and say what was not.
6. Show the **diff** to the user. If the skill folder is a git repository, do not commit or push without being asked.
