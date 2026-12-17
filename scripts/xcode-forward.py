#!/usr/bin/env python3
"""In-namespace TCP forwarder: listen on the veth IP, pipe to loopback server.

Run INSIDE the ouc netns via nsenter (by xcode-bridge.py on the host).
Args: <bind_ip> <server_port> [listen_port]
"""
import signal, socket, sys, threading

bind_ip = sys.argv[1]
server_port = int(sys.argv[2])
listen_port = int(sys.argv[3]) if len(sys.argv) > 3 else 4097


def pipe(src, dst, lock, remaining):
    failed = False
    try:
        while True:
            data = src.recv(65536)
            if not data:
                break
            dst.sendall(data)
    except OSError:
        failed = True
    finally:
        try:
            dst.shutdown(socket.SHUT_WR)
        except OSError:
            pass
        if failed:
            for s in (src, dst):
                try:
                    s.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
        with lock:
            remaining[0] -= 1
            if remaining[0] == 0:
                for s in (src, dst):
                    try:
                        s.close()
                    except OSError:
                        pass


def handle(client):
    try:
        upstream = socket.create_connection(("127.0.0.1", server_port), timeout=10)
        upstream.settimeout(None)
    except OSError:
        try:
            client.close()
        except OSError:
            pass
        return
    lock = threading.Lock()
    remaining = [2]
    threading.Thread(target=pipe, args=(client, upstream, lock, remaining), daemon=True).start()
    threading.Thread(target=pipe, args=(upstream, client, lock, remaining), daemon=True).start()


srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind((bind_ip, listen_port))
srv.listen(64)


def stop(signum, frame):
    try:
        srv.close()
    except OSError:
        pass


signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)

try:
    while True:
        try:
            client, _ = srv.accept()
        except OSError:
            break
        threading.Thread(target=handle, args=(client,), daemon=True).start()
finally:
    try:
        srv.close()
    except OSError:
        pass
