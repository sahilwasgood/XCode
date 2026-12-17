#!/usr/bin/env python3
"""Host-side bridge: discover the in-namespace opencode2 server port, run a
forwarder inside the ouc netns (veth IP:4097 -> 127.0.0.1:server_port), and
publish the endpoint to keeper-bridge.json for Session Keeper.

Session Keeper's api_base() prefers this state file while it is fresh
(<120s), so its nudges/prompts reach xcode-lane sessions directly. When no
opencode server is listening in the namespace the state file is removed and
the keeper falls back to its normal (env) endpoint, untouched.
"""
import fcntl, json, os, re, subprocess, sys, time

RUN_DIR = "/run/opencode-unlimited"
STATE = os.path.expanduser("~/.local/share/opencode-unlimited/keeper-bridge.json")
LOCK = os.path.expanduser("~/.local/share/opencode-unlimited/guard/bridge.lock")
FWD_PORT = 4097
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
FWD_SCRIPT = os.path.join(SCRIPT_DIR, "xcode-forward.py")

os.makedirs(os.path.dirname(LOCK), exist_ok=True)
lock_fd = os.open(LOCK, os.O_CREAT | os.O_RDWR)
try:
    fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
except OSError:
    sys.exit(0)  # another bridge already running


def read_ns_ip():
    try:
        with open(os.path.join(RUN_DIR, "net.env")) as f:
            for line in f:
                if line.startswith("OUC_NS_IP="):
                    return line.strip().split("=", 1)[1]
    except OSError:
        pass
    return None


def netns_exists():
    try:
        out = subprocess.run(["ip", "netns", "list"], capture_output=True, text=True, timeout=10)
        return any(re.match(r"ouc(\s|$)", ln) for ln in out.stdout.splitlines())
    except Exception:
        return False


def find_server_port():
    try:
        out = subprocess.run(
            ["sudo", "-n", "ip", "netns", "exec", "ouc", "ss", "-tlnp"],
            capture_output=True, text=True, timeout=15,
        ).stdout
    except Exception:
        return None
    for ln in out.splitlines():
        if "opencode" not in ln:
            continue
        m = re.search(r':(\d+)\s', ln)
        if m:
            port = int(m.group(1))
            if port not in (53, FWD_PORT):
                return port
    return None


def write_state(ns_ip, port):
    data = {
        "api_url": f"http://{ns_ip}:{FWD_PORT}",
        "server_port": port,
        "updated_at": int(time.time()),
    }
    tmp = STATE + ".tmp." + str(os.getpid())
    with open(tmp, "w") as f:
        json.dump(data, f)
    os.replace(tmp, STATE)


def clear_state():
    try:
        os.unlink(STATE)
    except OSError:
        pass


fwd = None
misses = 0
while True:
    time.sleep(5)
    if not netns_exists():
        if fwd:
            fwd.terminate(); fwd = None
        clear_state()
        misses += 1
        if misses > 6:
            break
        continue
    misses = 0
    ns_ip = read_ns_ip()
    port = find_server_port() if ns_ip else None
    if port and ns_ip:
        if fwd is None or fwd.poll() is not None or getattr(write_state, "_port", None) != port:
            if fwd:
                fwd.terminate()
            fwd = subprocess.Popen(
                ["sudo", "-n", "ip", "netns", "exec", "ouc", "python3", FWD_SCRIPT, ns_ip, str(port), str(FWD_PORT)],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            write_state._port = port
        write_state(ns_ip, port)
    else:
        if fwd:
            fwd.terminate(); fwd = None
            write_state._port = None
        clear_state()

if fwd:
    fwd.terminate()
clear_state()
