#!/usr/bin/env bash
# Fills the {{NAME}} placeholders of a SQL template and writes the result to standard output.
# Usage: fill-template.sh <template.sql> NAME=value [NAME=value ...] > script.sql
# Fails if any placeholder is left without a value, so the DBA never gets an incomplete script.
# Not for passwords: the password is typed by whoever runs it (SQL Server: -v PASSWORD=...; DB2: OS user).
set -euo pipefail
export LC_ALL=C.UTF-8

template="${1:?template}"; shift
text=$(cat "$template")
for pair in "$@"; do
    name="${pair%%=*}"; value="${pair#*=}"
    [[ "$name" =~ ^[A-Z0-9_]+$ ]] || { echo "invalid name: $name" >&2; exit 1; }
    text="${text//\{\{$name\}\}/$value}"
done
missing=$(grep -o '{{[A-Z0-9_]*}}' <<<"$text" | sort -u | tr '\n' ' ' || true)
[ -z "$missing" ] || { echo "missing values for: $missing" >&2; exit 1; }
printf '%s\n' "$text"
