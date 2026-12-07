#!/usr/bin/env bash
# Downloads a Prometheus series (directly or through Grafana's datasource proxy) as CSV time,series,value.
# The series gets the given name + the label values (e.g. ws_s|server1), as correlation.ps1 expects.
#
# Usage: prometheus-csv.sh <name> '<PromQL expr>' [start] [end] [step_s] >> series.csv
#   start/end: epoch, "now", "now-6h", "2026-11-19 10:00" (local time)   default: now-6h .. now
#   step_s: default 60
# Source (one of the two):
#   PROMETHEUS_URL=https://prometheus.example                      (direct API)
#   GRAFANA_URL + token (GRAFANA_SERVICE_ACCOUNT_TOKEN or the credential store) + PROMETHEUS_UID (Grafana proxy)
# The time,series,value header is printed by default; NO_HEADER=1 to append to an existing file.
# LABELS=pod,instance keeps only those labels in the series suffix, in that order (default: every label).
#   Use it to drop labels that change on restarts (the exporter pod, endpoint) and break pairing in correlation.ps1;
#   or aggregate in the expression itself: sum by (pod) (...).
set -euo pipefail
# shellcheck source=scripts/mcp/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/mcp/common.sh"   # grafana_token: environment or credential store
export LC_ALL=C.UTF-8
# Git Bash rewrites arguments that look like paths: "query=...}/1048576" reached Prometheus as
# "...}C:/Program Files/Git/1048576" (HTTP 400). No argument here is a path for a Windows program.
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'

name="${1:?name}"; expr="${2:?expression}"; from="${3:-now-6h}"; to="${4:-now}"; step="${5:-60}"

to_epoch() {
    case "$1" in
        now) date +%s ;;
        now-*) local q="${1#now-}" n u; n="${q%[smhd]}"; u="${q: -1}"
               case "$u" in s) m=1;; m) m=60;; h) m=3600;; d) m=86400;; esac
               echo $(( $(date +%s) - n * m )) ;;
        *[!0-9]*) date -d "$1" +%s ;;
        *) echo "$1" ;;
    esac
}
start=$(to_epoch "$from"); end=$(to_epoch "$to")
# Align to the step: series downloaded at different moments fall on the same minutes and can be joined
start=$(( start / step * step )); end=$(( end / step * step ))

curl_opts=(-s --fail-with-body -G)
[[ "$(uname -s)" == MINGW* || "$(uname -s)" == MSYS* ]] && curl_opts+=(--ssl-no-revoke)
if [ -n "${PROMETHEUS_URL:-}" ]; then
    url="${PROMETHEUS_URL%/}/api/v1/query_range"
else
    : "${GRAFANA_URL:?set PROMETHEUS_URL or GRAFANA_URL}"; : "${PROMETHEUS_UID:?set PROMETHEUS_UID}"
    url="${GRAFANA_URL%/}/api/datasources/proxy/uid/$PROMETHEUS_UID/api/v1/query_range"
    token=$(grafana_token) || { echo "ERROR: no Grafana token (GRAFANA_SERVICE_ACCOUNT_TOKEN or install with SET_GRAFANA_TOKEN=1)" >&2; exit 1; }
fi
# header through curl --config on stdin: the token stays off the process list
auth() { if [ -n "${token:-}" ]; then printf 'header = "Authorization: Bearer %s"\n' "$token"; fi; }

# "|| rc=$?": with set -e a failed curl inside $(...) would end the script with no message (exit 22)
rc=0
response=$(auth | curl --config - "${curl_opts[@]}" "$url" --data-urlencode "query=$expr" --data-urlencode "start=$start" \
    --data-urlencode "end=$end" --data-urlencode "step=$step") || rc=$?
[ "$rc" = 0 ] && [ "$(jq -r .status <<<"$response" 2>/dev/null)" = success ] || {
    echo "ERROR ($name, curl exit $rc): $(jq -r '.error // .' <<<"$response" 2>/dev/null || printf '%s' "$response")" >&2; exit 2; }

[ "${NO_HEADER:-0}" = 1 ] || echo "time,series,value"
jq -r --arg n "$name" --arg labels "${LABELS:-}" '
  ($labels | split(",") | map(select(. != ""))) as $keep
  | .data.result[]
  | (if ($keep | length) > 0 then [$keep[] as $k | .metric[$k] // ""]
     else [.metric | to_entries[] | select(.key != "__name__") | .value] end | join("|")) as $r
  | ($n + (if $r == "" then "" else "|" + $r end)) as $s
  | .values[] | select(.[1] != "NaN" and .[1] != "+Inf" and .[1] != "-Inf")
  | [ (.[0] | localtime | strftime("%Y-%m-%dT%H:%M:%S")), $s, (.[1] | tonumber) ] | @csv' <<<"$response"
