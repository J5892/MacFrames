# python3 tests/close.py COMMAND...: closes the headset app's windows the way SteamVR does, while the "Mac" (made
# up here, with a made-up key) doesn't answer, and while it does. Needs an X display nobody looks at, and openssl.
import base64, ctypes as c, hashlib, os, socket, ssl, subprocess as sub, sys, tempfile, threading, time
X = c.CDLL('libX11.so.6')
class Message(c.Structure): _fields_ = [('type', c.c_int), ('serial', c.c_ulong), ('sent', c.c_int), ('display', c.c_void_p), ('window', c.c_ulong), ('message', c.c_ulong), ('format', c.c_int), ('l', c.c_long * 5)]
class Event(c.Union): _fields_ = [('client', Message), ('pad', c.c_long * 24)]
X.XOpenDisplay.restype, X.XDefaultRootWindow.restype, X.XInternAtom.restype = c.c_void_p, c.c_ulong, c.c_ulong
X.XDefaultRootWindow.argtypes, X.XInternAtom.argtypes = [c.c_void_p], [c.c_void_p, c.c_char_p, c.c_int]
X.XQueryTree.argtypes = [c.c_void_p, c.c_ulong] + [c.c_void_p] * 4
X.XFetchName.argtypes, X.XSendEvent.argtypes = [c.c_void_p, c.c_ulong, c.c_void_p], [c.c_void_p, c.c_ulong, c.c_int, c.c_long, c.c_void_p]
class Looks(c.Structure): _fields_ = [('a', c.c_int * 6), ('visual', c.c_void_p), ('root', c.c_ulong), ('b', c.c_int * 4), ('planes', c.c_ulong), ('pixel', c.c_ulong), ('under', c.c_int), ('map', c.c_ulong), ('installed', c.c_int), ('state', c.c_int), ('rest', c.c_long * 8)]
X.XGetWindowAttributes.argtypes = [c.c_void_p, c.c_ulong, c.c_void_p]
X.XFlush.argtypes = X.XFree.argtypes = [c.c_void_p]
d = X.XOpenDisplay(None)
assert d, 'no X display'
X.XSetErrorHandler(c.CFUNCTYPE(c.c_int, c.c_void_p, c.c_void_p)(lambda *_: 0))   # (a window can go while it's looked at)

def named(name, inside=None):
    root, parent, all, n = c.c_ulong(), c.c_ulong(), c.POINTER(c.c_ulong)(), c.c_uint()
    if not X.XQueryTree(d, inside or X.XDefaultRootWindow(d), c.byref(root), c.byref(parent), c.byref(all), c.byref(n)): return None
    windows = all[:n.value]
    for w in windows:
        s = c.c_char_p()
        if X.XFetchName(d, w, c.byref(s)) and s.value == name.encode(): return w
        if deeper := named(name, w): return deeper

def seen(window):   # (gamescope drops a window's panel when the window is hidden)
    looks = Looks()
    return bool(X.XGetWindowAttributes(d, window, c.byref(looks))) and looks.state == 2

def close(window):
    e = Event()
    e.client.type, e.client.window, e.client.format, e.client.message = 33, window, 32, X.XInternAtom(d, b'WM_PROTOCOLS', 0)
    e.client.l[0] = X.XInternAtom(d, b'WM_DELETE_WINDOW', 0)
    X.XSendEvent(d, window, 0, 0, c.byref(e))
    X.XFlush(d)

def until(what, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        if found := what(): return found
        time.sleep(.02)

work = tempfile.mkdtemp(prefix='close-', dir=os.getcwd())
cert, key = work + '/client.pem', work + '/key.pem'
sub.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '30', '-subj', '/CN=test', '-keyout', key, '-out', cert], check=True, capture_output=True)
der = sub.run(['bash', '-c', 'openssl x509 -in "$0" -pubkey -noout | openssl pkey -pubin -outform der', cert], check=True, capture_output=True)
pin = 'sha256//' + base64.b64encode(hashlib.sha256(der.stdout).digest()).decode()

def case(title, answers):
    mac, heard, came = socket.create_server(('127.0.0.1', 0)), [b''], threading.Event()
    def serve():
        s, _ = mac.accept()
        if answers:
            tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            tls.load_cert_chain(cert, key)
            s = tls.wrap_socket(s, server_side=True)
        came.set()
        try:
            while answers and (more := s.recv(4096)): heard[0] += more
        except OSError: pass
        time.sleep(60)   # (and `s` stays open)
    threading.Thread(target=serve, daemon=True).start()
    app = sub.Popen(sys.argv[1:] + ['--host', '127.0.0.1', '--port', str(mac.getsockname()[1]), '--keys', work, '--pin', pin, '--config', work, '--window', 'x', '--title', title])
    window = until(lambda: named(title))
    ok = bool(window) and came.wait(20) and bool(until(lambda: seen(window)))
    time.sleep(1)
    start = time.time()
    if ok: close(window)
    gone = ok and until(lambda: not seen(window), 30) and time.time() - start
    try: app.wait(30)
    except sub.TimeoutExpired: app.kill()
    ended = time.time() - start
    time.sleep(.2)
    good = ok and gone < .3 and ended < 2 and (not answers or b'quit' in heard[0])
    print('ok   ' if good else 'FAIL ', f'{title}: the window is gone after {gone or 0:.2f} s, the app after {ended:.2f} s' + (', with a goodbye' if b'quit' in heard[0] else ''), flush=True)
    return good

results = [case('a Mac that does not answer', False), case('a Mac that answers', True)]
sub.run(['rm', '-rf', work])
sys.exit(not all(results))
