// Updates this app, as a Flatpak: SteamOS's own helper (Flatpak's portal) fetches the newest version from
// where this one came from and checks its signature. Which version is the newest, the Mac says (grid.h).
#pragma once

#include <dbus/dbus.h>

#ifndef VERSION
#define VERSION ""
#endif

class Update {
public:
    enum State { Idle, Running, Done, Failed };
    std::atomic<State> state{Idle};
    std::atomic<int> percent{0};

    static bool possible() { return !session::env("FLATPAK_ID").empty() && *VERSION; }
    // Whether `other` is a later version than this one: 0.10.0 is later than 0.9.1.
    static bool newer(const std::string &other, const std::string &mine = VERSION) {
        int a[4]{}, b[4]{};
        char rest = 0;
        if (std::sscanf(other.c_str(), "%d.%d.%d.%d%c", &a[0], &a[1], &a[2], &a[3], &rest) < 2 || rest) return false;
        std::sscanf(mine.c_str(), "%d.%d.%d.%d", &b[0], &b[1], &b[2], &b[3]);
        return std::lexicographical_compare(b, b + 4, a, a + 4);
    }
    std::string why() { std::lock_guard hold(lock); return trouble; }

    // `tell` is called when something changed.
    void start(std::function<void()> tell) {
        if (state == Running) return;
        state = Running, percent = 0;
        std::thread([this, tell = std::move(tell)] {
            std::string wrong;
            try { fetch(tell); } catch (const Trouble &t) { wrong = t.what(); }
            say(wrong.empty() ? "update: done" : "update: " + wrong);
            { std::lock_guard hold(lock); trouble = wrong; }
            state = wrong.empty() ? Done : Failed;
            tell();
        }).detach();
    }

    // Opens the newest version, which is there since Done. The windows that are open stay as they are.
    static bool reopen(const std::vector<std::string> &arguments) {
        try {
            Bus bus;
            Call call(kPortal, "/org/freedesktop/portal/Flatpak", kPortal, "Spawn");
            DBusMessageIter i, a, b, e;
            dbus_message_iter_init_append(call.m, &i);
            const auto bytes = [](DBusMessageIter *on, const std::string &s) {   // (with its 0)
                DBusMessageIter x;
                const char *p = s.c_str();
                dbus_message_iter_open_container(on, DBUS_TYPE_ARRAY, "y", &x);
                dbus_message_iter_append_fixed_array(&x, DBUS_TYPE_BYTE, &p, int(s.size() + 1));
                dbus_message_iter_close_container(on, &x);
            };
            bytes(&i, "/");
            dbus_message_iter_open_container(&i, DBUS_TYPE_ARRAY, "ay", &a);
            bytes(&a, "macframes");
            for (const auto &one : arguments) bytes(&a, one);
            dbus_message_iter_close_container(&i, &a);
            dbus_message_iter_open_container(&i, DBUS_TYPE_ARRAY, "{uh}", &a);
            dbus_message_iter_close_container(&i, &a);
            dbus_message_iter_open_container(&i, DBUS_TYPE_ARRAY, "{ss}", &a);
            for (const char *name : {"DISPLAY", "GAMESCOPE_WAYLAND_DISPLAY"}) if (const std::string value = session::env(name); !value.empty()) {
                const char *v = value.c_str();
                dbus_message_iter_open_container(&a, DBUS_TYPE_DICT_ENTRY, nullptr, &e);
                dbus_message_iter_append_basic(&e, DBUS_TYPE_STRING, &name);
                dbus_message_iter_append_basic(&e, DBUS_TYPE_STRING, &v);
                dbus_message_iter_close_container(&a, &e);
            }
            dbus_message_iter_close_container(&i, &a);
            const dbus_uint32_t newest = 2;   // (FLATPAK_SPAWN_FLAGS_LATEST_VERSION)
            dbus_message_iter_append_basic(&i, DBUS_TYPE_UINT32, &newest);
            dbus_message_iter_open_container(&i, DBUS_TYPE_ARRAY, "{sv}", &b);
            dbus_message_iter_close_container(&i, &b);
            bus.ask(call, 20);
            return true;
        } catch (const Trouble &t) { say(std::string("update: can't open the new version: ") + t.what()); return false; }
    }

private:
    static constexpr const char *kPortal = "org.freedesktop.portal.Flatpak", *kMonitor = "org.freedesktop.portal.Flatpak.UpdateMonitor";
    std::mutex lock;
    std::string trouble;

    struct Call {
        DBusMessage *m;
        Call(const char *to, const char *at, const char *of, const char *what) : m(dbus_message_new_method_call(to, at, of, what)) {}
        ~Call() { dbus_message_unref(m); }
        Call(const Call &) = delete;
        void nothing(DBusMessageIter *i) { DBusMessageIter d; dbus_message_iter_open_container(i, DBUS_TYPE_ARRAY, "{sv}", &d); dbus_message_iter_close_container(i, &d); }
    };
    struct Bus {
        DBusConnection *c = nullptr;
        Bus() {
            DBusError e;
            dbus_error_init(&e);
            c = dbus_bus_get_private(DBUS_BUS_SESSION, &e);
            check(e);
            dbus_connection_set_exit_on_disconnect(c, false);
        }
        ~Bus() { if (c) dbus_connection_close(c), dbus_connection_unref(c); }
        Bus(const Bus &) = delete;
        static void check(DBusError &e) { if (!dbus_error_is_set(&e)) return; const std::string s = e.message ? e.message : e.name; dbus_error_free(&e); throw Trouble(s); }
        std::string ask(Call &call, int seconds) {   // the path in the answer, if there's one
            DBusError e;
            dbus_error_init(&e);
            DBusMessage *r = dbus_connection_send_with_reply_and_block(c, call.m, seconds * 1000, &e);
            check(e);
            const char *s = nullptr;
            const std::string path = dbus_message_get_args(r, nullptr, DBUS_TYPE_OBJECT_PATH, &s, DBUS_TYPE_INVALID) && s ? s : "";
            dbus_message_unref(r);
            return path;
        }
    };

    void fetch(const std::function<void()> &tell) {
        static const bool threads = dbus_threads_init_default();
        (void)threads;
        Bus bus;
        Call make(kPortal, "/org/freedesktop/portal/Flatpak", kPortal, "CreateUpdateMonitor");
        DBusMessageIter i;
        dbus_message_iter_init_append(make.m, &i);
        make.nothing(&i);
        const std::string monitor = bus.ask(make, 20);
        if (monitor.empty()) throw Trouble("SteamOS didn't answer");
        Call go(kPortal, monitor.c_str(), kMonitor, "Update");
        dbus_message_iter_init_append(go.m, &i);
        const char *window = "";
        dbus_message_iter_append_basic(&i, DBUS_TYPE_STRING, &window);
        go.nothing(&i);
        bus.ask(go, 600);   // (the first time, SteamOS asks whether this app may update itself)
        for (double heard = now(); now() - heard < 120;) {
            if (!dbus_connection_read_write(bus.c, 500)) break;
            while (DBusMessage *m = dbus_connection_pop_message(bus.c)) {
                const bool ours = dbus_message_is_signal(m, kMonitor, "Progress");
                dbus_uint32_t status = 0, op = 0, ops = 1, progress = 0;
                std::string wrong;
                if (ours) read(m, status, op, ops, progress, wrong);
                dbus_message_unref(m);
                if (!ours) continue;
                heard = now();
                percent = int((op * 100 + progress) / std::max<dbus_uint32_t>(1, ops));
                if (status == 1) throw Trouble("The new version isn't there yet. Try again later");
                if (status == 2) return;
                if (status == 3) throw Trouble(wrong.empty() ? "SteamOS couldn't update it" : wrong);
                tell();
            }
        }
        throw Trouble("The update stopped halfway");
    }
    static void read(DBusMessage *m, dbus_uint32_t &status, dbus_uint32_t &op, dbus_uint32_t &ops, dbus_uint32_t &progress, std::string &wrong) {
        DBusMessageIter i, d, e, v;
        if (!dbus_message_iter_init(m, &i) || dbus_message_iter_get_arg_type(&i) != DBUS_TYPE_ARRAY) return;
        for (dbus_message_iter_recurse(&i, &d); dbus_message_iter_get_arg_type(&d) == DBUS_TYPE_DICT_ENTRY; dbus_message_iter_next(&d)) {
            const char *key = nullptr;
            dbus_message_iter_recurse(&d, &e);
            dbus_message_iter_get_basic(&e, &key);
            dbus_message_iter_next(&e);
            dbus_message_iter_recurse(&e, &v);
            const std::string k = key;
            const int type = dbus_message_iter_get_arg_type(&v);
            if (type == DBUS_TYPE_UINT32) for (auto [name, to] : {std::pair{"status", &status}, {"op", &op}, {"n_ops", &ops}, {"progress", &progress}}) if (k == name) dbus_message_iter_get_basic(&v, to);
            if (type == DBUS_TYPE_STRING && k == "error_message") { const char *s; dbus_message_iter_get_basic(&v, &s); wrong = s; }
        }
    }
};
