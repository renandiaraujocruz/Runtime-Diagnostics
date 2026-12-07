# runtime-diagnostics remote library: run.sh sends it before every collection script, through stdin, to
# "sh -s -- <options>" on the target (ssh, kubectl/oc exec or local). POSIX sh; Linux first (AIX/others: --pid).
# Contract: messages go to stderr; the collected files go to stdout as one tar.gz stream at the end
# (rd_emit). Nothing is installed or left on the target: the work folder is removed on exit.
# Options common to every script:
#   --pid N           JVM process id (default: the only java process; with several, lists them and stops)
#   --match TEXT      pick the java process whose command line contains TEXT (e.g. a server or jar name)
#   --count N  --interval S  --seconds S  --no-gc  --confirm-pause      script-specific, see each script
set -eu
RD_PID="" RD_MATCH="" RD_COUNT="" RD_INTERVAL="" RD_SECONDS="" RD_NOGC="" RD_CONFIRM=""
while [ $# -gt 0 ]; do
    case "$1" in
        --pid) RD_PID="$2"; shift 2 ;;
        --match) RD_MATCH="$2"; shift 2 ;;
        --count) RD_COUNT="$2"; shift 2 ;;
        --interval) RD_INTERVAL="$2"; shift 2 ;;
        --seconds) RD_SECONDS="$2"; shift 2 ;;
        --no-gc) RD_NOGC=1; shift ;;
        --confirm-pause) RD_CONFIRM=1; shift ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done

RD_HOST=$(hostname 2>/dev/null || uname -n)
log() { echo "[$RD_HOST] $*" >&2; }
die() { log "ERROR: $*"; exit 1; }
RD_OUT=$(mktemp -d "${TMPDIR:-/tmp}/rd.XXXXXX") || die "cannot create a work folder in ${TMPDIR:-/tmp}"
chmod 755 "$RD_OUT"   # the JVM may write here (heap dump, javacore) when it runs as another user
trap 'rm -rf "$RD_OUT"' EXIT INT TERM
now() { date '+%Y%m%d-%H%M%S'; }

# Masks values that look like secrets (-Dx.password=..., token=..., --secret ...): command lines and system
# properties often carry them.
rd_mask() { sed -E 's/((pass(word|wd)?|pwd|secret|token|credential|api[._-]?key|private[._-]?key)[A-Za-z0-9._-]*[=:][[:space:]]*)[^[:space:],;"]+/\1****/Ig'; }

# Java processes: Linux through /proc, elsewhere through ps
rd_java_pids() {
    if [ -r /proc/self/cmdline ]; then
        for d in /proc/[0-9]*; do
            p=${d#/proc/}
            [ "$p" = "$$" ] && continue
            c=$(cat "$d/comm" 2>/dev/null) || continue
            case "$c" in java|javaw|java.exe) ;; *) continue ;; esac
            if [ -n "$RD_MATCH" ]; then tr '\0' ' ' < "$d/cmdline" 2>/dev/null | grep -qF -- "$RD_MATCH" || continue; fi
            echo "$p"
        done
    else
        ps -eo pid=,comm=,args= | awk -v m="$RD_MATCH" '$2 ~ /(^|\/)java$/ && (m == "" || index($0, m)) {print $1}'
    fi
}
rd_args() { if [ -r "/proc/$1/cmdline" ]; then tr '\0' ' ' < "/proc/$1/cmdline"; else ps -o args= -p "$1"; fi; }

rd_pid() {
    if [ -n "$RD_PID" ]; then kill -0 "$RD_PID" 2>/dev/null || [ -d "/proc/$RD_PID" ] || die "process $RD_PID not found"; echo "$RD_PID"; return; fi
    pids=$(rd_java_pids)
    n=$(printf '%s\n' "$pids" | grep -c . || true)
    [ "$n" -gt 0 ] || die "no java process${RD_MATCH:+ matching '$RD_MATCH'} visible to $(id -un) (wrong host/container, or another user: --as)"
    if [ "$n" -gt 1 ]; then
        log "several java processes; choose one with --pid or --match:"
        for p in $pids; do log "  $p  $(rd_args "$p" | rd_mask | cut -c1-200)"; done
        exit 3
    fi
    echo "$pids"
}

# JDK tool next to the JVM that runs the process (PATH may have another Java or none)
rd_tool() { # name pid
    exe=$(readlink "/proc/$2/exe" 2>/dev/null || true)
    if [ -n "$exe" ]; then
        for t in "$(dirname "$exe")/$1" "$(dirname "$(dirname "$exe")")/bin/$1" "$(dirname "$(dirname "$(dirname "$exe")")")/bin/$1"; do
            [ -x "$t" ] && { echo "$t"; return; }
        done
    fi
    command -v "$1" 2>/dev/null || true
}

# Attach (jcmd, jstack, jstat) only works as the user that runs the JVM
rd_check_owner() {
    owner=$(stat -c %u "/proc/$1" 2>/dev/null || ps -o uid= -p "$1" | tr -d ' ')
    [ -z "$owner" ] || [ "$owner" = "$(id -u)" ] || [ "$(id -u)" = 0 ] ||
        log "WARNING: the JVM runs as uid $owner and this script as $(id -un) ($(id -u)); jcmd/jstat attach will fail: run with --as <JVM user>"
}

rd_is_openj9() { rd_args "$1" | grep -qiE 'openj9|j9vm|ibm' || { j=$(readlink "/proc/$1/exe" 2>/dev/null) && [ -n "$j" ] && "$j" -version 2>&1 | grep -qi 'openj9\|IBM J9'; }; }

rd_meta() { # pid -> metadata.txt (always included)
    {
        echo "host: $RD_HOST"; echo "collected_at: $(date '+%Y-%m-%d %H:%M:%S %z')"; echo "user: $(id -un)"
        echo "pid: $1"; echo "command: $(rd_args "$1" | rd_mask)"
        [ -r "/proc/$1/status" ] && grep -E '^(Threads|VmRSS|VmSize):' "/proc/$1/status"
        [ -d "/proc/$1/fd" ] && echo "open_fds: $(ls "/proc/$1/fd" 2>/dev/null | wc -l)"
    } > "$RD_OUT/metadata.txt" 2>/dev/null || true
}

rd_emit() { # sends everything collected as tar.gz on stdout
    log "sending $(du -sh "$RD_OUT" 2>/dev/null | cut -f1) of results"
    tar -C "$RD_OUT" -czf - .
}
# ---------------------------------------------------------------- script
