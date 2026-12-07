#!/usr/bin/env bash
# Summarizes a Java thread dump: states per pool, what the threads are doing, contended locks,
# lock owners and the first application frame in blocked and running threads.
# Fallback for when Python is not available (thread_dump_summary.py is the richer parser).
#
# Accepted formats (auto-detected):
#   - IBM J9 "dumpThreads" text (Thread=... Status=... / Monitor=... / Owner=...), e.g. native_stderr.log
#   - IBM/OpenJ9 javacore (3XMTHREADINFO / 3XMTHREADBLOCK / 4XESTACKTRACE)
#   - HotSpot jstack / jcmd Thread.print / kill -3 ("name" ... java.lang.Thread.State: ...)
#
# Usage: thread-dump.sh <file> [application-package-regex]
#   The regex identifies application frames (e.g. 'com/acme/|myapp/'). Without it, the first frame
#   outside the JDK and the common server/library packages (java, javax, jdk, sun, com/ibm,
#   com/sun, org/apache, org/eclipse, org/jboss, org/wildfly, org/xnio, io/undertow, io/netty...) counts as application.
# With several dumps in the same file, analyzes them together (counts add up); split them if needed.
set -euo pipefail
export LC_ALL=C

file="${1:?dump file}"; app="${2:-}"

awk -v APP="$app" '
function pool(n) { sub(/^"/, "", n); sub(/".*$/, "", n); sub(/[ :#-]*[0-9]+$/, "", n); sub(/[ :]+$/, "", n); return n == "" ? "(unnamed)" : n }
function normalize_frame(f) {
    sub(/^[ \t]*(4XESTACKTRACE)?[ \t]*at /, "", f); gsub(/\./, "/", f); sub(/\(.*/, "", f); return f
}
function is_app(f) {
    if (APP != "") return f ~ APP
    return f !~ /^(java|javax|jdk|sun|com\/ibm|com\/sun|org\/apache|org\/eclipse|org\/w3c|org\/xml|org\/omg|org\/jboss|org\/wildfly|org\/xnio|io\/undertow|com\/arjuna|org\/jgroups|org\/infinispan|io\/netty|okhttp3|okio|io\/opentelemetry|org\/jolokia|org\/hibernate|org\/springframework)\//
}
function close_thread() {
    if (name == "") return
    total++; p = pool(name); st[state]++
    cat = "other"
    if (stack ~ /socketRead|SocketInputStream\/read|NioSocketImpl|SocketDispatcher\/read/)
        cat = (stack ~ /sqlserver|db2\/jcc|jdbc|oracle\/jdbc|postgresql/) ? "reading_database" : "reading_network"
    else if (state == "BLOCKED" && stack ~ /ClassLoader\/loadClass/) cat = "classloader_lock"
    else if (state == "BLOCKED") cat = "monitor_lock"
    else if (stack ~ /xerces|xpath|xml\/dtm|xalan|javax\/xml/) cat = "processing_xml"
    else if (first_app == "" && (state == "PARKED" || state == "WAITING" || state == "SLEEPING")) cat = "idle"
    else if (first_app != "") cat = "application_code"
    by_pool[p " | " state " | " cat]++
    if (state == "BLOCKED") {
        blocked++; m = monitor == "" ? "(monitor not reported)" : monitor
        by_monitor[m]++
        if (owner != "") { by_owner[owner " | " m]++; blocked_by[clean_name] = owner }
        if (first_app != "") app_blocked[first_app]++
    }
    if (state == "RUNNING" && first_app != "") app_running[first_app]++
    top[clean_name] = top_frame; state_of[clean_name] = state
    name = ""
}
function start(n, e) {
    close_thread(); name = n; clean_name = n; sub(/^"/, "", clean_name); sub(/".*$/, "", clean_name); sub(/ \(0x?[0-9A-Fa-f]+\)$/, "", clean_name)
    state = e; monitor = ""; owner = ""; stack = ""; first_app = ""; top_frame = ""
}
function frame(f) {
    f = normalize_frame(f); stack = stack " " f
    if (top_frame == "") top_frame = f
    if (first_app == "" && is_app(f)) first_app = f
}
# --- IBM dumpThreads (text)
/^Thread=/ {
    n = $0; sub(/^Thread=/, "", n); e = n; sub(/ \([0-9A-Fa-f]+\) Status=.*/, "", n); sub(/.*Status=/, "", e)
    e = toupper(e); if (e != "PARKED" && e != "WAITING" && e != "BLOCKED" && e != "SLEEPING") e = "RUNNING"
    start(n, e); next
}
/^Monitor=/ { m = $0; sub(/^Monitor=[0-9A-Fa-f]+ \(/, "", m); sub(/ @ .*$/, "", m); sub(/\)$/, "", m); sub(/^Object monitor for /, "", m); monitor = m; next }
/^Owner=/   { d = $0; sub(/^Owner=/, "", d); sub(/\(.*$/, "", d); owner = d; next }
# --- IBM javacore
/^3XMTHREADINFO +Anonymous native thread/ { close_thread(); next }
/^3XMTHREADINFO / {
    n = $0; sub(/^3XMTHREADINFO[ \t]+"/, "", n); sub(/".*$/, "", n)
    e = $0; sub(/.*state:/, "", e); sub(/,.*$/, "", e)
    e = (e == "B") ? "BLOCKED" : (e == "P") ? "PARKED" : (e == "CW") ? "WAITING" : (e == "S") ? "SLEEPING" : "RUNNING"
    start(n, e); next
}
/^3XMTHREADBLOCK / {
    m = $0; sub(/.*(Blocked on|Parked on|Waiting on): */, "", m); d = m
    sub(/ Owned by.*$/, "", m); sub(/@0x[0-9A-Fa-f]+$/, "", m); monitor = m
    if (d ~ /Owned by: *"/) { sub(/.*Owned by: *"/, "", d); sub(/".*$/, "", d); owner = d }
    next
}
/^4XESTACKTRACE / { frame($0); next }
# --- HotSpot jstack
/^"[^"]+".*(tid=|#[0-9]+)/ { n = $0; sub(/^"/, "", n); sub(/".*$/, "", n); start(n, "RUNNING"); next }
/^[ \t]+java\.lang\.Thread\.State: / {
    e = $0; sub(/.*State: /, "", e); sub(/ .*$/, "", e)
    state = (e == "BLOCKED") ? "BLOCKED" : (e == "WAITING" || e == "TIMED_WAITING") ? ($0 ~ /parking/ ? "PARKED" : ($0 ~ /sleeping/ ? "SLEEPING" : "WAITING")) : "RUNNING"
    next
}
/^[ \t]+- waiting to lock / { m = $0; sub(/.*\(a /, "", m); sub(/\).*$/, "", m); monitor = m; next }
/^[ \t]+at / { if (name != "") frame($0); next }
END {
    close_thread()
    # HotSpot does not name the owner on the blocked thread; resolving it from "- locked" is beyond plain awk
    printf "THREADS: %d   ", total; for (e in st) printf "%s=%d  ", e, st[e]; print ""
    print "\n== Pool | state | what it is doing (count)"
    for (k in by_pool) printf "%5d  %s\n", by_pool[k], k | "sort -k1,1nr"; close("sort -k1,1nr")
    if (blocked > 0) {
        print "\n== Contended locks (threads blocked per monitor)"
        for (k in by_monitor) printf "%5d  %s\n", by_monitor[k], k | "sort -k1,1nr"; close("sort -k1,1nr")
        print "\n== Lock owners (owner | monitor) and what the owner is doing"
        for (k in by_owner) { split(k, x, " \\| "); d = x[1]
            printf "%5d  %s  -> owner %s, top: %s%s\n", by_owner[k], k, (d in state_of ? state_of[d] : "?"), (d in top ? top[d] : "?"), (d in blocked_by ? "  [the owner is also blocked by " blocked_by[d] "]" : "") | "sort -k1,1nr" }
        close("sort -k1,1nr")
        print "\n== First application frame in BLOCKED threads"
        for (k in app_blocked) printf "%5d  %s\n", app_blocked[k], k | "sort -k1,1nr | head -20"; close("sort -k1,1nr | head -20")
    }
    print "\n== First application frame in running threads (RUNNING)"
    for (k in app_running) printf "%5d  %s\n", app_running[k], k | "sort -k1,1nr | head -20"; close("sort -k1,1nr | head -20")
}' "$file"
