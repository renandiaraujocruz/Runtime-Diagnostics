#!/usr/bin/env bash
# Runs one of the known collection scripts of this folder on a remote JVM host or container and brings the
# results back. The script travels through stdin (nothing is copied or installed on the target) and the
# results come back as a tar.gz stream, extracted into --out.
#
# Usage:
#   run.sh <script> --target <target> [--as <user>] [--jump user@host] [--out <dir>] [--show] [--yes] [-- script options]
#     <script>   jvm-thread-dumps | jvm-info | jvm-gc-sample | jvm-histogram | jvm-heap-dump | os-snapshot
#     <target>   ssh:user@host[:port]                SSH (password, key or agent; --jump for a bastion)
#                kubectl:[context/]namespace/pod[:container]    kubectl exec (current login)
#                oc:[context/]namespace/pod[:container]         oc exec (current login)
#                local                               this machine
#     --as       runs as the JVM's user through "sudo -n -u" (attach needs the same user; sudo must not ask for
#                a password: otherwise log in as that user)
#     --show     prints exactly what would be sent (library + script + command) and stops: for review
#     --yes      does not ask for confirmation (only after the user approved this exact command)
#   Script options (after --): --pid N | --match TEXT, --count N, --interval S, --seconds S, --no-gc, --confirm-pause
#
# Credentials: typed by the user in this terminal when ssh/sudo/oc ask; never passed as arguments.
# Examples:
#   run.sh jvm-thread-dumps --target ssh:me@app01.example --as wasadmin -- --match server1 --count 3 --interval 10
#   run.sh jvm-info --target oc:shop/shop-api-7d9f6b-x2k4p --show
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
usage() { sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

script="${1:-}"; [ -n "$script" ] && [ "${script#-}" = "$script" ] || usage; shift
script="${script%.sh}"; [ -f "$here/$script.sh" ] && [ "${script#_}" = "$script" ] || { echo "unknown script: $script (see $here)" >&2; exit 1; }
target="" as="" jump="" out="" show=0 yes=0
while [ $# -gt 0 ]; do
    case "$1" in
        --target) target="$2"; shift 2;; --as) as="$2"; shift 2;; --jump) jump="$2"; shift 2;;
        --out) out="$2"; shift 2;; --show) show=1; shift;; --yes) yes=1; shift;;
        --) shift; break;;
        *) echo "unknown option: $1" >&2; usage;;
    esac
done
[ -n "$target" ] || { echo "--target is required" >&2; usage; }

q() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
remote_args=""; for a in "$@"; do remote_args="$remote_args $(q "$a")"; done
remote_cmd="sh -s --$remote_args"
[ -z "$as" ] || remote_cmd="sudo -n -u $(q "$as") $remote_cmd"

transport=()
case "$target" in
    ssh:*)
        dest="${target#ssh:}"; port=""
        if [[ "$dest" =~ ^(.+):([0-9]+)$ ]]; then dest="${BASH_REMATCH[1]}"; port="${BASH_REMATCH[2]}"; fi
        transport=(ssh -o ServerAliveInterval=30)
        [ -z "$port" ] || transport+=(-p "$port")
        [ -z "$jump" ] || transport+=(-J "$jump")
        transport+=("$dest" "$remote_cmd")
        label="${dest#*@}";;
    kubectl:*|oc:*)
        tool="${target%%:*}"; spec="${target#*:}"; ctx="" container=""
        if [[ "$spec" == */*/* ]]; then ctx="${spec%%/*}"; spec="${spec#*/}"; fi
        ns="${spec%%/*}"; pod="${spec#*/}"
        if [[ "$pod" == *:* ]]; then container="${pod#*:}"; pod="${pod%%:*}"; fi
        [ -n "$ns" ] && [ -n "$pod" ] && [ "$ns" != "$pod" ] || { echo "target: $tool:[context/]namespace/pod[:container]" >&2; exit 1; }
        transport=("$tool"); [ -z "$ctx" ] || transport+=(--context "$ctx")
        transport+=(-n "$ns" exec -i "$pod"); [ -z "$container" ] || transport+=(-c "$container")
        # exec passes arguments without a shell: run the remote command through sh -c
        transport+=(-- sh -c "$remote_cmd")
        label="$pod";;
    local) transport=(sh -c "$remote_cmd"); label=$(hostname);;
    *) echo "unknown target: $target" >&2; usage;;
esac

payload=$(mktemp); trap 'rm -f "$payload"' EXIT
cat "$here/_lib.sh" "$here/$script.sh" | tr -d '\r' > "$payload"
sum=$( (sha256sum "$payload" 2>/dev/null || shasum -a 256 "$payload") | cut -c1-16)
printable() { local s="" a; for a in "$@"; do s="$s $(q "$a")"; done; printf '%s' "${s# }"; }

echo "Script:  $script.sh (+ _lib.sh, $(wc -l < "$payload") lines, sha256 $sum)" >&2
echo "Target:  $target${as:+ as $as}" >&2
echo "Command: $(printable "${transport[@]}") < payload" >&2
sed -n '1,/^pid=/p' "$here/$script.sh" | grep '^#' | sed 's/^# \{0,1\}/  | /' >&2
if [ "$show" = 1 ]; then echo "----- payload -----"; cat "$payload"; exit 0; fi
if [ "$yes" != 1 ]; then
    read -r -p "Run it? [y/N] " answer < /dev/tty
    [[ "$answer" =~ ^[yYsS] ]] || { echo "cancelled" >&2; exit 1; }
fi

out="${out:-./remote-$label-$script-$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$out"
archive="$out/.results.tgz"
set +e
"${transport[@]}" < "$payload" > "$archive"
status=$?
set -e
# Archive through stdin: GNU tar reads "C:/..." (an absolute --out on Windows) as an rsh host ("Cannot connect to C:").
if [ -s "$archive" ] && tar -tzf - < "$archive" >/dev/null 2>&1; then
    tar -xzf - -C "$out" < "$archive" && rm -f "$archive"
    echo "Results in $out:" >&2; (cd "$out" && find . -type f ! -name '.*' | sed 's|^\./|  |' | sort) >&2
else
    rm -f "$archive"; rmdir "$out" 2>/dev/null || true
    echo "No results (exit $status). Messages above come from the target." >&2
fi
exit "$status"
