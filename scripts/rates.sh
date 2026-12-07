#!/usr/bin/env bash
# Per-second rate between two snapshots of counters (key,metric,value format, produced by
# scripts/sql/<db>/counters.sql on either database).
# Usage: rates.sh before.csv after.csv [seconds-between-snapshots|auto] [key-regex-filter]
#   seconds: omitted or "auto" uses the meta|sample,epoch row of both files (database clock); give it
#            explicitly when the files have no such row.
# Output: key,metric,before,after,delta,per_second - sorted by the largest delta of each metric.
# A counter that went down (restart/cache flush) gets an empty delta so it does not mislead.
set -euo pipefail
export LC_ALL=C.UTF-8

before="${1:?before.csv}"; after="${2:?after.csv}"; seconds="${3:-auto}"; filter="${4:-.}"

sample_epoch() { awk -F, '{ gsub(/"/, "") } $1 == "meta|sample" && $2 == "epoch" { printf "%.0f", $3; exit }' "$1"; }
if [ "$seconds" = auto ]; then
    t0=$(sample_epoch "$before"); t1=$(sample_epoch "$after")
    [ -n "$t0" ] && [ -n "$t1" ] || { echo "ERROR: no meta|sample row in the files: give the interval in seconds" >&2; exit 1; }
    seconds=$(( t1 - t0 ))
    [ "$seconds" -gt 0 ] || { echo "ERROR: after.csv is not later than before.csv (${seconds}s)" >&2; exit 1; }
    echo "interval: ${seconds}s (from meta|sample)" >&2
fi

FILTER="$filter" awk -F, -v s="$seconds" '
  BEGIN { filter = ENVIRON["FILTER"] }   # through the environment: -v would reinterpret regex backslashes
  function clean(x) { gsub(/^"|"$/, "", x); return x }
  FNR == 1 { next }                                   # header
  NR == FNR { a[clean($1) SUBSEP clean($2)] = clean($3); next }
  {
    c = clean($1); m = clean($2); v = clean($3); k = c SUBSEP m
    if (c == "meta|sample" || c !~ filter || !(k in a)) next
    d = v - a[k]
    if (d < 0) printf "%s,%s,%s,%s,,\n", c, m, a[k], v
    else       printf "%s,%s,%s,%s,%.0f,%.3f\n", c, m, a[k], v, d, d / s
  }' "$before" "$after" \
| sort -t, -k2,2 -k5,5gr \
| { echo "key,metric,before,after,delta,per_second"; cat; }
