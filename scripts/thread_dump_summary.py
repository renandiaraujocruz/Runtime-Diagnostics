#!/usr/bin/env python3
"""Summarize one or more JVM thread dumps.

Formats (detected per dump): HotSpot (jstack / jcmd Thread.print / kill -3) and OpenJ9 / IBM J9 javacore
(kill -3, jcmd Dump.java, wsadmin dumpThreads). Frames are normalized to dotted names (com.foo.Bar.method).

Reports per dump: thread states, pools (by name prefix) and their states, top stack signatures,
contended monitors with owner, deadlocks, first application frame of BLOCKED and RUNNABLE threads;
across dumps: thread-count growth, threads stuck in the same non-idle state/frames, and top CPU consumers
(HotSpot cpu=...ms, JDK 11+; javacore "CPU usage total"). Stdlib only.

Usage: thread_dump_summary.py [--frames N] [--top N] [--app REGEX] [--json] dump1.txt [dump2.txt ...]
A single file may contain several dumps (e.g. a log with multiple kill -3 outputs).
--app: regex of application frames (e.g. 'br\\.gov\\.|com\\.mycompany\\.'); default: first frame outside the
JDK, application-server and common library packages.
"""
import argparse
import json
import re
import sys
from collections import Counter, defaultdict

HEADER_RE = re.compile(r'^"(?P<name>.*)"\s(?P<rest>.*)$')
STATE_RE = re.compile(r'^\s+java\.lang\.Thread\.State:\s+(?P<state>\w+)')
FRAME_RE = re.compile(r'^\s+at\s+(?P<frame>.+?)\s*$')
WAIT_LOCK_RE = re.compile(r'^\s+- waiting to lock <(?P<addr>0x[0-9a-f]+)>(?: \(a (?P<cls>[^)]+)\))?')
LOCKED_RE = re.compile(r'^\s+- locked <(?P<addr>0x[0-9a-f]+)>(?: \(a (?P<cls>[^)]+)\))?')
PARK_RE = re.compile(r'^\s+- parking to wait for\s+<(?P<addr>0x[0-9a-f]+)>(?: \(a (?P<cls>[^)]+)\))?')
WAITING_ON_RE = re.compile(r'^\s+- waiting on <(?P<addr>0x[0-9a-f]+)>')
CPU_RE = re.compile(r'\bcpu=(?P<cpu>[\d.]+)ms')
NID_RE = re.compile(r'\bnid=(?P<nid>0x[0-9a-f]+|\d+)')
DUMP_START_RE = re.compile(r'^Full thread dump', re.M)
DEADLOCK_RE = re.compile(r'^Found (?:one|\d+) Java-level deadlocks?:?.*?(?=^Found \d+ deadlocks?\.|\Z)', re.M | re.S)

# OpenJ9 / IBM J9 javacore
J9_DUMP_START_RE = re.compile(r'^0SECTION\s+TITLE', re.M)
J9_THREAD_RE = re.compile(r'^3XMTHREADINFO\s+"(?P<name>.*)"\s.*?\bstate:(?P<state>\w+)')
J9_ANON_THREAD_RE = re.compile(r'^3XMTHREADINFO\s+Anonymous native thread')
J9_NATIVE_ID_RE = re.compile(r'^3XMTHREADINFO1\s.*native thread ID:(?P<nid>0x[0-9A-Fa-f]+)')
J9_CPU_RE = re.compile(r'^3XMCPUTIME\s+CPU usage total:\s*(?P<secs>[\d.]+)\s*secs')
J9_BLOCK_RE = re.compile(r'^3XMTHREADBLOCK\s+(?P<kind>Blocked on|Parked on|Waiting on):\s*(?P<what>\S+)'
                         r'(?:\s+Owned by:\s*(?:"(?P<owner>[^"]*)"|(?P<unowned><unowned>|<unknown>)))?')
J9_FRAME_RE = re.compile(r'^4XESTACKTRACE\s+at\s+(?P<frame>.+?)\s*$')
J9_ENTERED_RE = re.compile(r'^5XESTACKTRACE\s+\(entered lock:\s*(?P<what>[^,)]+)')
J9_DEADLOCK_LINE_RE = re.compile(r'^(?:NULL\b|[2-4]LK(?:DEADLOCK|MONOBJECT|RAWMONITOR)\w*)')
J9_STATES = {"R": "RUNNABLE", "CW": "WAITING", "B": "BLOCKED", "P": "WAITING", "S": "SUSPENDED", "Z": "TERMINATED"}

NON_APP_PREFIXES = (
    "java.", "javax.", "jdk.", "sun.", "com.sun.", "com.ibm.", "org.apache.", "org.eclipse.", "org.w3c.",
    "org.xml.", "org.omg.", "org.springframework.", "org.hibernate.", "io.netty.", "org.jboss.", "io.undertow.",
    "com.zaxxer.", "com.microsoft.sqlserver.", "oracle.jdbc.", "org.postgresql.", "com.mysql.", "openj9.",
)

# Frames that mean "idle, waiting for work" — not interesting on their own. Thread.sleep/Object.wait are
# deliberately absent: a thread sleeping while holding a lock is often the culprit.
IDLE_MARKERS = (
    "ThreadPoolExecutor.getTask", "LinkedBlockingQueue.take", "LinkedBlockingQueue.poll",
    "SynchronousQueue", "ArrayBlockingQueue.take", "DelayedWorkQueue.take", "LinkedTransferQueue",
    "ForkJoinPool.awaitWork", "EPoll.wait", "EPollArrayWrapper.epollWait",
    "WindowsSelectorImpl", "KQueue.poll", "SelectorImpl.select", "ServerSocketChannelImpl.accept",
    "Socket.accept", "socketAccept", "ReferenceQueue.remove", "Reference.waitForReferencePendingList",
    "TaskQueue.take", "CleanerImpl.run",
    # IBM WebSphere / OpenJ9 idle workers
    "BoundedBuffer.waitGet", "AsyncLibrary.aio_getioev", "ResultHandler.runEventProcessingLoop",
    "AlarmThread.run", "SelectorImpl.doSelect",
)
# Idle only when right below the wait (top 3 frames): the same frames sit at the bottom of a thread running a task.
IDLE_TOP_MARKERS = (
    "TimerThread.mainLoop",                  # java.util.Timer waiting for the next task
    "EnhancedQueueExecutor$ThreadBody.run", # JBoss/WildFly (jboss-threads) pool worker waiting for a task
)


def pool_of(name):
    prev = None
    while prev != name:
        prev = name
        name = re.sub(r'[-_#.:\s]*\d+$', '', name)
    return name.rstrip(" :") or "(unnamed)"


def new_thread(name, state="UNKNOWN"):
    return {"name": name, "state": state, "frames": [], "waiting_lock": None, "locked": [], "released": set(),
            "parked_on": None, "cpu_ms": None, "nid": None, "owner_hint": None}


def j9_object(what):
    """'java/lang/Object@0x00000000E0A1B2C3' -> ('0x00000000e0a1b2c3', 'java.lang.Object')."""
    cls, _, addr = what.rpartition("@")
    if not cls:
        return what.lower(), None
    return addr.lower(), cls.replace("/", ".")


def is_javacore(text):
    return "3XMTHREADINFO" in text


def parse_javacore(text):
    threads, cur = [], None
    for line in text.splitlines():
        m = J9_THREAD_RE.match(line)
        if m:
            cur = new_thread(m.group("name"), J9_STATES.get(m.group("state"), m.group("state")))
            threads.append(cur)
            continue
        if J9_ANON_THREAD_RE.match(line) or line.startswith(("1XMTHDINFO", "0SECTION", "1LK", "2LK")):
            cur = None
            continue
        if cur is None:
            continue
        m = J9_FRAME_RE.match(line)
        if m:
            cur["frames"].append(m.group("frame").replace("/", "."))
            continue
        m = J9_ENTERED_RE.match(line)
        if m:
            cur["locked"].append(j9_object(m.group("what")))
            continue
        m = J9_BLOCK_RE.match(line)
        if m:
            obj = j9_object(m.group("what"))
            kind = m.group("kind")
            if kind == "Blocked on":
                cur["waiting_lock"] = obj
                cur["owner_hint"] = m.group("owner")
            elif kind == "Parked on":
                cur["parked_on"] = obj
            else:  # Waiting on (Object.wait releases the monitor)
                cur["released"].add(obj[0])
            continue
        m = J9_CPU_RE.match(line)
        if m:
            cur["cpu_ms"] = float(m.group("secs")) * 1000
            continue
        m = J9_NATIVE_ID_RE.match(line)
        if m:
            cur["nid"] = m.group("nid").lower()
    for t in threads:
        t["locked"] = [(a, c) for a, c in t["locked"] if a not in t["released"]]
        del t["released"]
    return mark_contention(threads), j9_deadlocks(text)


def j9_deadlocks(text):
    """Blocks starting at 1LKDEADLOCK, continued by NULL separators and 2LK..4LK deadlock/monitor lines."""
    blocks, cur = [], None
    for line in text.splitlines():
        if line.startswith("1LKDEADLOCK"):
            cur = [line]
            blocks.append(cur)
        elif cur is not None and J9_DEADLOCK_LINE_RE.match(line):
            cur.append(line)
        else:
            cur = None
    return ["\n".join(l for l in b if not re.fullmatch(r'NULL\s*-*\s*', l))[:3000] for b in blocks]


def parse_dump(text):
    if is_javacore(text):
        return parse_javacore(text)
    threads, cur = [], None
    for line in text.splitlines():
        h = HEADER_RE.match(line)
        if h and ("tid=" in line or "nid=" in line or " prio=" in line):
            cur = new_thread(h.group("name"))
            c = CPU_RE.search(line)
            if c:
                cur["cpu_ms"] = float(c.group("cpu"))
            n = NID_RE.search(line)
            if n:
                cur["nid"] = n.group("nid")
            threads.append(cur)
            continue
        if cur is None:
            continue
        if not line.strip():
            cur = None
            continue
        m = STATE_RE.match(line)
        if m:
            cur["state"] = m.group("state")
            continue
        m = FRAME_RE.match(line)
        if m:
            cur["frames"].append(m.group("frame"))
            continue
        m = WAIT_LOCK_RE.match(line)
        if m:
            cur["waiting_lock"] = (m.group("addr"), m.group("cls"))
            continue
        m = LOCKED_RE.match(line)
        if m:
            cur["locked"].append((m.group("addr"), m.group("cls")))
            continue
        m = PARK_RE.match(line)
        if m:
            cur["parked_on"] = (m.group("addr"), m.group("cls"))
            continue
        m = WAITING_ON_RE.match(line)
        if m:
            cur["released"].add(m.group("addr"))
    for t in threads:
        # Object.wait() releases the monitor, but jstack still prints "- locked" for the enclosing synchronized frame.
        t["locked"] = [(a, c) for a, c in t["locked"] if a not in t["released"]]
        del t["released"]
    deadlocks = [d.strip()[:3000] for d in DEADLOCK_RE.findall(text)]
    return mark_contention(threads), deadlocks


def split_dumps(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        text = f.read()
    start_re = J9_DUMP_START_RE if is_javacore(text) else DUMP_START_RE
    starts = [m.start() for m in start_re.finditer(text)]
    if len(starts) <= 1:
        return [(path, text)]
    starts.append(len(text))
    return [(f"{path}#{i + 1}", text[starts[i]:starts[i + 1]]) for i in range(len(starts) - 1)]


def is_internal(t):
    """JVM-internal threads (GC, compiler, VM thread...) have no Java frames."""
    return not t["frames"]


def mark_contention(threads):
    """Flags threads holding a monitor another thread is waiting for. Only those locks keep a thread out of
    "idle": NIO selectors always hold their own monitors (lockAndDoSelect) and on JDK 8 a TimerThread in
    Object.wait() still prints "- locked" without "- waiting on", so counting every held lock made idle
    selectors, acceptors and timers look stuck."""
    contended = {t["waiting_lock"][0] for t in threads if t["waiting_lock"]}
    for t in threads:
        t["holds_contended"] = any(a in contended for a, _ in t["locked"])
    return threads


def is_idle(t):
    if t["waiting_lock"] or t.get("holds_contended", bool(t["locked"])):
        return False
    head = " ".join(t["frames"][:8])
    top = " ".join(t["frames"][:3])
    return any(m in head for m in IDLE_MARKERS) or any(m in top for m in IDLE_TOP_MARKERS)


def is_noise(t):
    return is_internal(t) or is_idle(t)


def first_app_frame(t, app_re):
    for f in t["frames"]:
        if app_re.search(f) if app_re else not f.startswith(NON_APP_PREFIXES):
            return f
    return None


def summarize(label, threads, deadlocks, frames, top, app_re=None):
    states = Counter(t["state"] for t in threads)
    app_frames = {"BLOCKED": Counter(), "RUNNABLE": Counter()}
    for t in threads:
        if t["state"] in app_frames and not is_noise(t):
            f = first_app_frame(t, app_re)
            if f:
                app_frames[t["state"]][f] += 1
    pools = defaultdict(Counter)
    for t in threads:
        if not is_internal(t):
            pools[pool_of(t["name"])][t["state"]] += 1
    sigs = defaultdict(list)
    for t in threads:
        if is_noise(t):
            continue
        sig = (t["state"], tuple(t["frames"][:frames]))
        sigs[sig].append(t["name"])
    owners = {}
    for t in threads:
        for addr, cls in t["locked"]:
            owners[addr] = (t["name"], cls, t["state"], t["frames"][:3])
    by_name = {t["name"]: t for t in threads}
    waiters = defaultdict(list)
    for t in threads:
        if t["waiting_lock"]:
            addr, cls = t["waiting_lock"]
            waiters[addr].append(t["name"])
            # javacore names the owner on the blocked thread even when the owner's "entered lock" line is missing
            hint = t.get("owner_hint")
            if addr not in owners and hint:
                o = by_name.get(hint)
                owners[addr] = (hint, cls, o["state"] if o else None, o["frames"][:3] if o else [])
    parked = Counter(t["parked_on"][1] or t["parked_on"][0] for t in threads if t["parked_on"] and not is_noise(t))
    return {
        "dump": label,
        "threads": len(threads),
        "idle": sum(1 for t in threads if not is_internal(t) and is_idle(t)),
        "jvm_internal": sum(1 for t in threads if is_internal(t)),
        "states": dict(states.most_common()),
        "pools": sorted(({"pool": p, "total": sum(c.values()), "states": dict(c)} for p, c in pools.items()),
                        key=lambda x: -x["total"])[:top],
        "top_signatures": [
            {"count": len(names), "state": s, "frames": list(f), "examples": names[:5]}
            for (s, f), names in sorted(sigs.items(), key=lambda kv: -len(kv[1]))[:top]
        ],
        "contended_monitors": [
            {"monitor": addr, "waiters": len(names), "examples": names[:5],
             "owner": owners.get(addr, ("(owner not found)", None, None, []))[0],
             "class": owners.get(addr, (None, None, None, []))[1],
             "owner_state": owners.get(addr, (None, None, None, []))[2],
             "owner_frames": owners.get(addr, (None, None, None, []))[3]}
            for addr, names in sorted(waiters.items(), key=lambda kv: -len(kv[1]))[:top]
        ],
        "parked_on": dict(parked.most_common(top)),
        "app_frames": {s: dict(c.most_common(top)) for s, c in app_frames.items() if c},
        "deadlocks": deadlocks,
    }


def cross_dump(parsed, top):
    if len(parsed) < 2:
        return {}
    by_name = [{t["name"]: t for t in threads} for _, threads, _ in parsed]
    stuck = []
    for name, t0 in by_name[0].items():
        seq = [d.get(name) for d in by_name]
        if any(t is None for t in seq) or is_noise(t0):
            continue
        key0 = (t0["state"], tuple(t0["frames"][:3]))
        if all((t["state"], tuple(t["frames"][:3])) == key0 for t in seq):
            stuck.append({"thread": name, "state": t0["state"], "frames": t0["frames"][:3], "dumps": len(seq)})
    cpu = []
    first, last = by_name[0], by_name[-1]
    for name, t in last.items():
        if name in first and t["cpu_ms"] is not None and first[name]["cpu_ms"] is not None:
            delta = t["cpu_ms"] - first[name]["cpu_ms"]
            if delta > 0:
                cpu.append({"thread": name, "cpu_delta_ms": round(delta, 1), "state": t["state"], "frames": t["frames"][:3]})
    cpu.sort(key=lambda x: -x["cpu_delta_ms"])
    return {
        "thread_counts": [len(threads) for _, threads, _ in parsed],
        "stuck_non_idle": sorted(stuck, key=lambda x: (x["state"], x["thread"]))[: top * 3],
        "stuck_total": len(stuck),
        "top_cpu_delta": cpu[:top],
    }


def to_markdown(per_dump, cross):
    out = ["# Thread dump summary", ""]
    previous_deadlocks = None
    for d in per_dump:
        out += [f"## {d['dump']}",
                f"- Threads: **{d['threads']}** (idle, waiting for work: {d['idle']}; JVM-internal: {d['jvm_internal']})",
                "- States: " + ", ".join(f"{k}={v}" for k, v in d["states"].items())]
        if d["deadlocks"] and d["deadlocks"] == previous_deadlocks:
            out += ["", "### ⚠️ DEADLOCK: same as the previous dump (persists)"]
        elif d["deadlocks"]:
            out += ["", "### ⚠️ DEADLOCK detected", "```", *[x for dl in d["deadlocks"] for x in dl.splitlines()], "```"]
        previous_deadlocks = d["deadlocks"]
        out += ["", "### Pools (name prefix)", "| Pool | Total | States |", "|---|---|---|"]
        out += [f"| `{p['pool']}` | {p['total']} | " + ", ".join(f"{k}={v}" for k, v in p["states"].items()) + " |" for p in d["pools"]]
        if d["contended_monitors"]:
            out += ["", "### Contended monitors", "| Monitor | Class | Waiting | Owner (state) | Owner frames |", "|---|---|---|---|---|"]
            for m in d["contended_monitors"]:
                out.append(f"| {m['monitor']} | {m['class'] or ''} | {m['waiters']} | `{m['owner']}` ({m['owner_state'] or '?'}) | "
                           + "<br>".join(f"`{f}`" for f in m["owner_frames"]) + " |")
        if d["parked_on"]:
            out += ["", "### Parked on synchronizers (excluding idle)"]
            out += [f"- {k}: {v}" for k, v in d["parked_on"].items()]
        for state, frames_ in d["app_frames"].items():
            out += ["", f"### First application frame of {state} threads"]
            out += [f"- {n}× `{f}`" for f, n in frames_.items()]
        out += ["", "### Most frequent stack signatures (excluding idle)"]
        for s in d["top_signatures"]:
            out.append(f"- **{s['count']}× {s['state']}** — e.g. " + ", ".join(f"`{n}`" for n in s["examples"]))
            out += [f"    - `{f}`" for f in s["frames"]]
        out.append("")
    if cross:
        out += ["## Across dumps",
                "- Thread count per dump: " + " → ".join(map(str, cross["thread_counts"])), ""]
        out += [f"### Stuck threads (same state and frames in every dump, excluding idle and internal): {cross['stuck_total']}"]
        out += [f"- `{s['thread']}` {s['state']}: " + " ← ".join(f"`{f}`" for f in s["frames"]) for s in cross["stuck_non_idle"]]
        if cross["top_cpu_delta"]:
            out += ["", "### Top CPU consumers between the first and last dump", "| Thread | Δ CPU (ms) | State | Frames |", "|---|---|---|---|"]
            out += [f"| `{c['thread']}` | {c['cpu_delta_ms']} | {c['state']} | " + "<br>".join(f"`{f}`" for f in c["frames"]) + " |"
                    for c in cross["top_cpu_delta"]]
    return "\n".join(out) + "\n"


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("files", nargs="+")
    p.add_argument("--frames", type=int, default=5, help="frames per stack signature (default 5)")
    p.add_argument("--top", type=int, default=10)
    p.add_argument("--app", help="regex of application frames (dotted names)")
    p.add_argument("--json", action="store_true")
    a = p.parse_args(argv)
    app_re = re.compile(a.app) if a.app else None

    parsed = []
    for path in a.files:
        for label, text in split_dumps(path):
            threads, deadlocks = parse_dump(text)
            parsed.append((label, threads, deadlocks))
    if not any(threads for _, threads, _ in parsed):
        sys.exit("no thread recognized: is the file a HotSpot thread dump (jstack/jcmd Thread.print) "
                 "or an OpenJ9/IBM javacore?")
    per_dump = [summarize(label, threads, dl, a.frames, a.top, app_re) for label, threads, dl in parsed]
    cross = cross_dump(parsed, a.top)
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    if a.json:
        json.dump({"dumps": per_dump, "across": cross}, sys.stdout, indent=2, ensure_ascii=False)
        sys.stdout.write("\n")
    else:
        sys.stdout.write(to_markdown(per_dump, cross))


if __name__ == "__main__":
    main()
