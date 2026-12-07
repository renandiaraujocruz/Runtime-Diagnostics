# Grafana and Prometheus

## Find what already exists

1. List the datasources (Prometheus, SQL, Loki, Tempo) and note the `uid`s you will use.
2. Search for diagnostic dashboards by **tag** and **title** (e.g. `diagnostics`, `sqlserver-diag`, "Triage",
   "Blocking", "Capacity") and for the dashboards of the service under analysis. Use them: they are permanent.
3. Do not create or import dashboards during the investigation: query the datasources directly. If there are no
   suitable dashboards, the exporters in use usually publish ready ones (their repositories or grafana.com);
   suggest them to the user as **environment preparation**, a change that needs authorization like any other.

## Querying

- Always explicit `from/to` and a consistent step; note expression + window in the report.
- Discover metric names from the datasource listing before assuming (`lenses/app-metrics-red-use.md`).
- Series for analysis outside Grafana: `scripts/prometheus-csv.sh <name> '<expr>' [start] [end] [step_s]`, straight
  from Prometheus (`PROMETHEUS_URL`) or through Grafana's proxy (`GRAFANA_URL` + `PROMETHEUS_UID`; the token comes from the credential store, or
  `GRAFANA_SERVICE_ACCOUNT_TOKEN` when set).
- SQL through a Grafana datasource when there is no database MCP: `scripts/sql-grafana.sh <uid> file.sql [block]`.
  Date columns arrive as epoch and come out without a time zone: convert them.

## Pitfalls

- **i/o timeout on the SQL datasource**: Grafana runs on another network; the database address must be the one
  Grafana reaches.
- **Provisioned datasource (GitOps)** reverts to the old version: change it in the provisioning repository, not
  through the API.
- Panels may filter instances through a variable: check them all.
