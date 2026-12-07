# Lens: cause and effect between metrics

When two metrics rise together (e.g. queue consumer time and web service time), do not conclude from appearance.
The proof has two layers.

## Layer 1 — reading the timeline

Build the correlated timeline (`templates/evidence.md`) and ask **who moved first**, on each server. Separate who
**causes** (holds the resource) from who **suffers** (waits behind it). This reading is enough to steer the
investigation; it is not enough to claim a cause.

## Layer 2 — statistical proof

When the decision depends on the cause (which team fixes it, which change to make), run `scripts/correlation.ps1`
(PowerShell 7) on the series per server and per minute. Example (the `by (server)` becomes the `|server` suffix that
the `*` in the pairs matches):

```bash
scripts/prometheus-csv.sh ws_s  '<web service average time by (server)>' now-24h now 60 >  series.csv
NO_HEADER=1 scripts/prometheus-csv.sh mdb_s '<consumer average time by (server)>' now-24h now 60 >> series.csv
NO_HEADER=1 scripts/prometheus-csv.sh conn_s '<connection hold time by (server)>' now-24h now 60 >> series.csv
pwsh scripts/correlation.ps1 -Path series.csv -Pairs 'ws_s|*~mdb_s|*' -Controls conn_s
# several pairs: 'a|*~b|*,c|*~d|*' (works with both -File and -Command)
```

By default the suffix is made of **every label** of the series. Labels that change on restarts (the exporter's
`pod`, `endpoint`) break the pairing of series downloaded at different times: download with `LABELS=server` (or
aggregate with `sum by (server)`) so both sides carry the same suffix.

Database series go into the same file (`hourly-series.sql`, `rows-to-csv.sh`). Without `pwsh`, any available
statistics tool will do, as long as it computes the same indicators. Finally, **confirm the mechanism with
independent evidence** (dump or code): Granger shows precedence, not mechanism.

`scripts/correlation.ps1` takes series in the `time,series,value` format and computes, for each requested pair, the
indicators below. Run it per server (one series per server and metric) with a 1-minute step; a 5-minute cluster
average once hid a 0.77 relationship that showed up as 0.15.

## Spearman (does a relationship exist?)

Correlation between the **ranks** of the values, not the values: restart peaks and outliers do not dominate.
Reading: |r| < 0.3 weak, 0.3–0.6 moderate, > 0.6 strong. Pearson alongside only for comparison — if Pearson ≪
Spearman, there are outliers.

## Lag (who comes first?)

`corr(A(t), B(t − lag))` for lags from −5 to +5 minutes. If the maximum is at a positive lag, B comes before A. A
small asymmetry (0.75 against 0.70) is already informative when it repeats on every server.

## Granger (does the past of one help predict the other?)

Compares a model that predicts A from its own past with another that includes B's past (1–3 min). A high F (> ~3
for thousands of points) indicates B precedes A. Test both directions: the useful result is the **asymmetry** (e.g.
MDB→web F=57, web→MDB F=0.5). Granger shows statistical precedence, not mechanism — confirm with a dump/code.

## Partial correlation (what does it go through?)

Correlation between A and B removing the effect of C. Interpretation:

- drops to near zero or flips when controlling for C → the relationship **goes through C** (mediator) or C is a
  common cause;
- barely changes → C does not explain the relationship.

Real example: web service time × MDB time = 0.77; controlling for connection hold time = −0.62 (the effect went
through the pool/JVM); controlling for CPU = 0.66 on two servers (CPU did not explain it) and 0.21 on two others
(there CPU was the common cause).

## Same external call on different servers

To tell whether a consumer's slowness comes from the external destination or the local server, compare:
- the same external call on different servers (high correlation → external cause);
- different calls on the same server (high correlation → local cause).

## Pitfalls

- Counters reset with the server: use `rate()`/`increase()` (Prometheus) or deltas, never the raw value.
- Windows with a restart distort everything; exclude or mark them.
- Different volume between windows: also compare per unit of work (CPU per thousand requests).
