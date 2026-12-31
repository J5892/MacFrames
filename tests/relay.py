# relay.py LISTEN TARGET BYTES_PER_SECOND: a slow link between the client and the app.
# macOS queues up to 550 KB in front of it on loopback, whatever SO_RCVBUF says, and the app can't see
# those: at 30 Mbit/s they are 150 ms, at 3 they would be the whole result.
import socket, sys, threading, time
listen, target, rate = map(int, sys.argv[1:])
server = socket.socket(); server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
server.bind(("127.0.0.1", listen)); server.listen(4); print("ready", flush=True)
def pump(a, b, rate):
    due = time.monotonic()
    try:
        while True:
            data = a.recv(16384)
            if not data: break
            due = max(due, time.monotonic()) + len(data) / rate
            time.sleep(max(0, due - time.monotonic()))
            b.sendall(data)
    except OSError: pass
    for s in (a, b):
        try: s.shutdown(socket.SHUT_RDWR)
        except OSError: pass
while True:
    near, _ = server.accept()
    far = socket.create_connection(("127.0.0.1", target)); near.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    threading.Thread(target=pump, args=(far, near, rate), daemon=True).start()
    threading.Thread(target=pump, args=(near, far, 1e9), daemon=True).start()
