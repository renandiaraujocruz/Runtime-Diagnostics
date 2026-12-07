# Lens: window comparison (before and after)

Load varies by hour and a freshly restarted process is artificially light. So a comparison is only valid with
**three windows of the same size**:

1. **now** (after the change, already stabilized);
2. **before the change**, at the closest possible load hour;
3. **the same hour as now on the previous day** (same weekday, if the load is weekly).

## Operating

- Prometheus metrics: `scripts/compare-windows.sh <metrics.conf> <minutes> ["YYYY-MM-DD HH:MM" end of the before window]`.
  `metrics.conf` has one metric per line (`name<TAB>expression` with `$W`, `$W_MIN`, `$OFF` and `$C`). Write it with
  the metric names the datasource really has (`lenses/app-metrics-red-use.md`); an example with Micrometer names
  (Spring Boot, HikariCP), with `C='application="my-app"'`:

  ```
  # name<TAB>expression
  avg_time_s	sum(increase(http_server_requests_seconds_sum{$C}$W$OFF)) / sum(increase(http_server_requests_seconds_count{$C}$W$OFF))
  requests_min	sum(increase(http_server_requests_seconds_count{$C}$W$OFF)) / ($W_MIN)
  errors_pct	100 * sum(increase(http_server_requests_seconds_count{$C,status=~"5.."}$W$OFF)) / sum(increase(http_server_requests_seconds_count{$C}$W$OFF))
  pool_pending_max	max(max_over_time(hikaricp_connections_pending{$C}$W$OFF))
  conn_usage_s	sum(increase(hikaricp_connections_usage_seconds_sum{$C}$W$OFF)) / sum(increase(hikaricp_connections_usage_seconds_count{$C}$W$OFF))
  cpu_avg	avg(avg_over_time(process_cpu_usage{$C}$W$OFF))
  gc_pause_s_min	sum(increase(jvm_gc_pause_seconds_sum{$C}$W$OFF)) / ($W_MIN)
  ```
- Database: `scripts/sql/<database>/hourly-series.sql` (same `time,series,value` format for both databases); for
  the current rate without waiting for the hour to close, `counters.sql` twice + `scripts/rates.sh`.

## Reading

- Exclude or mark windows with a restart, deploy or incident.
- Different volume between windows: also compare per unit of work (CPU per thousand requests, reads per execution).
- State the size of the evidence (how many hours, how many servers) and whether the improvement is larger than the
  normal day-to-day variation.
- Record the before/after as a table in the report and in the validation plan (`templates/validation-plan.md`), and
  in every related issue.
