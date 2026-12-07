# Collecting on remote servers and containers

Thread dumps, `jstat`, histograms and heap dumps must run **on the machine (or container) of the JVM, as the JVM's
user**. Instead of asking the user to log in and type commands, use the known scripts of `scripts/remote/` through
`scripts/remote/run.sh`.

## How it works

`run.sh` sends `_lib.sh` + the chosen script through stdin to `sh -s` on the target and receives the results as a
tar.gz stream, extracted locally. Nothing is copied, installed or left on the target (the work folder is removed on
exit). The same scripts work over every transport:

| Target | Transport | Credentials |
|---|---|---|
| `ssh:user@host[:port]` (`--jump user@bastion`) | `ssh … 'sh -s -- <options>'` | SSH password, key or agent, typed by the user in the terminal |
| `kubectl:[context/]namespace/pod[:container]` | `kubectl exec -i … -- sh -c 'sh -s …'` | current kubectl login |
| `oc:[context/]namespace/pod[:container]` | `oc exec -i …` | current `oc login` |
| `local` | `sh -c` | — |

`--as <user>` runs the script as the JVM's user (`sudo -n -u`): attach (`jcmd`, `jstat`, `jstack`) only works as
the same user. `sudo -n` never asks for a password; when sudo would ask, log in as the JVM's user instead (or ask the
team for a sudoers rule, below). In containers the JVM is usually PID 1 and the exec user is already its user.

| Script | Collects | Impact |
|---|---|---|
| `jvm-info` | version, flags, command line, uptime, heap summary, system properties and native memory (secrets masked), limits | none |
| `jvm-thread-dumps` | `--count` dumps `--interval` s apart, each with `top -H` (CPU per thread); jcmd/jstack, or `kill -3` + javacore pickup on OpenJ9/IBM | safepoint of ms per dump |
| `jvm-gc-sample` | `jstat -gcutil` every `--interval` s for `--seconds` (or `jcmd GC.heap_info`) | none |
| `jvm-histogram` | `--count` class histograms `--interval` s apart | **full GC** unless `--no-gc` |
| `jvm-heap-dump` | HPROF (HotSpot) or PHD (OpenJ9) | **pauses the JVM**, file the size of the heap, **all data in memory**; requires `--confirm-pause` and checks free space |
| `os-snapshot` | load, CPU per thread, memory, disk, TCP states, limits, open files, cgroup limits | none |

Pick the JVM with `--pid N` or `--match TEXT` (server name, jar); with several java processes and neither, the script
lists them (secrets masked) and stops. Analyze the results with the lenses (`lenses/jvm-thread-dump.md`,
`lenses/jvm-heap.md`, `lenses/jvm-gc-log.md`) and the local scripts (`thread_dump_summary.py`, `heap_dump_report`).

## Protocol with the user

1. Say **what** will be collected, **where** (host/pod, JVM), **why** (which hypothesis it tests) and the **impact**.
2. Show the exact command and offer the review: `run.sh <script> --target … --show -- <options>` prints the library,
   the script and the transport command. The scripts are short and commented on purpose.
3. Only after the user's **explicit authorization for that command**, run it **in a terminal where the user can type
   the credentials** (an interactive terminal the agent can open for the user, or hand over the command for the user to
   run). The agent never asks for, receives or types passwords. With key-based SSH or an active kubectl/oc login no
   prompt appears and, with the same authorization, the agent may run it itself (`--yes`).
4. Save the results in `RUN_DIR/evidence/<host>-<script>-<time>/` (`--out`) and record command + time in
   `01-evidence.md`.
5. A heap dump needs a separate authorization naming the pause and the sensitive content, and `--confirm-pause`.

Never improvise a remote command outside these scripts when a script covers the need; a new recurring need becomes a
new script (see `references/extending.md`).

## Keys, forced commands and why not chroot

- **SSH key + agent** (`ssh-agent`, Windows "OpenSSH Authentication Agent"): the user unlocks the key once and the
  collections (and SSH tunnels of `references/tools.md`) run without prompts. The biggest gain in convenience.
- **Least privilege on the server** (the operations team's decision):
  - a dedicated diagnostics account whose key is restricted in `authorized_keys`
    (`restrict,command="…"`) to a dispatcher that only runs these scripts installed in a fixed folder;
  - a sudoers rule that allows only those scripts as the JVM's user, e.g.
    `diag ALL=(appuser) NOPASSWD: /opt/diag/jvm-thread-dumps.sh, /opt/diag/jvm-info.sh`.
  Streaming scripts through `sh -s` (this runner's default) needs a shell as the JVM's user; the restricted mode
  needs the scripts installed on the server. Both use the same scripts.
- **chroot does not help**: `jcmd`/`jstat` attach through the JVM's `/tmp/.java_pid<pid>` socket and `/proc`, and
  `kill -3` needs the same PID namespace; a jail that sees them is no longer a jail. Isolation comes from the user,
  sudoers and forced commands, not from the filesystem. In Kubernetes/OpenShift the equivalent restriction is RBAC
  limited to `pods/exec` in the namespace (or `kubectl debug` with an ephemeral container sharing the process
  namespace when the image has no JDK tools).

## Pitfalls

- **Containers without JDK tools** (JRE images, distroless): `jcmd`/`jstat` are missing; `kill -3` still works
  (HotSpot writes the dump to the container log: `kubectl logs`), or use `kubectl debug --target=<container>` with a
  JDK image.
- **`/tmp` with noexec or full**: set `TMPDIR` on the target to another folder (heap dumps especially).
- **Different user**: "Unable to open socket file" / "AttachNotSupportedException" → `--as <JVM user>`.
- **AIX and other non-Linux systems**: process discovery uses `ps`; give `--pid`. `top -H` does not exist there.
- **Line endings**: the runner strips `\r`, so a Windows checkout with CRLF still works.
