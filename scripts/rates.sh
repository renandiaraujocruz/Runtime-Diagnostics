#!/usr/bin/env bash
# Per-second rate between two snapshots of counters (key,metric,value format, produced by
# scripts/sql/<db>/counters.sql on either database).
# Usage: rates.sh before.csv after.csv <seconds-between-snapshots> [key-regex-filter]
# Output: key,metric,before,after,delta,per_second - sorted by the largest delta of each metric.
# A counter that went down (restart/cache flush) gets an empty delta so it does not mislead.
set -euo pipefail
export LC_ALL=C.UTF-8

before="${1:?before.csv}"; after="${2:?after.csv}"; seconds="${3:?seconds}"; filter="${4:-.}"

FILTER="$filter" awk -F, -v s="$seconds" '
  BEGIN { filter = ENVIRON["FILTER"] }   # through the environment: -v would reinterpret regex backslashes
  function clean(x) { gsub(/^"|"$/, "", x); return x }
  FNR == 1 { next }                                   # header
  NR == FNR { a[clean($1) SUBSEP clean($2)] = clean($3); next }
  {
    c = clean($1); m = clean($2); v = clean($3); k = c SUBSEP m
    if (c !~ filter || !(k in a)) next
    d = v - a[k]
    if (d < 0) printf "%s,%s,%s,%s,,\n", c, m, a[k], v
    else       printf "%s,%s,%s,%s,%.0f,%.3f\n", c, m, a[k], v, d, d / s
  }' "$before" "$after" \
| sort -t, -k2,2 -k5,5gr \
| { echo "key,metric,before,after,delta,per_second"; cat; }
