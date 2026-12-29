// Keys as the Mac app takes them: Linux's codes, on a US keyboard. A real keyboard's come as they
// are. SteamVR's own keyboard types by giving a key any character it likes for a moment, so what
// counts there is the character: it becomes the US key that types it, with Shift if it needs that.
#pragma once

#include <X11/XKBlib.h>
#include <X11/keysym.h>
#include <linux/input-event-codes.h>

#include <cstring>

struct Key { int code; bool shift; };

inline Key usKey(unsigned long keysym) {
    static const struct { const char *plain, *shifted; int first; } rows[] = {
        {"1234567890-=", "!@#$%^&*()_+", KEY_1},
        {"qwertyuiop[]", "QWERTYUIOP{}", KEY_Q},
        {"asdfghjkl;'`", "ASDFGHJKL:\"~", KEY_A},
        {"\\zxcvbnm,./", "|ZXCVBNM<>?", KEY_BACKSLASH},
    };
    if (keysym == ' ') return {KEY_SPACE, false};
    if (keysym < 0x21 || keysym > 0x7e) return {0, false};
    for (const auto &row : rows) {
        if (const char *at = std::strchr(row.plain, int(keysym))) return {row.first + int(at - row.plain), false};
        if (const char *at = std::strchr(row.shifted, int(keysym))) return {row.first + int(at - row.shifted), true};
    }
    return {0, false};
}

// For a key press on X: its Linux code, and whether the Mac needs Shift with it.
inline Key macKey(Display *display, unsigned keycode, unsigned state) {
    const int code = int(keycode) - 8;
    const unsigned long plain = XkbKeycodeToKeysym(display, KeyCode(keycode), XkbGroupForCoreState(state), 0);
    const Key us = usKey(plain);
    if (us.code && (us.code != code || us.shift)) return us;
    return {code, false};
}
