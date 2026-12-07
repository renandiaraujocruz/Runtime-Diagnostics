# Heap dump (HPROF on HotSpot; on OpenJ9/IBM, jcmd Dump.heap writes a PHD file).
# IMPACT: the JVM STOPS while it writes (seconds to minutes, proportional to the heap), the file is about the size
# of the used heap and it CONTAINS ALL DATA IN MEMORY (personal data, passwords, tokens). Refuses to run without
# --confirm-pause. Check free space where the work folder is (TMPDIR) first: the script compares it with the heap.
pid=$(rd_pid); rd_meta "$pid"; rd_check_owner "$pid"
[ -n "$RD_CONFIRM" ] || die "a heap dump pauses the JVM and copies its memory: run again with --confirm-pause once the user agreed"
jcmd=$(rd_tool jcmd "$pid")
[ -n "$jcmd" ] || die "jcmd not found next to the JVM"
used_kb=$(awk '/^VmRSS:/ {print $2}' "/proc/$pid/status" 2>/dev/null || echo 0)
free_kb=$(df -Pk "$RD_OUT" | awk 'NR == 2 {print $4}')
[ "${free_kb:-0}" -gt "${used_kb:-0}" ] || die "not enough space in $(dirname "$RD_OUT") (${free_kb} KB free, process uses ${used_kb} KB): set TMPDIR on the target to a larger disk"
f="$RD_OUT/heap-$RD_HOST-$pid-$(now)"
log "writing the heap dump (the JVM is paused meanwhile)"
if rd_is_openj9 "$pid"; then "$jcmd" "$pid" Dump.heap "$f.phd" >&2
else "$jcmd" "$pid" GC.heap_dump "$f.hprof" >&2; fi
ls -l "$RD_OUT" >&2
rd_emit
