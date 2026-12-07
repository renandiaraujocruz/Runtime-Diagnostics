# Lens: JVM memory (heap dump, histogram, native memory)

Heap dumps are binary and huge: **never** read an `.hprof`/`.phd` into the context. Analyze reports generated from
it.

## Collection (say exactly this when it is missing; run it only with access and authorization)

- **Warn first**: a heap dump **pauses the JVM** (seconds to minutes), is as large as the used heap and contains
  **sensitive data**. Prefer a server out of the load balancer or a quiet time.
- **HotSpot**: `jcmd <pid> GC.heap_dump /path/heap.hprof`; automatic with
  `-XX:+HeapDumpOnOutOfMemoryError -XX:HeapDumpPath=/dumps`.
- **OpenJ9 / IBM J9**: `jcmd <pid> Dump.heap` or `-Xdump:heap` (PHD format; `-Xdump:system` produces a core for MAT
  with DTFJ). On WebSphere, `generateHeapDump` through wsadmin.
- **Cheap alternative**: class histogram `jcmd <pid> GC.class_histogram > histo-<time>.txt`
  (or `jmap -histo:live`). Take 2 or 3 over time to see growth. It is cheaper than a heap dump but **not free**: the
  live count forces a full GC, and on JDK 8 the G1 full GC is single-threaded. A real case: about 6 s of pause per
  histogram or heap dump with 1 GB live, 22 million objects and 1 GC thread. `--no-gc` (`-all`) avoids the pause
  and counts garbage too.
- **Native memory** (high RSS with a normal heap): `-XX:NativeMemoryTracking=summary` +
  `jcmd <pid> VM.native_memory summary` (HotSpot); `-Xdump:java` + the `NATIVEMEMINFO` section of the javacore (OpenJ9).

## Pre-processing

`scripts/heap_dump_report.sh <heap.hprof>` (Linux/macOS/Git Bash/WSL) or `scripts/heap_dump_report.ps1` (Windows)
runs Eclipse MAT headless (Leak Suspects, Top Components, System Overview) when it finds `MAT_HOME` or
`ParseHeapDump`, and converts the HTML reports to text. Secrets in the JVM command line and system properties are masked
in the text; the `.hprof`, its indexes and the `.zip` reports are not: keep them out of the investigation folder and
delete them at the end. MAT in a container (any image with `/opt/mat`): mount the dump folder read-write (MAT writes
its indexes next to the dump) and run `MAT_HOME=/opt/mat MAT_XMX=8g bash heap_dump_report.sh /heap/<file>.hprof`
with `--network none`; when the launcher lacks the execute bit, the script starts Equinox with `java -jar`. Cost: 19 min
with 4 CPUs for a 1.7 GB dump and 22 million objects. With the indexes built, OQL queries take seconds
(`-command="oql \"SELECT ...\"" -format=csv -unzip org.eclipse.mat.api:query`), for example who holds a class:
`SELECT classof(r).@name FROM OBJECTS ( SELECT OBJECTS inbounds(t) FROM java.util.Timer t ) r`. With histograms, it shows the largest classes and the growth
from the first to the last. Without MAT, it explains how to get it and falls back to the histogram. For OpenJ9
PHD/core files, MAT needs the DTFJ plugin. If the session has another tool or canvas that reads these formats,
suggest it to the user.

## What to look for

- **Leak suspect**: one object/class retaining a large part of the heap; follow the path to the GC roots (static
  collections, caches without expiry, `ThreadLocal`, listeners never removed, HTTP sessions).
- **Growth between histograms**: classes whose instance count only goes up.
- **Large `byte[]`/`char[]`/`String`**: whole payload in memory, logging huge objects, unbounded query (ORM fetching
  every row).
- Many duplicate strings or boxed primitives → efficiency opportunity.
- Heap fine, RSS high → native memory (direct buffers, threads, metaspace, JNI): NMT and container limits.
- Correlate with GC (`lenses/jvm-gc-log.md`): old gen floor after GC rising over time = leak.
