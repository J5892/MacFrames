# Plays a pointer and a keyboard to the X display it runs on, for tests/headset.sh. The end does as
# SteamVR's own keyboard does: gives a key another character for a moment, types it, and puts it back.
import ctypes as c, sys, time
X, T = c.CDLL('libX11.so.6'), c.CDLL('libXtst.so.6')
X.XOpenDisplay.restype = c.c_void_p
d = c.c_void_p(X.XOpenDisplay(None))
sync = lambda: X.XSync(d, 0)
def move(x, y): T.XTestFakeMotionEvent(d, -1, x, y, 0); sync(); time.sleep(.1)
def button(n, down): T.XTestFakeButtonEvent(d, n, down, 0); sync(); time.sleep(.05)
def key(code, down): T.XTestFakeKeyEvent(d, code + 8, down, 0); sync(); time.sleep(.05)
def give(code, *symbols): X.XChangeKeyboardMapping(d, code + 8, len(symbols), (c.c_ulong * len(symbols))(*symbols), 1); sync(); time.sleep(.1)
if sys.argv[1:2] == ['click']:
    x, y = map(int, sys.argv[2:]); move(x - 40, y); move(x, y); button(1, 1); button(1, 0); time.sleep(.3); move(x + 5, y); sys.exit()
if sys.argv[1:] == ['beside']:   # a window of 1728x1078, and where gamescope puts a laser that's beside it
    move(800, 500)
    for x, y in ((0, 700), (1727, 300)): move(x, y); button(1, 1); button(1, 0); button(4, 1); button(4, 0)
    move(900, 600); button(1, 1); move(0, 650); button(1, 0); time.sleep(.3); sys.exit()   # (a drag goes there)
move(100, 50); move(640, 360)
for n in (1, 3, 2): button(n, 1); button(n, 0)
button(1, 1); move(700, 400); button(1, 0)
for n in (4, 5, 6, 7): button(n, 1); button(n, 0)
for code in (30, 57, 28, 103, 15, 125): key(code, 1); key(code, 0)     # a space return up tab super
key(42, 1); key(30, 1); key(30, 0); key(42, 0)                         # shift-a
key(29, 1); key(46, 1); key(46, 0); key(29, 0)                         # control-c
for char in 'hZ?1':   # (given just Z, X makes the key a z that Shift makes a Z)
    give(2, ord(char), ord(char)); key(2, 1); key(2, 0)
give(2, ord('1'), ord('!')); key(2, 1); key(2, 0)
key(30, 1); time.sleep(1); key(30, 0)                                  # held
