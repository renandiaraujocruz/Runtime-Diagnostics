# Class histogram (objects and bytes per class), --count samples (default 1) --interval seconds apart (default
# 300): growth between samples points to the leak (scripts/heap_dump_report on two histograms).
# IMPACT: by default it counts live objects only, which forces a FULL GC (a pause of seconds on large heaps).
# --no-gc counts every object, without the GC (includes garbage; compare samples taken the same way).
pid=$(rd_pid); rd_meta "$pid"; rd_check_owner "$pid"
count=${RD_COUNT:-1}; interval=${RD_INTERVAL:-300}
jcmd=$(rd_tool jcmd "$pid"); jmap=$(rd_tool jmap "$pid")
i=1
while [ "$i" -le "$count" ]; do
    f="$RD_OUT/histogram-$i-$(now).txt"
    if [ -n "$jcmd" ]; then
        if [ -n "$RD_NOGC" ]; then "$jcmd" "$pid" GC.class_histogram -all > "$f" 2>&1; else "$jcmd" "$pid" GC.class_histogram > "$f" 2>&1; fi
    elif [ -n "$jmap" ]; then
        if [ -n "$RD_NOGC" ]; then "$jmap" -histo "$pid" > "$f" 2>&1; else "$jmap" -histo:live "$pid" > "$f" 2>&1; fi
    else die "neither jcmd nor jmap next to the JVM"; fi
    log "histogram $i/$count ($(wc -l < "$f") lines)"
    [ "$i" -lt "$count" ] && sleep "$interval"
    i=$((i + 1))
done
rd_emit
