#!/usr/bin/env bash
# Converts the JSON result of a database MCP into CSV with a header.
# Accepts: a list of objects (JDBC/DB2 MCP), {"data":{"statements":[{"rows":[...]}]}} (dbhub, uses the
# last statement) or {"rows":[...]}. Column order follows the first object; names are lowercased so the
# same CSV comes out of SQL Server and DB2 (TIME/time, VALUE/value).
# Usage: rows-to-csv.sh result.json > out.csv     (or from standard input)
set -euo pipefail
export LC_ALL=C.UTF-8

jq -r '
  def rows: if type == "array" then .
            elif .data.statements? then (.data.statements | last | .rows)
            elif .rows? then .rows
            elif .data.rows? then .data.rows
            else error("unrecognized format") end;
  rows as $l
  | if ($l | length) == 0 then empty else
      ($l[0] | keys_unsorted) as $cols
      | ($cols | map(ascii_downcase) | @csv),
        ($l[] | [ .[$cols[]] | if type == "string" then (rtrimstr(" ")) else . end ] | @csv)
    end' "${1:--}"
