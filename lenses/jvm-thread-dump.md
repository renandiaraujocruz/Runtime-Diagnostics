# Lens: JVM thread dump (HotSpot, OpenJ9/IBM J9)

## Collection (say exactly this when it is missing; run it yourself only with access and authorization)

- **How many and when**: 3 to 5 dumps **5 to 10 s** apart, **during the symptom**, on the problematic server and,
  if possible, on a healthy one for comparison.
- **HotSpot** (OpenJDK, Oracle): `jcmd <pid> Thread.print -l > td-$(date +%H%M%S).txt`; alternatives `jstack -l <pid>`
  or `kill -3 <pid>` (goes to the JVM's stdout/log). Kubernetes: `kubectl exec <pod> -- jcmd 1 Thread.print -l`.
- **OpenJ9 / IBM J9** (traditional WebSphere, Liberty with IBM Java/Semeru): `kill -3 <pid>` or `jcmd <pid> Dump.java`
  writes `javacore.*.txt` to the profile's working directory; on WebSphere, also through wsadmin
  (`references/websphere.md`). In some environments the dump goes to `native_stderr.log`.
- **Virtual threads (JDK 21+)**: `jcmd <pid> Thread.dump_to_file -format=json <file>`.
- **Together with the dumps**: CPU per thread (`top -H -p <pid>`; convert the TID to hexadecimal = `nid`), GC log and
  request rate for the same minute.

## Pre-processing

- `scripts/thread_dump_summary.py <dumps...> [--json] [--app <regex>]` — HotSpot and javacore, several dumps (or one
  file with several). Per dump: states, pools by name prefix, most frequent stack signatures, contended monitors with
  owner, deadlocks. Across dumps: growth in thread count, **stuck** threads (same state and same frames in all of
  them) and top CPU consumers (HotSpot JDK 11+).
- `scripts/thread-dump.sh <file> [application-regex]` — alternative without Python (HotSpot, javacore and J9 text
  `dumpThreads`). Summarizes **what the threads are doing** (reading the database, reading the network, monitor lock,
  classloader lock, processing XML, application code, idle) and the first application frame in blocked and running
  threads.
- If the session has another dump analysis tool or canvas, suggest it to the user: it usually adds visual navigation
  and comparison between cases.
- Never load a large file into the context whole: work from the summary and quote short excerpts.

## What to look for

- **Deadlock** ("Found one Java-level deadlock" on HotSpot; `Deadlock detected` section in the javacore) → definitive.
- Many **BLOCKED** threads on the same monitor → lock contention; find the **owner** and what it is doing. Owner also
  blocked = chain; owner in I/O = lock held during I/O.
- **Classloader lock** (`ClassLoader.loadClass` in BLOCKED) → repeated class loading (e.g. XML factories created on
  every call, `lenses/java-antipatterns.md`).
- Whole pool in `WAITING`/`TIMED_WAITING` in `getConnection` (Hikari, DBCP, WebSphere J2C pool) → connection pool
  exhausted; check the database and the connection **hold time** before growing the pool.
- Many `RUNNABLE` threads in `socketRead0`/`SocketInputStream.read` → slow dependency; with the JDBC driver on the
  stack = waiting on the database; with no timeout configured = risk of hanging the pool.
- Hot `RUNNABLE` threads on the same frames in every dump → CPU loop, regex, serialization, XML; confirm with CPU per
  thread.
- Request threads in `Future.get`/`CompletableFuture.get` without a timeout → saturated executor.
- Thread count growing between dumps → thread leak (executor per request, client not closed).
- Web threads all busy with low CPU → waiting on something external; with high CPU → working.
- Virtual threads: *pinning* (`synchronized` + blocking I/O).

Correlate each pattern with metrics (latency, pool, database waits) before concluding.
