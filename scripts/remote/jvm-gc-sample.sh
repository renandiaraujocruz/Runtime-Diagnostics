# GC behaviour over time: jstat -gcutil every --interval seconds (default 5) for --seconds (default 300), with a
# timestamp column. No impact. Without jstat (some JREs, OpenJ9 8): jcmd GC.heap_info at each interval.
pid=$(rd_pid); rd_meta "$pid"; rd_check_owner "$pid"
interval=${RD_INTERVAL:-5}; seconds=${RD_SECONDS:-300}
samples=$((seconds / interval)); [ "$samples" -ge 1 ] || samples=1
jstat=$(rd_tool jstat "$pid"); jcmd=$(rd_tool jcmd "$pid")
log "sampling GC for ${seconds}s every ${interval}s"
if [ -n "$jstat" ] && "$jstat" -gcutil -t "$pid" 1000 1 > /dev/null 2>&1; then
    { echo "# started $(date '+%Y-%m-%d %H:%M:%S %z'); Timestamp = seconds since JVM start"
      "$jstat" -gcutil -t "$pid" "$((interval * 1000))" "$samples"; } > "$RD_OUT/jstat-gcutil.txt" 2>&1
    "$jstat" -gccapacity "$pid" > "$RD_OUT/jstat-gccapacity.txt" 2>&1 || true
elif [ -n "$jcmd" ]; then
    i=0
    while [ "$i" -lt "$samples" ]; do
        { echo "=== $(date '+%Y-%m-%d %H:%M:%S %z')"; "$jcmd" "$pid" GC.heap_info; } >> "$RD_OUT/gc-heap-info.txt" 2>&1
        i=$((i + 1)); [ "$i" -lt "$samples" ] && sleep "$interval"
    done
else die "neither jstat nor jcmd next to the JVM: use the GC log (lenses/jvm-gc-log.md)"; fi
rd_emit
