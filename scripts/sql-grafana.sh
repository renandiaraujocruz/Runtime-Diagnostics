#!/usr/bin/env bash
# Runs SQL through a Grafana SQL datasource (mssql, postgres, mysql or a DB2 plugin) and prints CSV.
# Useful when there is no database MCP or to validate queries in batch.
#
# Usage:
#   sql-grafana.sh <datasource-uid> <file.sql> [block]      # block = name after "-- @block"
#   sql-grafana.sh <uid> - <<< "SELECT 1 AS x"              # SQL from standard input
#   sql-grafana.sh <uid> queries.sql --list                 # lists the blocks of the file
#
# Variables: GRAFANA_URL (e.g. https://grafana.example) ; token from GRAFANA_SERVICE_ACCOUNT_TOKEN or the credential store.
# Output has a header; database errors go to stderr with exit code 2.
set -euo pipefail
# shellcheck source=scripts/mcp/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/mcp/common.sh"   # grafana_token: environment or credential store
# Git Bash rewrites arguments that look like paths (a PromQL "/" or a SQL comment reached the server mangled).
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'
export LC_ALL=C.UTF-8

uid="${1:?datasource uid}"; file="${2:?.sql file or -}"; block="${3:-}"
: "${GRAFANA_URL:?set GRAFANA_URL}"
token=$(grafana_token) || { echo "ERROR: no Grafana token (GRAFANA_SERVICE_ACCOUNT_TOKEN or install with SET_GRAFANA_TOKEN=1)" >&2; exit 1; }
# header through curl --config on stdin: the token stays off the process list
auth() { printf 'header = "Authorization: Bearer %s"\n' "$token"; }
curl_opts=(-s --fail-with-body -H "Content-Type: application/json")
# On Windows (schannel) the revocation check fails behind corporate proxies
[[ "$(uname -s)" == MINGW* || "$(uname -s)" == MSYS* ]] && curl_opts+=(--ssl-no-revoke)

if [ "$file" = "-" ]; then sql=$(cat); else sql=$(cat "$file"); fi

if [ "$block" = "--list" ]; then
    grep -o -- '-- @block [A-Za-z0-9_-]*' <<<"$sql" | cut -d' ' -f3; exit 0
fi
if [ -n "$block" ]; then
    sql=$(awk -v b="$block" '/^-- @block /{inside=($3==b); next} inside' <<<"$sql")
    [ -n "$sql" ] || { echo "block '$block' not found" >&2; exit 1; }
fi
# Drops line comments and the final ';' (the datasource runs a single statement)
sql=$(sed -e 's/--.*$//' <<<"$sql" | sed -e ':a;N;$!ba;s/;[[:space:]]*$//')

body=$(jq -n --arg s "$sql" --arg uid "$uid" \
    '{from:"now-1h",to:"now",queries:[{refId:"A",datasource:{uid:$uid},format:"table",rawQuery:true,rawSql:$s}]}')
response=$(auth | curl --config - "${curl_opts[@]}" -X POST --data "$body" "${GRAFANA_URL%/}/api/ds/query") || {
    jq -r '.results.A.error // .message // .' <<<"$response" >&2 2>/dev/null || echo "$response" >&2; exit 2; }

error=$(jq -r '.results.A.error // empty' <<<"$response")
[ -z "$error" ] || { echo "$error" >&2; exit 2; }

# Date columns arrive as epoch ms; they are printed as ISO 8601 without time zone: Grafana treats the
# database datetime as UTC, so the printed value is the one stored in the database (local or UTC)
jq -r '.results.A.frames[0] as $f
  | ($f.schema.fields | map(.name)) as $cols
  | ($f.schema.fields | map(.type == "time")) as $isdate
  | ($cols | @csv),
    (($f.data.values // []) as $v | if ($v|length)==0 then empty else
      range(0; $v[0]|length) as $i
      | [ range(0; $v|length) as $c | $v[$c][$i]
          | if $isdate[$c] and . != null then (. / 1000 | floor | todate | sub("Z$"; "")) else . end ]
      | @csv end)' <<<"$response"
