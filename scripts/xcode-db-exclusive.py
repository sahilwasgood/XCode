#!/usr/bin/env python3
"""Kill every other opencode runtime process and holder of the shared DB files."""
import os, signal, sys, time

if len(sys.argv) != 2:
    print("usage: xcode-db-exclusive.py <opencode.db>", file=sys.stderr)
    sys.exit(2)

db = os.path.realpath(sys.argv[1])
db_files = {db, db + "-wal", db + "-shm"}
self_pid = os.getpid()
parent_pid = os.getppid()


def proc_info(pid):
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            cmd = [p.decode(errors="ignore") for p in f.read().split(b"\0") if p]
    except OSError:
        return None
    try:
        exe = os.path.realpath(f"/proc/{pid}/exe")
    except OSError:
        exe = ""
    return cmd, exe


def is_opencode(cmd, exe):
    if not cmd:
        return False
    base = os.path.basename(exe)
    if base in ("opencode", "opencode2", "opencode.exe", "opencode-pty"):
        return True
    if "/@opencode/cli/" in exe or "/opencode-pty/" in exe:
        return True
    first = cmd[0]
    return first in ("opencode", "opencode2") or first.endswith("/opencode2") or first.endswith("/opencode")


def holds_db(pid):
    try:
        fds = os.listdir(f"/proc/{pid}/fd")
    except OSError:
        return False
    for fd in fds:
        try:
            target = os.path.realpath(f"/proc/{pid}/fd/{fd}")
        except OSError:
            continue
        if target in db_files or target.startswith(db + "-"):
            return True
    return False


def scan():
    pids = set()
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        pid = int(entry)
        if pid in (1, self_pid, parent_pid):
            continue
        info = proc_info(pid)
        if info is None:
            continue
        cmd, exe = info
        if is_opencode(cmd, exe) or holds_db(pid):
            pids.add(pid)
    return pids


def wait_gone(seconds):
    end = time.monotonic() + seconds
    while scan():
        if time.monotonic() >= end:
            return False
        time.sleep(0.2)
    return True


for sig, grace in ((signal.SIGTERM, 5.0), (signal.SIGKILL, 1.0), (signal.SIGKILL, 0.5)):
    targets = scan()
    if not targets:
        break
    for pid in targets:
        try:
            os.kill(pid, sig)
        except (ProcessLookupError, PermissionError):
            pass
    if wait_gone(grace):
        break

left = scan()
if left:
    print("xcode: still using opencode DB after kill: " + " ".join(map(str, sorted(left))), file=sys.stderr)
    sys.exit(1)
