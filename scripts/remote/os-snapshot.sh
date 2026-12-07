# Host or container snapshot around the JVM, no impact: load, CPU per thread of the JVM (top -H), memory, disk,
# TCP connection states, process limits and open files, container cgroup limits. --pid/--match pick the JVM; when
# there is no java process, only the host part is collected.
pid=$( (rd_pid) 2>/dev/null || true)
[ -n "$pid" ] && rd_meta "$pid"
o="$RD_OUT"
run() { f="$1"; shift; command -v "$1" >/dev/null 2>&1 && "$@" > "$o/$f" 2>&1 || true; }
run uptime.txt uptime
run vmstat.txt vmstat 1 5
run free.txt free -m
run df.txt df -hP
run top.txt top -b -n 1
[ -n "$pid" ] && run top-threads.txt top -b -H -n 1 -p "$pid"
run ss-summary.txt ss -s
command -v ss >/dev/null 2>&1 && ss -tan 2>/dev/null | awk 'NR > 1 {print $1}' | sort | uniq -c > "$o/tcp-states.txt" || true
command -v ss >/dev/null 2>&1 || { command -v netstat >/dev/null 2>&1 && netstat -tan 2>/dev/null | awk '/^tcp/ {print $6}' | sort | uniq -c > "$o/tcp-states.txt" || true; }
ps -eo pid,user,pcpu,pmem,rss,nlwp,etime,args 2>/dev/null | rd_mask | cut -c1-300 > "$o/ps.txt" || true
if [ -n "$pid" ]; then
    [ -r "/proc/$pid/limits" ] && cp "/proc/$pid/limits" "$o/limits.txt"
    [ -r "/proc/$pid/status" ] && cp "/proc/$pid/status" "$o/proc-status.txt"
    ls -l "/proc/$pid/fd" 2>/dev/null | awk '{print $NF}' | sed -E 's/[0-9]+/N/g' | sort | uniq -c | sort -rn | head -30 > "$o/open-files-by-kind.txt" || true
fi
for f in /sys/fs/cgroup/cpu.max /sys/fs/cgroup/memory.max /sys/fs/cgroup/memory.current /sys/fs/cgroup/cpu.stat \
         /sys/fs/cgroup/memory/memory.limit_in_bytes /sys/fs/cgroup/memory/memory.usage_in_bytes /sys/fs/cgroup/cpu/cpu.cfs_quota_us; do
    [ -r "$f" ] && echo "$f: $(tr '\n' ' ' < "$f")" >> "$o/cgroup.txt"
done
rd_emit
