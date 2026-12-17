#!/usr/bin/env python3
"""In-namespace TCP forwarder: listen on the veth IP, pipe to loopback server.

Run INSIDE the ouc netns via nsenter (by xcode-bridge.py on the host).
Args: <bind_ip> <server_port> [listen_port]
"""
import socket, sys, threading

bind_ip = sys.argv[1]
server_port = int(sys.argv[2])
listen_port = int(sys.argv[3]) if len(sys.argv) > 3 else 4097


def pipe(src, dst):
    try:
        while True:
            data = src.recv(65536)
            if not data:
                break
            dst.sendall(data)
    except OSError:
        pass
    finally:
        try:
            dst.shutdown(socket.SHUT_WR)
        except OSError:
            pass


srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind((bind_ip, listen_port))
srv.listen(64)
while True:
    client, _ = srv.accept()
    try:
        upstream = socket.create_connection(("127.0.0.1", server_port), timeout=10)
    except OSError:
        client.close()
        continue
    threading.Thread(target=pipe, args=(client, upstream), daemon=True).start()
    threading.Thread(target=pipe, args=(upstream, client), daemon=True).start()
