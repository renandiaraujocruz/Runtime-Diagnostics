# Lens: JVM GC log

## Collection

- **HotSpot (JDK 9+)**: `-Xlog:gc*,safepoint:file=gc.log:time,uptime,level,tags:filecount=5,filesize=20m`.
  JDK 8: `-XX:+PrintGCDetails -XX:+PrintGCDateStamps -Xloggc:gc.log`.
- **OpenJ9 / IBM J9**: `-Xverbosegclog:verbosegc.%Y%m%d.%H%M%S.%pid.txt,5,10000` (XML). On WebSphere, "Verbose
  garbage collection" in the JVM definition (requires a restart).
- Without a log, use the exporter's GC metrics (`jvm_gc_pause_seconds_*`, `jvm_gc_collection_seconds_*`) or the
  memory section of the javacore.

## What to look for

- **Time in GC** (% of wall-clock time) above ~5–10% sustained → memory pressure; above ~30% → the JVM does little
  besides collecting.
- **Long pauses** (pause p99) matching latency peaks or threads stalled in the dump.
- **Old gen floor** after each full GC rising over hours → leak (confirm with `lenses/jvm-heap.md`).
- **Frequent full GCs** with little gain per collection → heap too small for the load, or a leak.
- High **allocation rate** at load peaks → too many temporary objects (XML, serialization, strings).
- Long **safepoint** pauses without GC → another cause (deoptimization, dumps, biased locking revocation on old JDKs).
- Right after a restart the heap is empty and GC is light: compare stable windows (`lenses/window-comparison.md`).
