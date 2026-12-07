# JVM identification, no impact: version, flags, command line, uptime, heap summary, system properties
# (secrets masked), native memory summary when NMT is on (-XX:NativeMemoryTracking), resource limits.
pid=$(rd_pid); rd_meta "$pid"; rd_check_owner "$pid"
jcmd=$(rd_tool jcmd "$pid")
if [ -n "$jcmd" ]; then
    for c in VM.version VM.uptime VM.flags VM.command_line GC.heap_info VM.system_properties VM.native_memory; do
        f="$RD_OUT/$(echo "$c" | tr 'A-Z.' 'a-z-').txt"
        "$jcmd" "$pid" $c 2>&1 | rd_mask > "$f" || true
    done
    grep -q 'not enabled' "$RD_OUT/vm-native_memory.txt" 2>/dev/null && log "native memory tracking is off (-XX:NativeMemoryTracking=summary)"
else
    log "jcmd not found next to the JVM: only the command line and limits"
fi
[ -r "/proc/$pid/limits" ] && cp "/proc/$pid/limits" "$RD_OUT/limits.txt"
java=$(readlink "/proc/$pid/exe" 2>/dev/null || true)
[ -n "$java" ] && "$java" -version > "$RD_OUT/java-version.txt" 2>&1 || true
rd_emit
