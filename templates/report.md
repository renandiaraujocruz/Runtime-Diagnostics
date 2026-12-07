<!-- Structure in English. Write in the user's language, translating headings and labels. -->
# Diagnostic report — <title>

> Folder `<RUN_DIR>` · window analyzed <start–end, time zone> · sources: <short list>

## 1. Executive summary (≤ 15 lines)
<main conclusion, confidence, what is still unknown, before/after if any>

## 2. Priorities
| # | Item | Kind | Impact | Effort | Confidence | Team | Findings |
|---|---|---|---|---|---|---|---|

## 3. Confirmed causes
<for each: evidence, mechanism, origin (code/configuration/database), fix — findings DIAG-NN>

## 4. Hypotheses
| Hypothesis | Status | Confidence | Discriminating test |
|---|---|---|---|

## 5. Secondary findings

## 6. Action plan by team
### Database (DBA)
<scripts with rollback; each parameter with gain and cost>
### Application runtime / server
### Development
<one issue per problem>

## 7. Before and after
| Metric | Before | After | Same hour on the previous day | Window |
|---|---|---|---|---|

## 8. Limits of the analysis
<evidence size, missing sources, what is inference>

## 9. Open questions
## 10. What would change this conclusion
## 11. Next steps
| Step | Goal | Suggested owner | Definition of done |
|---|---|---|---|
