# Thread dumps of a JVM: --count dumps (default 3), --interval seconds apart (default 10), each with the CPU per
# thread at that moment (top -H; the "nid" of a HotSpot dump is the thread id in hex).
# HotSpot: jcmd Thread.print (or jstack). OpenJ9/IBM: kill -3, which writes a javacore*.txt where the JVM is
# configured to (working directory by default); the script picks up the new files. kill -3 does not stop the JVM.
# Impact: a dump takes a safepoint of milliseconds to a few hundred ms with thousands of threads.
pid=$(rd_pid); rd_meta "$pid"; rd_check_owner "$pid"
count=${RD_COUNT:-3}; interval=${RD_INTERVAL:-10}
jcmd=$(rd_tool jcmd "$pid"); jstack=$(rd_tool jstack "$pid")
openj9=no; rd_is_openj9 "$pid" && openj9=yes
mark="$RD_OUT/.start"; touch "$mark"
i=1
while [ "$i" -le "$count" ]; do
    t=$(now)
    command -v top >/dev/null 2>&1 && top -b -H -n 1 -p "$pid" 2>/dev/null | head -60 > "$RD_OUT/top-threads-$i-$t.txt" || true
    if [ "$openj9" = no ] && [ -n "$jcmd" ] && "$jcmd" "$pid" Thread.print -l > "$RD_OUT/threaddump-$i-$t.txt" 2>&1; then
        log "dump $i/$count with jcmd"
    elif [ "$openj9" = no ] && [ -n "$jstack" ] && "$jstack" -l "$pid" > "$RD_OUT/threaddump-$i-$t.txt" 2>&1; then
        log "dump $i/$count with jstack"
    else
        rm -f "$RD_OUT/threaddump-$i-$t.txt"
        kill -3 "$pid" || die "kill -3 failed (another user? --as)"
        log "dump $i/$count with kill -3"
    fi
    [ "$i" -lt "$count" ] && sleep "$interval"
    i=$((i + 1))
done

# kill -3: javacores (OpenJ9/IBM) in the working directory, IBM_JAVACOREDIR or the -Xdump path
if ! ls "$RD_OUT"/threaddump-* >/dev/null 2>&1; then
    sleep 3
    dirs="$(readlink "/proc/$pid/cwd" 2>/dev/null || true) ${IBM_JAVACOREDIR:-} /tmp $(rd_args "$pid" | grep -oE 'file=[^, ]+' | sed 's/file=//; s/[^/]*$//' || true)"
    found=0
    for d in $dirs; do
        [ -d "$d" ] || continue
        for f in $(find "$d" -maxdepth 1 -name 'javacore*.txt' -newer "$mark" 2>/dev/null); do cp "$f" "$RD_OUT/" && found=$((found + 1)); done
    done
    if [ "$found" -eq 0 ]; then
        log "no javacore found in: $dirs"
        log "HotSpot without jcmd/jstack writes the kill -3 dump to the JVM's standard output (its console log): collect it from there"
    else log "$found javacore file(s) collected"; fi
fi
rd_emit
