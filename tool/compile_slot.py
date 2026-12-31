#!/usr/bin/env python3
"""Runs one compile of a bigger run with compiler threads of this machine.

    python3 tool/compile_slot.py --label <what> --how jobserver|fixed [--cargos N] -- <command>...

The scheduler that let the bigger run start (fushi/tool/sched/sched_compile.dart) hands out this machine's compiler
threads; everything it grants finds it by FUSHI_COMPILE_SCHED. This asks it for the threads to start with (one, or one
for each of the N cargos the command runs at the same time), waits until they are there, and runs the command with
what comes back: a jobserver for cargo, a number for cmake.

Ask last. Whoever has a thread must not wait for anybody, or two could wait for each other: take locks first
(tool/native_libs.sh holds its source key's), and nothing that waits for one inside the command. A compile started
inside another one (FUSHI_COMPILE_THREADS is set) therefore asks for nothing.

Where nothing asks a scheduler (CI, FUSHI_HEAVY=off, a dist worker, no scheduler's run) the command just runs. One that
is gone, killed say, is no reason to fail: the one that came after it hands out the threads now, and as long as there is
none, what it leaves behind compiles one after the other, each with one thread ([alone]). The threads go back when this
process ends, however it ends.
"""

import json
import os
import re
import signal
import socket
import subprocess
import sys
import threading
import time
from typing import IO, Callable, Dict, List, Optional, Sequence, Set, Tuple

SCHED_ENV = "FUSHI_COMPILE_SCHED"
STATE_ENV = "FUSHI_COMPILE_STATE"
THREADS_ENV = "FUSHI_COMPILE_THREADS"
LEASE_ENV = "FUSHI_HEAVY_LEASE"
# Until runs of the library are measured, for each cargo (or ninja) the command runs at a time. What compiles at the
# same time is bounded by the threads; this is one library's own peak, linking (LTO) included.
BOOK_MB = 2048
CAP_MB = 16384
# How long a scheduler may take to say who it is. It is on this machine; after that something else has its port.
HELLO_SECONDS = 30.0
ONE_THREAD = {
    THREADS_ENV: "1",
    "CARGO_BUILD_JOBS": "1",
    "CMAKE_BUILD_PARALLEL_LEVEL": "1",
    "CTEST_PARALLEL_LEVEL": "1",
}


def _say(text: str) -> None:
    print(f"compile_slot: {text}", file=sys.stderr, flush=True)


class Endpoint:
    """Where a scheduler answers: what the grant's environment or endpoint.json says."""

    def __init__(self, port: int, proto: int, generation: int, token: str, parent: Optional[str]) -> None:
        self.port, self.proto, self.generation, self.token = port, proto, generation, token
        # The grant this compile is a step of: only the scheduler that made it knows it.
        self.parent = parent


def named(where: str) -> Optional[Endpoint]:
    try:
        port, proto, generation, token = where.split(":")
        return Endpoint(int(port), int(proto), int(generation), token, os.environ.get(LEASE_ENV) or None)
    except ValueError:
        return None


def successor(state: Optional[str], generation: int) -> Optional[Endpoint]:
    """The scheduler that takes work in [state] now, asked as a client of [generation]."""
    if not state:
        return None
    try:
        with open(os.path.join(state, "endpoint.json"), encoding="utf-8") as f:
            j = json.load(f)
        return Endpoint(int(j["port"]), int(j["proto"]), generation, str(j["token"]), None)
    except (OSError, ValueError, KeyError, TypeError):
        return None


class Reminder:
    """Says why it still waits, once a minute: a log that grows is how the callers tell waiting from hanging."""

    def __init__(self, label: str) -> None:
        self.label = label
        self.why = ""
        self._since = time.monotonic()
        self._done = threading.Event()
        threading.Thread(target=self._remind, daemon=True).start()

    def waits(self, why: str) -> None:
        if why != self.why:
            self.why = why
            _say(f"{self.label} waits: {why}")

    def _remind(self) -> None:
        while not self._done.wait(60):
            _say(f"{self.label} still waits after {int(time.monotonic() - self._since) // 60} min: {self.why}")

    def end(self) -> None:
        self._done.set()


def _lock(f: IO[bytes]) -> bool:
    """Locks [f] for as long as it is open; False: somebody else has it."""
    try:
        if os.name == "nt":
            import msvcrt

            f.seek(0)
            msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
        else:
            import fcntl

            fcntl.lockf(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return True
    except OSError:
        return False


class Slot:
    """A lease of one scheduler for one compile."""

    def __init__(self, at: Endpoint, label: str, how: str, cargos: int) -> None:
        self.sock = socket.create_connection(("127.0.0.1", at.port), timeout=HELLO_SECONDS)
        self.lines = self.sock.makefile("r", encoding="utf-8", newline="\n")
        self._hold: Optional[IO[bytes]] = None
        try:
            self._send(t="hello", proto=at.proto, generation=at.generation, token=at.token, pid=os.getpid(),
                       purpose="compile")
            welcome = self._read()
            if welcome.get("t") != "welcome":
                raise ConnectionError(f"it said {welcome.get('why', welcome)}")
            # It is the scheduler. The threads may take as long as they take.
            self.sock.settimeout(None)
            self._send(t="lease", id="c1", kind="native", label=label, cwd=os.getcwd(), worktreeRoot=None,
                       bookMb=BOOK_MB * cargos, bookMeasured=False, capMb=CAP_MB, light=True, worktreeExclusive=False,
                       runKey=None, waitMaxMs=None, via="compile_slot",
                       urgent=os.environ.get("FUSHI_SCHED_URGENT") or None, compile=how, threads=cargos,
                       parent=at.parent)
        except BaseException:
            self.close()
            raise

    def _send(self, **message: object) -> None:
        self.sock.sendall((json.dumps(message) + "\n").encode("utf-8"))

    def _read(self) -> Dict[str, object]:
        line = self.lines.readline()
        if not line:
            raise ConnectionError("it closed the connection")
        m = json.loads(line)
        if not isinstance(m, dict):
            raise ConnectionError("it is no scheduler")
        return m

    def wait(self, reminder: Reminder) -> Dict[str, str]:
        """Until there are the threads; the environment to compile with."""
        while True:
            m = self._read()
            kind = m.get("t")
            if kind == "queued":
                reminder.waits(str(m.get("why")))
            elif kind == "granted":
                self._take(m.get("hold"))
                env = m.get("env")
                return {str(k): str(v) for k, v in env.items()} if isinstance(env, dict) else {}
            elif kind in ("failed", "hopeless", "superseded"):
                raise ConnectionError(f"it said {m.get('why', kind)}")

    def _take(self, path: object) -> None:
        """Locks the grant's record, so that a scheduler after this one still sees the compile."""
        if not isinstance(path, str) or not os.path.exists(path[: -len(".lock")] + ".json"):
            return
        try:
            f = open(path, "a+b")
        except OSError:
            return
        # Not had: the scheduler that granted it still counts it.
        if _lock(f):
            self._hold = f

    def close(self) -> None:
        try:
            self.lines.close()
            self.sock.close()
        except OSError:
            pass

    def release(self, code: int, peak_mb: Optional[int]) -> None:
        if self._hold is not None:
            path = self._hold.name
            self._hold.close()
            for p in (path, path[: -len(".lock")] + ".json"):
                try:
                    os.remove(p)
                except OSError:
                    pass
        try:
            self._send(t="release", id="c1", exitCode=code, peakMb=peak_mb, ranMs=None)
        except OSError:
            pass  # Gone meanwhile, and what it counted with it.
        self.close()


def alone(state: Optional[str]) -> Optional[Callable[[], None]]:
    """The turn of a compile whose scheduler is gone, while there is no other: one at a time for all that it left.

    That is what every scheduler may run whatever is taken, its first compile (sched_compile.dart), so the machine is
    not fuller than with one that is there. Whoever has the turn compiles and waits for nobody. Gives back how to end
    it, or None while another one has it.
    """
    if not state:
        return lambda: None
    try:
        f = open(os.path.join(state, "compile-alone.lock"), "a+b")
    except OSError:
        return lambda: None  # The state directory is gone too: nobody left to take turns with.
    if _lock(f):
        return f.close
    f.close()
    return None


def acquire(
    first: Optional[Endpoint], label: str, how: str, cargos: int
) -> Tuple[Dict[str, str], Optional[Slot], Callable[[], None]]:
    """The environment to compile with, the lease it is of, and what ends a turn without one."""
    state = os.environ.get(STATE_ENV)
    reminder = Reminder(label)
    gone: Set[str] = set()
    at = first
    try:
        while True:
            if at is not None and at.token not in gone:
                slot = None
                try:
                    slot = Slot(at, label, how, cargos)
                    return slot.wait(reminder), slot, lambda: None
                except (OSError, ValueError) as e:
                    if slot is not None:
                        slot.close()
                    gone.add(at.token)
                    _say(f"{label}: the scheduler on port {at.port} hands out no thread: {e}")
            at = successor(state, first.generation) if first else None
            if at is not None and at.token not in gone:
                continue
            end = alone(state)
            if end is not None:
                _say(f"{label}: no scheduler, compiling with one thread")
                return dict(ONE_THREAD), None, end
            reminder.waits("no scheduler; another compile it left has its turn")
            time.sleep(1)
    finally:
        reminder.end()


def hand_on(env: Dict[str, str]) -> Tuple[Dict[str, str], Tuple[int, ...]]:
    """[env] with its jobserver as two open files, and those: make before 4.4 ends at `fifo:`, which build scripts hand
    on from cargo (sched_jobserver.dart schedHandOnJobserver). Unchanged on Windows, where it is a semaphore."""
    m = re.search(r"--jobserver-auth=fifo:(\S+)", env.get("CARGO_MAKEFLAGS", ""))
    if m is None:
        return env, ()
    try:
        fds = (os.open(m.group(1), os.O_RDWR), os.open(m.group(1), os.O_RDWR))
    except OSError as e:
        # Its scheduler died since: a cargo that finds no jobserver takes every core.
        _say(f"no jobserver: {e}")
        own = env.get(THREADS_ENV, "1")
        return {**{k: v for k, v in env.items() if k != "CARGO_MAKEFLAGS"}, "CARGO_BUILD_JOBS": own}, ()
    auth = f"{fds[0]},{fds[1]}"
    return {**env, "CARGO_MAKEFLAGS": f"-j --jobserver-fds={auth} --jobserver-auth={auth}"}, fds


class _TreePeak:
    """The most memory a process tree had at once, looked at every few seconds."""

    def __init__(self, pid: int) -> None:
        self.mb = 0
        self._stop = threading.Event()
        threading.Thread(target=self._watch, args=(pid,), daemon=True).start()

    def _watch(self, root: int) -> None:
        while not self._stop.wait(3):
            try:
                out = subprocess.run(["ps", "-A", "-o", "pid=,ppid=,rss="], capture_output=True, text=True).stdout
            except OSError:
                return
            self.mb = max(self.mb, tree_kb(out, root) // 1024)

    def stop(self) -> Optional[int]:
        self._stop.set()
        import resource

        rss = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
        # The biggest single one, seen whole: bytes on macOS, KB elsewhere.
        return max(self.mb, rss // (1024 * 1024 if sys.platform == "darwin" else 1024)) or None


def job_limits() -> type:
    """JOBOBJECT_EXTENDED_LIMIT_INFORMATION, as fushi/tool/test_flow/heavy_job.dart reads it."""
    import ctypes

    size, u32, i64 = ctypes.c_size_t, ctypes.c_uint32, ctypes.c_int64

    class Basic(ctypes.Structure):
        _fields_ = [("PerProcessUserTimeLimit", i64), ("PerJobUserTimeLimit", i64), ("LimitFlags", u32),
                    ("MinimumWorkingSetSize", size), ("MaximumWorkingSetSize", size), ("ActiveProcessLimit", u32),
                    ("Affinity", size), ("PriorityClass", u32), ("SchedulingClass", u32)]

    class Extended(ctypes.Structure):
        _fields_ = [("BasicLimitInformation", Basic), ("IoInfo", ctypes.c_uint64 * 6), ("ProcessMemoryLimit", size),
                    ("JobMemoryLimit", size), ("PeakProcessMemoryUsed", size), ("PeakJobMemoryUsed", size)]

    return Extended


class _JobPeak:
    """The same of Windows, which counts it itself: this process joins a Job Object, and so all it starts from now on.

    Held to CAP_MB, which is what the lease says and what makes the system count. No kill-on-close: what a build leaves
    running on purpose (sccache's server) is in it too, and the bigger run's own job ends what has to end.
    """

    def __init__(self) -> None:
        import ctypes

        self._job = 0
        k = ctypes.WinDLL("kernel32", use_last_error=True)  # type: ignore[attr-defined]
        handle = ctypes.c_void_p
        k.CreateJobObjectW.restype = handle
        k.CreateJobObjectW.argtypes = [handle, ctypes.c_wchar_p]
        k.GetCurrentProcess.restype = handle
        k.AssignProcessToJobObject.argtypes = [handle, handle]
        k.SetInformationJobObject.argtypes = [handle, ctypes.c_int, handle, ctypes.c_uint32]
        k.QueryInformationJobObject.argtypes = [handle, ctypes.c_int, handle, ctypes.c_uint32, handle]
        self._k, self._ctypes = k, ctypes
        job = k.CreateJobObjectW(None, None)
        info = job_limits()()
        info.BasicLimitInformation.LimitFlags = 0x200  # JOB_OBJECT_LIMIT_JOB_MEMORY
        info.JobMemoryLimit = CAP_MB * 1024 * 1024
        if (job and k.SetInformationJobObject(job, 9, ctypes.byref(info), ctypes.sizeof(info))
                and k.AssignProcessToJobObject(job, k.GetCurrentProcess())):
            self._job = job

    def stop(self) -> Optional[int]:
        info = job_limits()()
        if not self._job or not self._k.QueryInformationJobObject(
                self._job, 9, self._ctypes.byref(info), self._ctypes.sizeof(info), None):
            return None
        return info.PeakJobMemoryUsed // (1024 * 1024) or None


def tree_kb(ps: str, root: int) -> int:
    """The `rss` of [root] and all below it, of `ps -o pid=,ppid=,rss=`."""
    rows = [tuple(map(int, line.split())) for line in ps.splitlines() if len(line.split()) == 3]
    below: Dict[int, List[int]] = {}
    rss = {}
    for pid, parent, kb in rows:
        below.setdefault(parent, []).append(pid)
        rss[pid] = kb
    total, todo = 0, [root]
    while todo:
        pid = todo.pop()
        total += rss.get(pid, 0)
        todo += below.get(pid, [])
    return total


def _tree(root: int) -> List[int]:
    rows = subprocess.run(["ps", "-A", "-o", "pid=,ppid="], capture_output=True, text=True).stdout.split()
    below: Dict[int, List[int]] = {}
    for pid, parent in zip(rows[::2], rows[1::2]):
        below.setdefault(int(parent), []).append(int(pid))
    out, todo = [], [root]
    while todo:
        out.append(todo.pop())
        todo += below.get(out[-1], [])
    return out


def _end(child: "subprocess.Popen[bytes]") -> None:
    """Ends all of it: a cargo that its shell left behind would compile on with threads that are given back."""
    if os.name == "nt":
        child.terminate()  # The run's Job Object has the rest.
        return
    for pid in _tree(child.pid):
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass


def run(command: Sequence[str], env: Dict[str, str], slot: Optional[Slot]) -> int:
    env, fds = hand_on(env)
    whole = {**os.environ, **env}
    if THREADS_ENV in env and "CARGO_MAKEFLAGS" not in env:
        whole.pop("CARGO_MAKEFLAGS", None)  # The bigger run's jobserver is not this one's.
    # The job before the process, or what that starts first would not be in it.
    job = _JobPeak() if slot and os.name == "nt" else None
    child = subprocess.Popen(list(command), env=whole, pass_fds=fds)
    for name in ("SIGTERM", "SIGINT", "SIGHUP"):
        if hasattr(signal, name):
            signal.signal(getattr(signal, name), lambda *_: _end(child))
    peak = job or (_TreePeak(child.pid) if slot else None)
    code = child.wait()
    if slot and peak:
        slot.release(code, peak.stop() if code == 0 else None)
    return 128 - code if code < 0 else code


def no_scheduler_here() -> bool:
    """tool/heavy_enter.sh heavy_skip_reason, without the grant this is part of."""
    env = os.environ
    return env.get("CI") == "true" or env.get("FUSHI_HEAVY", "").lower() == "off" or bool(env.get("DIST_CHECKOUT"))


def main(argv: Sequence[str]) -> int:
    args = list(argv)
    at = args.index("--") if "--" in args else len(args)
    own, command = args[:at], args[at + 1 :]
    options = dict(zip(own[::2], own[1::2]))
    how = options.get("--how")
    cargos = options.get("--cargos", "1")
    if (not command or how not in ("jobserver", "fixed") or not cargos.isdigit() or int(cargos) < 1
            or not {"--label", "--how"} <= set(options) <= {"--label", "--how", "--cargos"}):
        print(__doc__, file=sys.stderr)
        return 64
    where = os.environ.get(SCHED_ENV)
    if not where or os.environ.get(THREADS_ENV) or no_scheduler_here():
        return run(command, {}, None)
    env, slot, end = acquire(named(where), options["--label"], how, int(cargos))
    try:
        return run(command, env, slot)
    finally:
        end()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
