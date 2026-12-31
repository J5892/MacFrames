// What the app's processes tell each other and SteamVR's window compositor, gamescope. It works the same
// inside a Flatpak, where no process sees those of another start, and gamescope's own tool isn't there.
#pragma once
#include <cerrno>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <filesystem>
#include <set>
#include <string>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <unistd.h>

namespace session {

inline std::string env(const char *name) { const char *v = getenv(name); return v ? v : ""; }
inline std::string runtime() { const std::string r = env("XDG_RUNTIME_DIR"); return r.empty() ? "/tmp/macframes-" + std::to_string(getuid()) : r; }

// Each process holds a lock on "all", and on its window's file. The system lets go of them however it ends.
inline std::string folder() {
    static const std::string made = [] {
        const std::string flatpak = env("FLATPAK_ID"), display = env("GAMESCOPE_WAYLAND_DISPLAY");
        const std::string f = runtime() + (flatpak.empty() ? "/macframes" : "/app/" + flatpak) + "/open-" + (display.empty() ? "none" : std::filesystem::path(display).filename().string());
        std::error_code none;
        // (without a runtime folder it's in /tmp, where another user could have made it first)
        if (const std::string r = runtime(); env("XDG_RUNTIME_DIR").empty()) {
            struct stat s{};
            mkdir(r.c_str(), 0700);
            if (lstat(r.c_str(), &s) || !S_ISDIR(s.st_mode) || s.st_uid != getuid() || s.st_mode & 077) return std::string("/nowhere");
        }
        std::filesystem::create_directories(f, none);
        return f;
    }();
    return made;
}

inline std::string named(const std::string &window) {
    std::string s = "window-";
    for (const unsigned char c : window) s += "0123456789abcdef"[c >> 4], s += "0123456789abcdef"[c & 15];
    return s;
}

inline int all = -1;

inline int hold(const std::string &name) {
    const int fd = open((folder() + "/" + name).c_str(), O_RDWR | O_CREAT | O_CLOEXEC, 0600);
    while (fd >= 0 && flock(fd, LOCK_SH) != 0 && errno == EINTR) {}
    return fd;
}

// To close every panel, a file's time is changed: each panel looks whether that's another than when it
// began. That reaches the ones of every start of the app, and needs no Mac.
inline long long closedAt() {
    struct stat s{};
    return stat((folder() + "/close").c_str(), &s) ? 0 : s.st_mtim.tv_sec * 1'000'000'000LL + s.st_mtim.tv_nsec;
}
inline long long before = 0;
inline bool toClose() { return closedAt() != before; }
inline bool closeAll() {
    const int fd = open((folder() + "/close").c_str(), O_WRONLY | O_CREAT | O_CLOEXEC, 0600);
    const bool ok = fd >= 0 && futimens(fd, nullptr) == 0;
    if (fd >= 0) close(fd);
    return ok;
}

inline void begin(const std::string &window) {
    before = closedAt();
    all = hold("all");
    if (!window.empty()) hold(named(window));   // (until the process ends)
}

// Whether this is the last of the app's processes on this display. One that starts now waits until this one has ended.
inline bool alone() { return all < 0 || flock(all, LOCK_EX | LOCK_NB) == 0; }

// Of these windows, those that have a panel.
template <class Ids> std::set<std::string> running(const Ids &ids) {
    std::set<std::string> held;
    for (const std::string &id : ids) {
        const int fd = open((folder() + "/" + named(id)).c_str(), O_RDWR | O_CLOEXEC);
        if (fd < 0) continue;
        if (flock(fd, LOCK_EX | LOCK_NB) != 0) held.insert(id);
        close(fd);
    }
    return held;
}

// Sets one of gamescope's settings: what its gamescopectl does, in Wayland's own words.
class Gamescope {
public:
    ~Gamescope() { if (fd >= 0) close(fd); }

    bool set(const std::string &name, const std::string &value) {
        const std::string display = env("GAMESCOPE_WAYLAND_DISPLAY");
        sockaddr_un to{};
        to.sun_family = AF_UNIX;
        const std::string path = display[0] == '/' ? display : runtime() + "/" + display;
        if (path.size() >= sizeof to.sun_path) return false;
        std::memcpy(to.sun_path, path.c_str(), path.size() + 1);
        fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
        const timeval limit{2, 0};
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof limit);
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof limit);
        if (fd < 0 || connect(fd, reinterpret_cast<sockaddr *>(&to), sizeof to) != 0) return false;
        // 1 is the display. It gives the list of what there is (2), and says when that was all (3).
        if (!send(1, 1, word(2)) || !send(1, 0, word(3)) || !until(3) || !found) return false;
        const std::string kind = "gamescope_private";
        return send(2, 0, word(found) + text(kind) + word(1) + word(4)) && send(4, 1, text(name) + text(value)) && send(1, 0, word(5)) && until(5) && executed;
    }

private:
    int fd = -1;
    uint32_t found = 0;
    bool executed = false;

    static std::string word(uint32_t v) { return {reinterpret_cast<const char *>(&v), 4}; }
    static std::string text(const std::string &s) { std::string t = word(static_cast<uint32_t>(s.size() + 1)) + s + '\0'; t.resize((t.size() + 3) / 4 * 4); return t; }

    bool send(uint32_t object, uint32_t request, const std::string &rest) {
        const std::string m = word(object) + word(static_cast<uint32_t>(rest.size() + 8) << 16 | request) + rest;
        return ::send(fd, m.data(), m.size(), MSG_NOSIGNAL) == static_cast<ssize_t>(m.size());
    }

    bool read(void *to, size_t size) { return size == 0 || recv(fd, to, size, MSG_WAITALL) == static_cast<ssize_t>(size); }

    // Reads what gamescope says, up to its answer to `sync`.
    bool until(uint32_t sync) {
        for (uint32_t head[2]; read(head, 8);) {
            const uint32_t object = head[0], event = head[1] & 0xffff, size = head[1] >> 16;
            if (size < 8) return false;
            std::string body(size - 8, 0);
            if (!read(body.data(), body.size()) || (object == 1 && event == 0)) return false;   // (that event is an error)
            if (object == sync) return true;
            if (object == 4 && event == 1) executed = true;
            if (object == 2 && event == 0 && body.size() > 8 && std::strncmp(body.c_str() + 8, "gamescope_private", body.size() - 8) == 0) std::memcpy(&found, body.data(), 4);
        }
        return false;
    }
};

}
