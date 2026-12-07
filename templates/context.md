<!-- Structure in English. Write in the user's language, translating headings and labels. -->
# Context — <title>

- **Date**: <YYYY-MM-DD> · **Language**: <language> · **Folder**: <RUN_DIR>
- **System under analysis**: <application, environment, runtime, servers, database>

## 1. Symptom
<what the user sees, with numbers: response time, errors, deadlocks/hour, CPU>

## 2. Window and timeline
- Start / end / frequency:
- Recent changes (deploy, configuration, volume, maintenance):
- Baseline for comparison:

## 3. Goal and success criterion
- Goal:
- Measurable criterion (e.g. deadlocks/hour, p95, average time):

## 4. Evidence sources
| Source | Kind | Access (MCP / CLI / file / user) | Available window | Notes |
|---|---|---|---|---|
| | database / metrics / thread dump / heap dump / GC log / profile / logs / code | | | |

## 5. Gaps
| What is missing | Kind (access / tool / artifact / skill) | Why it matters | How to get it | Who |
|---|---|---|---|---|

Kind "skill": a stack, tool or recurring procedure the skill does not cover yet; proposed to the user at the end
(`references/extending.md`).

## 6. Initial hypotheses
<the user's and yours, marked as such>

## 7. Constraints
<production, change windows, who applies what, what the agent may run with authorization>

## 8. User's original text
<kept as written>

## Updates
<resumptions: date, what changed, phase redone>
