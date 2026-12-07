#!/usr/bin/env bash
# Compares three windows of the same length in Prometheus: now, before a change, and the same time as
# now on the previous day. Load varies by hour and a freshly restarted runtime looks artificially light:
# the three windows together avoid wrong conclusions.
#
# Usage: compare-windows.sh <metrics.conf> <minutes> ["YYYY-MM-DD HH:MM" end of the "before" window]
#   metrics.conf: one metric per line, "name<TAB>expression", with $W where the window goes (e.g. [60m]),
#   $W_MIN for the number of minutes (per-minute rates) and $OFF where the previous-day offset goes.
#   Lines starting with # are comments. Example in lenses/window-comparison.md.
# Variables: the same as prometheus-csv.sh (PROMETHEUS_URL or GRAFANA_URL + token + PROMETHEUS_UID) and
#            C, the label selector applied where the expression uses $C (e.g. C='application="my-app"').
set -euo pipefail
# shellcheck source=scripts/mcp/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/mcp/common.sh"   # grafana_token: environment or credential store
# Git Bash rewrites arguments that look like paths (a PromQL "/" or a SQL comment reached the server mangled).
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'
export LC_ALL=C.UTF-8

conf="${1:?metrics.conf}"; min="${2:?minutes}"; before_txt="${3:-}"
now=$(date +%s)
before=$([ -n "$before_txt" ] && date -d "$before_txt" +%s || echo $(( now - 2 * min * 60 )))

curl_opts=(-s --fail-with-body -G)
[[ "$(uname -s)" == MINGW* || "$(uname -s)" == MSYS* ]] && curl_opts+=(--ssl-no-revoke)
if [ -n "${PROMETHEUS_URL:-}" ]; then
    url="${PROMETHEUS_URL%/}/api/v1/query"
else
    url="${GRAFANA_URL:?set PROMETHEUS_URL or GRAFANA_URL}/api/datasources/proxy/uid/${PROMETHEUS_UID:?set PROMETHEUS_UID}/api/v1/query"
    token=$(grafana_token) || { echo "ERROR: no Grafana token (GRAFANA_SERVICE_ACCOUNT_TOKEN or install with SET_GRAFANA_TOKEN=1)" >&2; exit 1; }
fi
# header through curl --config on stdin: the token stays off the process list
auth() { if [ -n "${token:-}" ]; then printf 'header = "Authorization: Bearer %s"\n' "$token"; fi; }

query() { # expr instant
    auth | curl --config - "${curl_opts[@]}" "$url" --data-urlencode "query=$1" --data-urlencode "time=$2" \
    | jq -r '[.data.result[] | "\((.metric | to_entries | map(.value) | join("|")) // "" | if . == "" then "total" else . end)=\(.value[1] | tonumber | . * 100 | round / 100)"] | join("  ")'
}

echo "Windows of $min min ending at: now=$(date -d @"$now" '+%Y-%m-%d %H:%M')  before=$(date -d @"$before" '+%Y-%m-%d %H:%M')  yesterday=$(date -d @$(( now - 86400 )) '+%Y-%m-%d %H:%M')"
while IFS=$'\t' read -r name expr; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    expr="${expr//\$W_MIN/$min}"; expr="${expr//\$W/[${min}m]}"; expr="${expr//\$C/${C:-}}"
    e_now="${expr//\$OFF/}"; e_yesterday="${expr//\$OFF/ offset 1d}"
    echo "== $name"
    echo "   now:       $(query "$e_now" "$now")"
    echo "   before:    $(query "$e_now" "$before")"
    echo "   yesterday: $(query "$e_yesterday" "$now")"
done < "$conf"
