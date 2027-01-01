// The windows to pick from: a grid of them, each with a small picture of how it looks on the Mac now.
#pragma once

#include <turbojpeg.h>

struct Listed { std::string id, title, app; int width, height; bool minimized, elsewhere; int menus = -1; };   // menus: whether its app's menus are on top of it (-1: this Mac can't)

// Without emoji: their font has one size, far bigger than the text around them.
static std::string worded(const std::string &s) {
    std::string out;
    for (size_t i = 0; i < s.size();) {
        const auto c = static_cast<unsigned char>(s[i]);
        const size_t n = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
        const std::string one = s.substr(i, n);
        i += n;
        if ((n == 4 && one.rfind("\xF0\x9F", 0) == 0) || one == "\xEF\xB8\x8F" || one == "\xE2\x80\x8D") continue;
        if (one == " " && (out.empty() || out.back() == ' ')) continue;
        out += one;
    }
    while (!out.empty() && out.back() == ' ') out.pop_back();
    return out;
}

static std::vector<Listed> listed(json_t *j) {
    std::vector<Listed> found;
    size_t i;
    json_t *w;
    json_array_foreach(json_object_get(j, "windows"), i, w) {
        found.push_back({text(w, "id"), worded(text(w, "title")), text(w, "app"), int(json_integer_value(json_object_get(w, "width"))),
                         int(json_integer_value(json_object_get(w, "height"))), bool(json_is_true(json_object_get(w, "minimized"))),
                         bool(json_is_true(json_object_get(w, "elsewhere"))), json_is_boolean(json_object_get(w, "menus")) ? int(json_is_true(json_object_get(w, "menus"))) : -1});
    }
    // An app's windows in the order they were opened, so nothing moves when another comes to the front.
    std::stable_sort(found.begin(), found.end(), [](const Listed &a, const Listed &b) {
        const int c = SDL_strcasecmp(a.app.c_str(), b.app.c_str());
        return c ? c < 0 : a.id < b.id;
    });
    return found;
}

// The next message, or false when none came in time.
static bool await(Link &link, Packet &p, double seconds, const std::atomic<bool> *stop = nullptr) {
    for (const double end = now() + seconds; !link.read(p);) {
        if (now() > end || (stop && *stop)) return false;
        pollfd wait{link.fd, short(POLLIN | (link.wantsWrite() ? POLLOUT : 0)), 0};
        poll(&wait, 1, 100);
        link.flush();
    }
    return true;
}

static std::vector<Listed> fetch(std::string *raw = nullptr) {
    const auto reached = reach(options.mac);
    Link &link = *reached;
    link.send('J', R"({"version":1,"op":"list"})");
    Packet p;
    if (!await(link, p, 15)) throw Trouble(kSlow);
    if (raw) raw->assign(p.data.begin(), p.data.end());
    json_t *j = parsed(p);
    const std::string error = text(j, "error");
    auto found = listed(j);
    json_decref(j);
    if (!error.empty()) throw Trouble(error);
    return found;
}

// Cuts round corners out of a picture, smoothly.
static void rounded(SDL_Surface *s, float radius) {
    for (int y = 0; y < s->h; ++y) {
        auto *row = static_cast<uint8_t *>(s->pixels) + y * s->pitch;
        const float dy = std::max({radius - (float(y) + 0.5f), float(y) + 0.5f - (float(s->h) - radius), 0.0f});
        if (dy == 0) continue;
        for (int x = 0; x < s->w; ++x) {
            const float dx = std::max({radius - (float(x) + 0.5f), float(x) + 0.5f - (float(s->w) - radius), 0.0f});
            const float in = std::clamp(radius + 0.5f - SDL_sqrtf(dx * dx + dy * dy), 0.0f, 1.0f);
            if (dx > 0) row[x * 4 + 3] = uint8_t(float(row[x * 4 + 3]) * in);
        }
    }
}

static SDL_Surface *decoded(const uint8_t *data, size_t size) {
    if (size > 8 && !std::memcmp(data, "\x89PNG", 4)) {
        // (a small file can hold a picture that fills the memory: its size comes first in it)
        auto number = [&](size_t at) { return uint32_t(data[at]) << 24 | uint32_t(data[at + 1]) << 16 | uint32_t(data[at + 2]) << 8 | data[at + 3]; };
        if (size < 33 || std::memcmp(data + 12, "IHDR", 4) || number(16) > 1024 || number(20) > 1024) return nullptr;
        SDL_Surface *s = SDL_LoadPNG_IO(SDL_IOFromConstMem(data, size), true);
        SDL_Surface *out = s ? SDL_ConvertSurface(s, SDL_PIXELFORMAT_RGBA32) : nullptr;
        SDL_DestroySurface(s);
        return out;
    }
    tjhandle t = tjInitDecompress();
    int w = 0, h = 0, sampling, space;
    SDL_Surface *s = nullptr;
    if (!tjDecompressHeader3(t, data, static_cast<unsigned long>(size), &w, &h, &sampling, &space) && w > 0 && h > 0 && w <= 2048 && h <= 2048 &&
        (s = SDL_CreateSurface(w, h, SDL_PIXELFORMAT_RGBA32)) &&
        tjDecompress2(t, data, static_cast<unsigned long>(size), static_cast<unsigned char *>(s->pixels), w, s->pitch, h, TJPF_RGBA, 0) && tjGetErrorCode(t) == TJERR_FATAL)
        SDL_DestroySurface(s), s = nullptr;
    tjDestroy(t);
    if (s) rounded(s, 7);
    return s;
}

// What's open on the Mac, kept up to date on a thread of its own.
class Feed {
public:
    std::mutex lock;                              // for these:
    std::vector<Listed> windows;
    std::map<std::string, SDL_Surface *> fresh;   // pictures the grid hasn't taken yet
    std::string trouble = "Looking for your Mac's windows…", note;
    std::string code;                             // to type on the Mac, while pairing
    std::set<std::string> open;                   // windows that have a panel already
    std::atomic<double> used{now()};              // when someone last pointed at the grid
    std::atomic<bool> hurry{false};
    std::atomic<bool> again{false};               // someone wants another try at pairing
    bool pointer = false, across = false, gaze = false;   // whether the Mac's pointer can go by the panels, and does (with the lock)
    std::string newest;                                   // the newest version of this app there is (with the lock)
    std::vector<std::string> orders;                      // for the Mac (with the lock)

    const Uint32 event;

    Feed(Uint32 event, int width, int height) : event(event), width(width), height(height) { std::thread([this] { run(); }).detach(); }

private:
    const int width, height;
    int failed = 0;       // codes that turned out wrong
    bool plain = false;   // a Mac app from before the grid: only its list

    void tell() { SDL_Event e{}; e.type = event; SDL_PushEvent(&e); }

    void run() {
        for (;;) {
            try { if (!options.mac.paired()) pair(); else if (plain) list(); else grid(); } catch (const Trouble &t) {
                if (std::string(t.what()) == "This Mac doesn't send that") { plain = true; continue; }
                say(std::string("grid: ") + t.what());
                { std::lock_guard hold(lock); trouble = t.what(); code.clear(); }
                tell();
                // Each code is a guess for whoever answers in the Mac's place, so they don't go on by themselves.
                if (failed >= 3 && !options.mac.paired()) {
                    pause(4, 4);
                    tellThem("The code was wrong three times. Click here for another try");
                    for (again = false; !again;) SDL_Delay(50);
                    failed = 0;
                    tellThem("Looking for your Mac…");
                } else pause(2, 2);
            }
        }
    }

    // Until it's time to look again: soon while someone is choosing, seldom otherwise.
    void pause(double soon, double seldom) {
        for (const double from = now(); !hurry.exchange(false) && now() - from < (now() - used < 15 ? soon : seldom);) SDL_Delay(50);
    }

    void show(std::vector<Listed> found, const std::string &why) {
        auto panels = running(found);
        { std::lock_guard hold(lock); trouble = found.empty() ? "There are no windows open on your Mac" : ""; note = why; windows = std::move(found); open = std::move(panels); }
        tell();
    }

    void tellThem(const std::string &what, const std::string &digits = "") {
        { std::lock_guard hold(lock); trouble = what; code = digits; }
        tell();
    }

    static json_t *answer(Link &link, double seconds) {
        Packet p;
        if (!await(link, p, seconds)) throw Trouble(kSlow);
        json_t *j = parsed(p);
        const std::string error = text(j, "error");
        if (error.empty()) return j;
        json_decref(j);
        throw Trouble(error);
    }
    static std::string taken(json_t *j, const char *key) { const std::string value = text(j, key); json_decref(j); return value; }

    static std::string name() {
        char s[65] = "";
        gethostname(s, 64);
        return s;
    }

    // Finds a Mac that's waiting for a headset and shows it that this is the one meant.
    void pair() {
        Mac &mac = options.mac;
        const std::string mine = certificate(mac.folder);
        const auto hosts = mac.fixed ? std::vector{mac.host} : scan(mac.port);
        if (hosts.empty()) throw Trouble("Looking for your Mac. Open MacFrames on it, on the same network");
        // Everyone is asked before a code is shown: with two that want it, the first to answer may not be the Mac that's meant.
        struct Asked { Mac there; std::unique_ptr<Link> link; std::string name; };
        std::vector<Asked> ready;
        std::string why;
        for (const std::string &host : hosts) {
            Mac there = mac;
            there.host = host;
            try {
                auto link = std::make_unique<Link>(there, true);
                json_t *ask = json_pack("{s:i, s:s, s:s}", "version", 1, "op", "pair", "name", name().c_str());
                char *body = json_dumps(ask, JSON_COMPACT);
                json_decref(ask);
                link->send('J', body);
                free(body);
                json_t *said = answer(*link, 5);
                std::string who = worded(text(said, "name"));
                if (who.size() > 60) { size_t end = 60; while (end && (static_cast<unsigned char>(who[end]) & 0xC0) == 0x80) --end; who = who.substr(0, end) + "…"; }
                if (taken(said, "pair") != "code") continue;
                // (one Mac can have two addresses)
                if (std::none_of(ready.begin(), ready.end(), [&](const Asked &a) { return a.link->peerPin == link->peerPin; })) ready.push_back({there, std::move(link), who});
            } catch (const Trouble &t) { why = t.what(); }
        }
        if (ready.empty()) throw Trouble(why.empty() ? "Your Mac didn't answer" : why);
        if (ready.size() > 1) {
            std::string names;
            for (const Asked &a : ready) names += (names.empty() ? "" : ", ") + (a.name.empty() ? a.there.host : a.name + " (" + a.there.host + ")");
            throw Trouble("More than one Mac wants to pair: " + names + ". Close the Pair window on the others");
        }
        Link &link = *ready[0].link;
        Mac there = ready[0].there;
        uint32_t code;
        do { std::memcpy(&code, randomBytes(4).data(), 4); } while (code >= 4'294'000'000u);   // (every code as likely)
        code %= 1'000'000;
        char digits[16];
        std::snprintf(digits, sizeof digits, "%03u %03u", code / 1000, code % 1000);
        if (options.seconds > 0) say(std::string("code ") + digits);   // (only the tests set it)
        tellThem("Type this code in “Pair a headset…” on " + (ready[0].name.empty() ? "your Mac" : ready[0].name), digits);
        if (taken(answer(link, 600), "pair") != "go") throw Trouble("Your Mac sent something this app doesn't understand");
        ++failed;   // (until it turns out right)
        const std::string both = sha256(mine) + sha256(link.peer);
        for (int i = 0; i < 20; ++i) {
            const std::string nonce = randomBytes(32);
            link.send('J', "{\"commit\":\"" + base64(commitment("headset", i, code, nonce, both)) + "\"}");
            const std::string theirs = unbase64(taken(answer(link, 15), "commit"));
            if (theirs.size() != 32) throw Trouble("Your Mac sent something this app doesn't understand");
            link.send('J', "{\"nonce\":\"" + base64(nonce) + "\"}");
            const std::string opened = unbase64(taken(answer(link, 15), "nonce"));
            if (opened.size() != 32 || commitment("mac", i, code, opened, both) != theirs) throw Trouble("That wasn't the code. Here comes a new one");
        }
        failed = 0;
        there.pin = link.peerPin;
        there.keys = {there.folder};
        there.own = true;
        there.save();
        mac = there;
        say("grid: paired");
        tellThem("Paired. Looking for your Mac's windows…");
    }

    // Paired by way of Frametop so far: gets a key of this app's own, so that it needs Frametop no more.
    bool moved = false;
    void move() {
        if (moved || options.mac.own || options.mac.fixed) return;
        moved = true;   // (one try each time the app is opened)
        try {
            Mac next = options.mac;
            const std::string mine = certificate(next.folder);
            Link link(options.mac);
            json_t *ask = json_pack("{s:i, s:s, s:s, s:s}", "version", 1, "op", "enroll", "name", name().c_str(), "cert", base64(mine).c_str());
            char *body = json_dumps(ask, JSON_COMPACT);
            json_decref(ask);
            link.send('J', body);
            free(body);
            json_t *j = answer(link, 15);
            next.port = std::to_string(json_integer_value(json_object_get(j, "port")));
            next.pin = taken(j, "pin");
            next.keys = {next.folder};
            next.own = true;
            // Only what works is kept.
            Link there(next);
            there.send('J', R"({"version":1,"op":"list"})");
            json_decref(answer(there, 15));
            next.save();
            options.mac = next;
            say("grid: this headset has a pairing of its own now");
        } catch (const Trouble &t) { say(std::string("grid: still paired by way of Frametop: ") + t.what()); }
    }

    void list() {
        show(fetch(), "For pictures of the windows, update MacFrames on the Mac");
        pause(5, 20);
    }

    void grid() {
        const auto reached = reach(options.mac);
        Link &link = *reached;
        link.send('J', "{\"version\":1,\"op\":\"grid\",\"width\":" + std::to_string(width) + ",\"height\":" + std::to_string(height) + ",\"pointer\":1}");
        for (Packet p;;) {
            if (!await(link, p, 15)) throw Trouble(kSlow);
            if (p.type == 'P') {
                const size_t n = p.data.size() ? p.data[0] : 0;
                if (!n || p.data.size() < n + 2) continue;
                SDL_Surface *s = decoded(p.data.data() + 1 + n, p.data.size() - 1 - n);
                if (!s) continue;
                const std::string what(p.data.begin() + 1, p.data.begin() + 1 + long(n));
                std::lock_guard hold(lock);
                // (only of what's listed, or an app's icon, and not without end)
                const bool icon = what.rfind("icon:", 0) == 0;
                if (icon ? fresh.size() > 400 : std::none_of(windows.begin(), windows.end(), [&](const Listed &w) { return w.id == what; })) { SDL_DestroySurface(s); continue; }
                SDL_Surface *&at = fresh[what];
                SDL_DestroySurface(at);
                at = s;
                tell();
                continue;
            }
            json_t *j = parsed(p);
            const std::string error = text(j, "error"), why = text(j, "note");
            if (json_t *p = json_object_get(j, "pointer"); json_is_object(p)) {
                std::lock_guard hold(lock);
                pointer = true, across = json_is_true(json_object_get(p, "across")), gaze = json_is_true(json_object_get(p, "gaze"));
            }
            if (json_t *a = json_object_get(j, "app"); json_is_object(a)) { std::lock_guard hold(lock); newest = text(a, "newest"); }
            const bool round = json_is_true(json_object_get(j, "round")), all = json_is_array(json_object_get(j, "windows"));
            auto found = listed(j);
            json_decref(j);
            if (!error.empty()) throw Trouble(error);
            if (all) show(std::move(found), why);
            if (!round) continue;
            std::vector<Listed> listed;
            { std::lock_guard hold(lock); listed = windows; }
            auto panels = running(listed);
            { std::lock_guard hold(lock); open = std::move(panels); if (!windows.empty()) trouble.clear(); }
            tell();
            if (!options.mac.own) { move(); if (options.mac.own) return; }
            pause(1.5, 10);
            std::vector<std::string> out;
            { std::lock_guard hold(lock); out.swap(orders); }
            for (const auto &o : out) link.send('C', o);
            link.send('C', "again");
        }
    }

    // Those that have a panel: each is a process of its own.
    static std::set<std::string> running(const std::vector<Listed> &windows) {
        std::set<std::string> ids;
        for (const Listed &w : windows) ids.insert(w.id);
        return session::running(ids);
    }
};

// The apps whose windows the grid leaves out: a name a line, in this headset's own settings.
struct Hidden {
    std::set<std::string> apps;
    const std::string file = options.mac.folder + "/hidden";

    Hidden() { read(); }
    void read() {
        apps.clear();
        std::ifstream in(file);
        for (std::string line; std::getline(in, line);) if (!line.empty()) apps.insert(line);
    }
    void set(const std::string &app, bool hide) {
        read();   // (another grid may have changed it)
        if (hide) apps.insert(app); else apps.erase(app);
        mkdir(options.mac.folder.c_str(), 0700);
        const std::string next = file + ".new";
        { std::ofstream out(next); for (const auto &a : apps) out << a << "\n"; if (!out.flush()) { say("grid: can't keep what's hidden"); return; } }
        if (std::rename(next.c_str(), file.c_str())) say("grid: can't keep what's hidden");
        say(std::string("grid: ") + (hide ? "hides " : "shows ") + app);
    }
};

static void launch(const char *self, const Listed &w) {
    std::vector<std::string> args{self, "--window", w.id, "--title", w.title.empty() || w.title == w.app ? w.app : w.app + ": " + w.title};
    for (const auto &[name, value] : options.given) args.push_back("--" + name), args.push_back(value);
    const pid_t child = fork();
    if (child == 0) {
        // On its own from here: it stays when the grid closes.
        setsid();
        if (fork() != 0) _exit(0);
        std::vector<char *> argv;
        for (auto &a : args) argv.push_back(a.data());
        argv.push_back(nullptr);
        execv("/proc/self/exe", argv.data());
        _exit(127);
    }
    if (child > 0) waitpid(child, nullptr, 0);
}

static int pick(const char *self) {
    int w = 1360, h = 900;
    SDL_Window *window = SDL_CreateWindow("MacFrames", w, h, 0);
    SDL_Renderer *r = window ? SDL_CreateRenderer(window, nullptr) : nullptr;
    if (!r) throw Trouble(std::string("no window: ") + SDL_GetError(), true);
    setIcon(window);

    using Color = SDL_Color;
    const Color kBack{19, 21, 26, 255}, kCard{34, 37, 45, 255}, kLit{47, 52, 64, 255}, kWell{25, 27, 33, 255}, kAccent{92, 150, 255, 255},
        kWhite{255, 255, 255, 255}, kGrey{172, 179, 193, 255}, kGreen{44, 122, 74, 255}, kPill{62, 67, 80, 255};
    const float kSide = 32, kGap = 24, kTop = 96, kPad = 10, kFoot = 78, kIcon = 46;
    // As many columns as fit cards of a readable width.
    int columns = 3;
    float card = 0, well = 0, row = 0;
    auto measure = [&] {
        columns = std::max(1, int((float(w) - 2 * kSide + kGap) / (380 + kGap)));
        card = SDL_floorf((float(w) - 2 * kSide - float(columns - 1) * kGap) / float(columns));
        well = SDL_floorf((card - 2 * kPad) * 0.6f);
        row = kPad + well + kFoot + kGap;
    };
    measure();

    Feed &feed = *new Feed(SDL_RegisterEvents(1), int(card - 2 * kPad), int(well));   // (it runs until the process ends)
    std::map<std::string, SDL_Texture *> pictures;

    // A round-cornered box of any size, drawn from one white one.
    SDL_Surface *shape = SDL_CreateSurface(64, 64, SDL_PIXELFORMAT_RGBA32);
    SDL_FillSurfaceRect(shape, nullptr, SDL_MapSurfaceRGBA(shape, 255, 255, 255, 255));
    rounded(shape, 14);
    SDL_Texture *round = SDL_CreateTextureFromSurface(r, shape);
    SDL_DestroySurface(shape);
    auto box = [&](SDL_FRect at, Color c, float radius = 14) {
        SDL_SetTextureColorMod(round, c.r, c.g, c.b);
        SDL_SetTextureAlphaMod(round, c.a);
        SDL_RenderTexture9Grid(r, round, nullptr, 16, 16, 16, 16, radius / 14, &at);
    };

    // Text is drawn once and kept until it's no longer asked for.
    struct Kept { SDL_Texture *texture; bool used; };
    std::map<std::string, Kept> kept;
    auto write = [&](const std::string &line, float size, bool bold, Color color, float left, float top, float most) -> float {
        if (line.empty() || most < 20) return 0;
        const std::string key = line + "\n" + std::to_string(size) + std::to_string(bold) + std::to_string(color.r) + std::to_string(int(most));
        auto it = kept.find(key);
        if (it == kept.end()) {
            std::string fits = line;
            int tw = 0, n = 0;
            TTF_GetStringSize(font(size, bold), line.c_str(), 0, &tw, &n);
            if (float(tw) > most) {
                size_t bytes = 0;
                int gap = 0;
                TTF_GetStringSize(font(size, bold), "…", 0, &gap, &n);
                TTF_MeasureString(font(size, bold), line.c_str(), 0, int(most) - gap, &tw, &bytes);
                fits = line.substr(0, bytes) + "…";
            }
            SDL_Surface *s = TTF_RenderText_Blended(font(size, bold), fits.c_str(), 0, color);
            if (!s) return 0;
            it = kept.emplace(key, Kept{SDL_CreateTextureFromSurface(r, s), true}).first;
            SDL_DestroySurface(s);
        }
        it->second.used = true;
        SDL_FRect at{SDL_roundf(left), SDL_roundf(top), 0, 0};
        SDL_GetTextureSize(it->second.texture, &at.w, &at.h);
        SDL_RenderTexture(r, it->second.texture, nullptr, &at);
        return at.w;
    };
    // A picture in the middle of a place, whole, and no more than `most` times its size.
    auto place = [&](SDL_Texture *t, SDL_FRect in, float most) {
        float tw, th;
        SDL_GetTextureSize(t, &tw, &th);
        const float fit = std::min({in.w / tw, in.h / th, most});
        const SDL_FRect at{SDL_roundf(in.x + (in.w - tw * fit) / 2), SDL_roundf(in.y + (in.h - th * fit) / 2), tw * fit, th * fit};
        SDL_RenderTexture(r, t, nullptr, &at);
    };

    // What there are cards for: the windows, or on the other tab the hidden apps, whether open now or not.
    Hidden hidden;
    bool away = false;   // on that tab
    auto cards = [&] {   // (with the lock held)
        std::vector<Listed> out;
        if (!away) {
            for (const Listed &one : feed.windows) if (!hidden.apps.count(one.app)) out.push_back(one);
            return out;
        }
        for (const std::string &app : hidden.apps) {
            const auto n = std::count_if(feed.windows.begin(), feed.windows.end(), [&](const Listed &one) { return one.app == app; });
            out.push_back({"", !n ? "Not open" : n == 1 ? "1 window" : std::to_string(n) + " windows", app, 0, 0, false, false, -1});
        }
        std::stable_sort(out.begin(), out.end(), [](const Listed &a, const Listed &b) { return SDL_strcasecmp(a.app.c_str(), b.app.c_str()) < 0; });
        return out;
    };
    auto wide = [&](const std::string &words, float size) { int tw = 0, th = 0; TTF_GetStringSize(font(size, true), words.c_str(), 0, &tw, &th); return float(tw); };
    auto within = [](const SDL_FRect &in, float px, float py) { return px >= in.x && px < in.x + in.w && py >= in.y && py < in.y + in.h; };
    // The two tabs, at the top right.
    auto tab = [&](bool second) -> SDL_FRect {
        const float b = wide("Hidden", 20) + 36, a = wide("Windows", 20) + 36;
        return second ? SDL_FRect{float(w) - kSide - b, 26, b, 44} : SDL_FRect{float(w) - kSide - b - 8 - a, 26, a, 44};
    };
    // The two switches for the Mac's pointer, left of the tabs.
    static const char *const kSwitches[2] = {"3D pointer", "Follow my eyes"};
    static const char *const kNotes[2][2] = {{"Move your Mac's mouse past a window's edge", "and into the panel next to it."},
                                             {"Look at another panel, then move your Mac's", "mouse: the pointer jumps there."}};
    auto lever = [&](int i) -> SDL_FRect {
        const float b = wide(kSwitches[1], 18) + 62, a = wide(kSwitches[0], 18) + 62, end = tab(false).x - 24;
        return i ? SDL_FRect{end - b, 26, b, 44} : SDL_FRect{end - b - 6 - a, 26, a, 44};
    };
    // Beside the count, while there are panels (with the lock held). Without room for it, it isn't there.
    static const char *const kClose = "Close all";
    SDL_FRect closer{};
    // And beside that, when there's a newer version.
    Update &update = *new Update;
    SDL_FRect updater{};
    const auto stale = [&] { return Update::possible() && Update::newer(feed.newest); };   // (with the lock held)
    float scroll = 0, x = -1, y = -1, pressedX = 0, pressedAt = -1, dragged = 0, from = 0;
    const double began = now();
    auto at = [&](float px, float py) -> int {   // which card is there
        if (py < kTop || px < kSide) return -1;
        const float cx = px - kSide, cy = py - kTop + scroll;
        const int column = int(cx / (card + kGap)), line = int(cy / row);
        if (column >= columns || cx - float(column) * (card + kGap) > card || cy - float(line) * row > row - kGap) return -1;
        const int i = line * columns + column;
        return i < int(cards().size()) ? i : -1;   // (with the lock held)
    };
    auto button = [&](int i) -> SDL_FRect {   // a card's own button, on its picture
        const float left = kSide + float(i % columns) * (card + kGap), top = kTop + float(i / columns) * row - scroll;
        return {left + kPad + 8, top + kPad + 8, wide(away ? "Show app" : "Hide app", 17) + 28, 38};
    };

    // And under it, one for the app's menus on top of its windows.
    const auto menusSay = [](const Listed &one) { return one.menus ? "Hide menu bar" : "Show menu bar"; };
    auto second = [&](int i, const Listed &one) -> SDL_FRect {
        const SDL_FRect at = button(i);
        return one.menus < 0 || away ? SDL_FRect{} : SDL_FRect{at.x, at.y + at.h + 6, wide(menusSay(one), 17) + 28, at.h};
    };

    for (bool open = true; open;) {
        SDL_Event e;
        for (bool some = SDL_WaitEventTimeout(&e, 500); some; some = SDL_PollEvent(&e)) {
            if (e.type >= SDL_EVENT_KEY_DOWN && e.type < SDL_EVENT_CLIPBOARD_UPDATE) {
                if (now() - feed.used > 15) feed.hurry = true;   // (someone is back)
                feed.used = now();
            }
            switch (e.type) {
            case SDL_EVENT_QUIT: case SDL_EVENT_WINDOW_CLOSE_REQUESTED: open = false; break;
            case SDL_EVENT_MOUSE_MOTION:
                x = e.motion.x, y = e.motion.y;
                if (pressedAt >= 0) { dragged = std::max({dragged, SDL_fabsf(y - pressedAt), SDL_fabsf(x - pressedX)}); if (dragged > 14) scroll = from + pressedAt - y; }
                break;
            case SDL_EVENT_WINDOW_MOUSE_LEAVE: x = y = -1; break;
            case SDL_EVENT_MOUSE_WHEEL: scroll -= e.wheel.y * (e.wheel.y == SDL_roundf(e.wheel.y) ? 80 : 160); break;   // (a joystick sends parts of steps)
            case SDL_EVENT_KEY_DOWN: if (e.key.key == SDLK_ESCAPE) open = false; else if (e.key.key == SDLK_F5) feed.hurry = true; break;
            case SDL_EVENT_MOUSE_BUTTON_DOWN:
                if (e.button.button == SDL_BUTTON_LEFT && pressedAt < 0) x = pressedX = e.button.x, y = pressedAt = e.button.y, dragged = 0, from = scroll;
                break;
            case SDL_EVENT_MOUSE_BUTTON_UP: {
                if (e.button.button != SDL_BUTTON_LEFT || pressedAt < 0) break;
                x = e.button.x, y = e.button.y;
                const bool click = dragged <= 14;
                pressedAt = -1;
                if (click) feed.again = true;   // (heeded only after pairing failed)
                std::lock_guard hold(feed.lock);
                if (const int i = !click || !feed.pointer ? -1 : within(lever(0), x, y) ? 0 : within(lever(1), x, y) ? 1 : -1; i >= 0) {
                    bool &on = i ? feed.gaze : feed.across;
                    on = !on;
                    feed.orders.push_back(std::string("pointer ") + (i ? "gaze " : "across ") + (on ? "1" : "0"));
                    feed.hurry = true;
                    break;
                }
                if (click && within(updater, x, y)) {
                    say("grid: updates to " + feed.newest);
                    update.start([event = feed.event] { SDL_Event e{}; e.type = event; SDL_PushEvent(&e); });
                    break;
                }
                if (click && within(closer, x, y)) {
                    if (session::closeAll()) say("grid: closes all panels"), feed.open.clear(); else say("grid: can't close the panels");
                    break;
                }
                if (click && (within(tab(false), x, y) || within(tab(true), x, y))) {
                    away = within(tab(true), x, y);
                    scroll = 0;
                    break;
                }
                if (const int i = click ? at(x, y) : -1; i >= 0) {
                    const Listed one = cards()[size_t(i)];
                    if (away || within(button(i), x, y)) { hidden.set(one.app, !away); break; }
                    if (within(second(i, one), x, y)) {
                        feed.orders.push_back("menus " + one.id + (one.menus ? " 0" : " 1"));
                        for (Listed &other : feed.windows) if (other.app == one.app && other.menus >= 0) other.menus = !one.menus;
                        feed.hurry = true;
                        break;
                    }
                    launch(self, one);
                    feed.open.insert(one.id);
                }
                break;
            }
            default: break;
            }
        }
        SDL_GetWindowSize(window, &w, &h);
        measure();

        for (auto &[key, k] : kept) k.used = false;
        SDL_SetRenderDrawColor(r, kBack.r, kBack.g, kBack.b, 255);
        SDL_RenderClear(r);
        {
            std::lock_guard hold(feed.lock);
            for (auto &[name, s] : feed.fresh) {
                SDL_Texture *&t = pictures[name];
                SDL_DestroyTexture(t);
                t = SDL_CreateTextureFromSurface(r, s);
                SDL_DestroySurface(s);
            }
            feed.fresh.clear();
            std::set<std::string> there;
            for (const Listed &one : feed.windows) there.insert(one.id), there.insert("icon:" + one.app);
            const bool few = pictures.size() < 600;   // (the Mac sends an icon once, so it's kept for when its app is back)
            for (const std::string &app : hidden.apps) there.insert("icon:" + app);
            for (auto it = pictures.begin(); it != pictures.end();)
                if (there.count(it->first) || (few && it->first.rfind("icon:", 0) == 0)) ++it; else { SDL_DestroyTexture(it->second); it = pictures.erase(it); }

            const std::vector<Listed> shown = cards();
            const int count = int(shown.size()), lines = (count + columns - 1) / columns;
            const float all = float(lines) * row - kGap + kSide, seen = float(h) - kTop;
            scroll = std::max(0.0f, std::min(scroll, all - seen));
            const int over = dragged <= 14 || pressedAt < 0 ? at(x, y) : -1;
            for (int i = 0; i < count; ++i) {
                const Listed &one = shown[size_t(i)];
                const float left = kSide + float(i % columns) * (card + kGap), top = kTop + float(i / columns) * row - scroll, tall = row - kGap;
                if (top > float(h) || top + tall < kTop - 10) continue;
                if (i == over) box({left - 3, top - 3, card + 6, tall + 6}, kAccent, 16);
                box({left, top, card, tall}, i == over ? kLit : kCard);
                const SDL_FRect in{left + kPad, top + kPad, card - 2 * kPad, well};
                box(in, kWell, 7);
                const auto icon = pictures.find("icon:" + one.app), picture = pictures.find(one.id);
                const bool drawn = picture != pictures.end() && picture->second;
                if (drawn) place(picture->second, in, 2);
                else if (icon != pictures.end() && icon->second) place(icon->second, in, 1);
                // What a click would do that isn't plain from the picture.
                const bool was = feed.open.count(one.id) > 0;
                if (const std::string says = was ? "Open in the headset" : one.minimized ? "In the Dock" : one.elsewhere ? "On another desktop" : ""; !says.empty()) {
                    int tw = 0, th = 0;
                    TTF_GetStringSize(font(17, true), says.c_str(), 0, &tw, &th);
                    const SDL_FRect pill{in.x + in.w - float(tw) - 32, in.y + 8, float(tw) + 24, float(th) + 8};
                    box(pill, was ? kGreen : kPill, 13);
                    write(says, 17, true, kWhite, pill.x + 12, pill.y + 4, float(tw) + 10);
                }
                if (i == over) {
                    const SDL_FRect at = button(i);
                    box(at, away || within(at, x, y) ? kAccent : kPill, 14);
                    write(away ? "Show app" : "Hide app", 17, true, kWhite, at.x + 14, at.y + 8, at.w);
                    if (const SDL_FRect it = second(i, one); it.w > 0) {
                        box(it, within(it, x, y) ? kAccent : kPill, 14);
                        write(menusSay(one), 17, true, kWhite, it.x + 14, it.y + 8, it.w);
                    }
                }
                const float foot = in.y + in.h + 14;
                float words = in.x + 4;
                if (icon != pictures.end() && icon->second) {
                    place(icon->second, {in.x + 2, foot, kIcon, kIcon}, 1);
                    words += kIcon + 10;
                }
                const float most = left + card - kPad - 4 - words;
                const bool named = !one.title.empty() && one.title != one.app;
                write(one.app, 22, true, kWhite, words, foot + (named ? -6.0f : 8.0f), most);
                if (named) write(one.title, 18, false, kGrey, words, foot + 23, most);
            }
            if (all > seen) {
                const float part = seen - 24, thumb = std::max(40.0f, part * seen / all);
                box({float(w) - 14, kTop + 4 + (part - thumb) * scroll / (all - seen), 6, thumb}, kPill, 3);
            }
            SDL_SetRenderDrawColor(r, kBack.r, kBack.g, kBack.b, 255);
            const SDL_FRect head{0, 0, float(w), kTop - 8};
            SDL_RenderFillRect(r, &head);
            const float title = kSide + write("MacFrames", 32, true, kWhite, kSide, 24, 400) + 16;
            const bool some = !feed.windows.empty();
            const size_t panels = feed.open.size();
            const std::string line = some ? !feed.trouble.empty() ? feed.trouble : !feed.note.empty() ? feed.note : away ? "Apps you don't want to see here" : std::to_string(count) + " open" + (panels ? " · " + std::to_string(panels) + (panels == 1 ? " panel" : " panels") : "") : "";
            const bool tabs = some || (!hidden.apps.empty() && feed.code.empty());
            const bool levers = tabs && feed.pointer && lever(0).x > title + 90;
            const bool renews = stale() || update.state != Update::Idle;
            const std::string renew = update.state == Update::Running ? "Updating… " + std::to_string(update.percent) + "%" : update.state == Update::Done ? "Updated" : "Update";
            const float updates = renews ? wide(renew, 18) + 32 : 0;
            const float room = (levers ? lever(0).x - 16 : tabs ? tab(false).x - 16 : float(w) - kSide) - title - (renews ? updates + 10 : 0), broad = wide(kClose, 18) + 32;
            const bool closes = some && !away && panels && room > broad;
            const float said = write(line, 20, false, kGrey, title, 36, closes ? room - broad - 14 : room);
            closer = closes ? SDL_FRect{title + (said > 0 ? said + 14 : 0), 30, broad, 38} : SDL_FRect{};
            if (closes) {
                box(closer, within(closer, x, y) ? kAccent : kPill, 14);
                write(kClose, 18, true, kWhite, closer.x + 16, closer.y + 7, closer.w);
            }
            updater = renews ? SDL_FRect{closes ? closer.x + closer.w + 10 : title + (said > 0 ? said + 14 : 0), 30, updates, 38} : SDL_FRect{};
            if (renews) {
                box(updater, update.state == Update::Failed || within(updater, x, y) ? kLit : kAccent, 14);
                write(renew, 18, true, kWhite, updater.x + 16, updater.y + 7, updater.w);
            }
            if (levers) for (int i = 0; i < 2; ++i) {
                const SDL_FRect at = lever(i);
                const bool on = i ? feed.gaze : feed.across;
                if (within(at, x, y)) box(at, kCard);
                box({at.x + 10, at.y + 12, 34, 20}, on ? kAccent : kPill, 10);
                box({at.x + (on ? 26.0f : 12.0f), at.y + 14, 16, 16}, kWhite, 8);
                write(kSwitches[i], 18, true, on ? kWhite : kGrey, at.x + 52, at.y + 11, at.w);
            }
            // What came of the update, or what it's about.
            if (renews && update.state != Update::Running && (update.state == Update::Failed || within(updater, x, y))) {
                const bool failed = update.state == Update::Failed;
                const std::string first = failed ? "Couldn't update: " + update.why() : "MacFrames " + feed.newest + " is out. You have " VERSION ".", second = failed ? "The one-line install at github.com/J5892/MacFrames works too." : "Panels that are open stay open.";
                const float broad = std::min(std::max(wide(first, 18), wide(second, 18)) + 36, float(w) - 2 * kSide), left = std::min(updater.x, float(w) - kSide - broad);
                box({left - 1, updater.y + 47, broad + 2, 78}, kAccent, 12);
                box({left, updater.y + 48, broad, 76}, kCard, 12);
                write(first, 18, false, kWhite, left + 18, updater.y + 59, broad - 36);
                write(second, 18, false, kWhite, left + 18, updater.y + 85, broad - 36);
            }
            // What the switch that's pointed at does.
            if (levers) for (int i = 0; i < 2; ++i) if (const SDL_FRect at = lever(i); within(at, x, y)) {
                const float broad = std::max(wide(kNotes[i][0], 18), wide(kNotes[i][1], 18)) + 36, left = std::min(at.x, float(w) - kSide - broad);
                box({left - 1, at.y + 51, broad + 2, 78}, kAccent, 12);
                box({left, at.y + 52, broad, 76}, kCard, 12);
                for (int k = 0; k < 2; ++k) write(kNotes[i][k], 18, false, kWhite, left + 18, at.y + 63 + float(k) * 26, broad);
            }
            if (tabs) for (const bool second : {false, true}) {
                const SDL_FRect at = tab(second);
                if (second == away || within(at, x, y)) box(at, second == away ? kPill : kCard);
                write(second ? "Hidden" : "Windows", 20, true, second == away ? kWhite : kGrey, at.x + 18, at.y + 9, at.w);
            }
            const std::string empty = count ? "" : away ? "No app is hidden. Point at a window and choose “Hide app”" : some ? "Every app with a window open is hidden" : feed.trouble;
            if (!some && !feed.code.empty()) {
                int tw = 0, th = 0;
                TTF_GetStringSize(font(120, true), feed.code.c_str(), 0, &tw, &th);
                write(feed.code, 120, true, kWhite, (float(w) - float(tw)) / 2, float(h) / 2 - 10, float(w));
            }
            if (!empty.empty()) {
                int tw = 0, th = 0;
                TTF_GetStringSize(font(26), empty.c_str(), 0, &tw, &th);
                write(empty, 26, false, kGrey, std::max(kSide, (float(w) - float(tw)) / 2), float(h) / 2 - 60, float(w) - 2 * kSide);
            }
        }
        if (update.state == Update::Done && open) {
            std::vector<std::string> again;
            for (const auto &[name, value] : options.given) again.push_back("--" + name), again.push_back(value);
            if (Update::reopen(again)) { SDL_Delay(1500); open = false; } else update.state = Update::Idle;
        }
        for (auto it = kept.begin(); it != kept.end();) if (it->second.used) ++it; else { SDL_DestroyTexture(it->second.texture); it = kept.erase(it); }
        if (!options.shot.empty() && now() - began > options.seconds) save(SDL_RenderReadPixels(r, nullptr)), open = false;
        SDL_RenderPresent(r);
    }
    return 0;
}
