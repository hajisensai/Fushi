#!/usr/bin/env python3
"""Runs one compile of a bigger run with compiler threads of this machine.

    python3 tool/compile_slot.py --label <what> --how jobserver|fixed -- <command>...

The scheduler that let the bigger run start (fushi/tool/sched/sched_compile.dart) hands out this machine's compiler
threads; everything it grants finds it by FUSHI_COMPILE_SCHED. This asks it for the first thread, waits until there
is one, and runs the command with what comes back: a jobserver for cargo, a number for cmake.

Ask last. Whoever has a thread must not wait for anybody, or two could wait for each other: take locks first
(tool/native_libs.sh holds its source key's), and nothing that waits for one inside the command. A compile started
inside another one (FUSHI_COMPILE_THREADS is set) therefore asks for nothing.

Without a scheduler (CI, a dist worker) the command just runs. When one is named and does not answer, it does not:
exit 71, like heavy.dart. The threads go back when this process ends, however it ends.
"""

import json
import os
import signal
import socket
import subprocess
import sys
import threading
import time
from typing import Dict, List, Optional, Sequence

SCHED_ENV = "FUSHI_COMPILE_SCHED"
THREADS_ENV = "FUSHI_COMPILE_THREADS"
LEASE_ENV = "FUSHI_HEAVY_LEASE"
UNAVAILABLE = 71
# Until runs of the library are measured. What compiles at the same time is bounded by the threads; this is one
# library's own peak, linking (LTO) included.
BOOK_MB = 2048
CAP_MB = 16384


def _say(text: str) -> None:
    print(f"compile_slot: {text}", file=sys.stderr, flush=True)


class Slot:
    def __init__(self, where: str, label: str, how: str, parent: Optional[str]) -> None:
        port, proto, generation, token = where.split(":")
        self.label = label
        self.sock = socket.create_connection(("127.0.0.1", int(port)), timeout=30)
        self.sock.settimeout(None)
        self.lines = self.sock.makefile("r", encoding="utf-8", newline="\n")
        self._hold = None
        self._send(t="hello", proto=int(proto), generation=int(generation), token=token, pid=os.getpid(),
                   purpose="compile")
        welcome = self._read()
        if welcome.get("t") != "welcome":
            raise ConnectionError(f"the scheduler said {welcome.get('why', welcome)}")
        self._send(t="lease", id="c1", kind="native", label=label, cwd=os.getcwd(), worktreeRoot=None, bookMb=BOOK_MB,
                   bookMeasured=False, capMb=CAP_MB, light=True, worktreeExclusive=False, runKey=None, waitMaxMs=None,
                   via="compile_slot", urgent=os.environ.get("FUSHI_SCHED_URGENT") or None, compile=how, parent=parent)

    def _send(self, **message: object) -> None:
        self.sock.sendall((json.dumps(message) + "\n").encode("utf-8"))

    def _read(self) -> Dict[str, object]:
        line = self.lines.readline()
        if not line:
            raise ConnectionError("the scheduler closed the connection")
        return json.loads(line)

    def wait(self) -> Dict[str, str]:
        """Until there is a thread; the environment to compile with."""
        done = threading.Event()
        why = [""]
        since = time.monotonic()

        def remind() -> None:
            # A log that grows is how the callers tell waiting from hanging.
            while not done.wait(60):
                _say(f"{self.label} still waits after {int(time.monotonic() - since) // 60} min: {why[0]}")

        threading.Thread(target=remind, daemon=True).start()
        try:
            while True:
                m = self._read()
                kind = m.get("t")
                if kind == "queued":
                    if m.get("why") != why[0]:
                        why[0] = str(m.get("why"))
                        _say(f"{self.label} waits: {why[0]}")
                elif kind == "granted":
                    self._take(m.get("hold"))
                    env = m.get("env")
                    return {str(k): str(v) for k, v in env.items()} if isinstance(env, dict) else {}
                elif kind in ("failed", "hopeless", "superseded"):
                    raise ConnectionError(f"the scheduler said {m.get('why', kind)}")
        finally:
            done.set()

    def _take(self, path: object) -> None:
        """Locks the grant's record, so that a scheduler after this one still sees the compile."""
        if not isinstance(path, str) or not os.path.exists(path[: -len(".lock")] + ".json"):
            return
        try:
            f = open(path, "a+b")
            if os.name == "nt":
                import msvcrt

                f.seek(0)
                msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl

                fcntl.lockf(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self._hold = f
        except OSError:
            pass  # The scheduler that granted it still counts it.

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
            self.sock.close()
        except OSError:
            pass


class _Peak:
    """The most memory a process tree had at once, looked at every few seconds (POSIX; nothing on Windows)."""

    def __init__(self, pid: int) -> None:
        self.mb = 0
        self._stop = threading.Event()
        if os.name != "nt":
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
        if os.name == "nt":
            return None
        import resource

        rss = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
        # The biggest single one, seen whole: bytes on macOS, KB elsewhere.
        return max(self.mb, rss // (1024 * 1024 if sys.platform == "darwin" else 1024)) or None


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
    child = subprocess.Popen(list(command), env={**os.environ, **env})
    for name in ("SIGTERM", "SIGINT", "SIGHUP"):
        if hasattr(signal, name):
            signal.signal(getattr(signal, name), lambda *_: _end(child))
    peak = _Peak(child.pid) if slot else None
    code = child.wait()
    if slot and peak:
        slot.release(code, peak.stop() if code == 0 else None)
    return 128 - code if code < 0 else code


def main(argv: Sequence[str]) -> int:
    args = list(argv)
    if "--" not in args:
        print(__doc__, file=sys.stderr)
        return 64
    at = args.index("--")
    own, command = args[:at], args[at + 1 :]
    options = dict(zip(own[::2], own[1::2]))
    how = options.get("--how")
    if not command or how not in ("jobserver", "fixed") or set(options) != {"--label", "--how"}:
        print(__doc__, file=sys.stderr)
        return 64
    where = os.environ.get(SCHED_ENV)
    if not where or os.environ.get(THREADS_ENV):
        return run(command, {}, None)
    try:
        slot = Slot(where, options["--label"], how, os.environ.get(LEASE_ENV) or None)
        env = slot.wait()
    except (OSError, ValueError) as e:
        _say(f"{e}; not building {options['--label']}")
        return UNAVAILABLE
    return run(command, env, slot)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
