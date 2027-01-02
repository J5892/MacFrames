// MacFrames in the headset: each window of the Mac is a window here, so SteamVR gives it its own panel.
//   macframes                the grid to pick from (what SteamVR's "Launch a program" opens)
//   macframes --window ID    one window
//   macframes --list         the list as JSON
// Each window is a process of its own. The Mac side is MacFrames; see ../README.md.
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#include <SDL3/SDL.h>
#include <SDL3_ttf/SDL_ttf.h>
#include <jansson.h>
#include <signal.h>
#include <sys/eventfd.h>
#include <sys/wait.h>

extern "C" {
#include <libavcodec/avcodec.h>
}

#include <atomic>
#include <chrono>
#include <deque>
#include <map>
#include <mutex>
#include <set>
#include <thread>

#include "decoder.h"
#include "keys.h"
#include "own.h"
#include "session.h"
static void say(const std::string &text);
#include "vr.h"

using Clock = std::chrono::steady_clock;
static double now() { return std::chrono::duration<double>(Clock::now().time_since_epoch()).count(); }
static void say(const std::string &text) { std::printf("%s\n", text.c_str()); std::fflush(stdout); }

static struct { Mac mac; std::string window, title, shot; bool list = false, software = false; int fps = 60, bitrate = 30000; double seconds = 0; std::map<std::string, std::string> given; } options;

static std::string text(json_t *object, const char *key) {
    const char *s = json_string_value(json_object_get(object, key));
    return s ? s : "";
}

static json_t *parsed(const Packet &p) {
    json_t *j = json_loadb(reinterpret_cast<const char *>(p.data.data()), p.data.size(), 0, nullptr);
    if (!json_is_object(j)) { json_decref(j); throw Trouble("Your Mac sent something this app doesn't understand"); }
    return j;
}

// ---- One window's stream, on a thread of its own ----

struct Picture {
    std::shared_ptr<Buffers> buffers;   // from the hardware decoder: which of them, and
    int index = -1;
    uint64_t stream = 0;                // which stream's (each new size starts one)
    std::shared_ptr<AVFrame> frame;     // or from the software one
    int width = 0, height = 0;
};

class Stream {
public:
    std::atomic<bool> software{options.software};
    std::atomic<int> received{0};

    Stream(std::string window, Uint32 event) : window(std::move(window)), event(event), wake(eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC)), thread([this] { run(); ended = true; }) {}

    // Says goodbye to the Mac, if that's quick. On a broken or slow connection the thread can be in the middle
    // of a call that takes 10 seconds or more (finding the Mac, connecting), so it isn't waited for: it ends
    // with the process, and this object has to stay until then.
    void leave() {
        stopping = true;
        poke();
        for (const double end = now() + 0.5; !ended && now() < end;) SDL_Delay(5);
        if (!ended) say("stream: closed without a goodbye, the Mac doesn't answer");
        thread.detach();
    }

    void command(const std::string &c) {
        std::lock_guard hold(lock);
        if (!live) return;
        // A pointer that moves faster than the network takes it only needs its last place.
        if (c.rfind("move ", 0) == 0 && !commands.empty() && commands.back().rfind("move ", 0) == 0) commands.back() = c;
        else commands.push_back(c);
        poke();
    }

    // The newest picture if there's one that hasn't been taken. It stays the taker's until done().
    bool take(Picture &picture) {
        std::lock_guard hold(lock);
        if (!fresh) return false;
        picture = std::move(newest);
        newest = {};
        fresh = false;
        // (said here, not when it was decoded: until now the pointer's place was in the old picture)
        if (const std::pair size{picture.width, picture.height}; size != told) {
            told = size;
            commands.push_back("size " + std::to_string(size.first) + " " + std::to_string(size.second));
            poke();
        }
        return true;
    }
    void done(const Picture &picture) {
        if (picture.index < 0) return;
        std::lock_guard hold(lock);
        returned.push_back({picture.stream, picture.index});
        poke();
    }
    // The hardware decoder's pictures can't be drawn here: start over with the other one.
    void giveUpHardware() { software = true; restart = true; poke(); }

    std::string status() { std::lock_guard hold(lock); return message; }
    std::string app() { std::lock_guard hold(lock); return name; }
    bool isLive() { std::lock_guard hold(lock); return live; }
    std::atomic<bool> closed{false};    // the window is gone, for good
    std::atomic<bool> dismissed{false}; // the Mac wants its panels closed
    std::atomic<bool> across{false}, gaze{false};   // whether the Mac's pointer goes from panel to panel, and where the eyes go

private:
    const std::string window;
    const Uint32 event;
    const int wake;
    std::mutex lock;
    std::deque<std::string> commands;
    std::vector<std::pair<uint64_t, int>> returned;
    Picture newest;
    bool fresh = false, live = false;
    std::pair<int, int> told{0, 0};     // the size the Mac counts the pointer's place from
    std::string message = "Connecting to your Mac…", name;
    std::atomic<bool> stopping{false}, restart{false}, ended{false};
    uint64_t stream = 0;
    std::pair<int, int> refused{0, 0};  // a size the hardware decoder gave no picture of (a tiny one, say)
    std::thread thread;                 // (last: it uses all the others)

    void poke() { const uint64_t one = 1; (void)!write(wake, &one, sizeof one); }
    void tell() { SDL_Event e{}; e.type = event; SDL_PushEvent(&e); }

    void run() {
        while (!stopping) {
            double wait = 0;
            try { play(); }
            catch (const Trouble &t) {
                say(std::string("stream: ") + t.what());
                std::lock_guard hold(lock);
                message = t.what();
                closed = closed || message == "The selected window has closed" || message == "The selected window is closed";
                if (closed) message = "This window was closed on your Mac";
                live = false;
                wait = closed || t.last ? 1e9 : 2;
            }
            commandsGone();
            tell();
            for (const double end = now() + wait; !stopping && now() < end;) {
                pollfd p{wake, POLLIN, 0};
                poll(&p, 1, 500);
                drain();
            }
        }
    }

    void commandsGone() { std::lock_guard hold(lock); commands.clear(); live = false; told = {0, 0}; }
    void drain() { uint64_t n; while (::read(wake, &n, sizeof n) > 0) {} }

    void play() {
        const auto reached = reach(options.mac);
        Link &link = *reached;
        restart = false;
        json_t *ask = json_pack("{s:i, s:s, s:i, s:i, s:i, s:i, s:b, s:i}", "version", 1, "window", window.c_str(), "width", 1920, "height", 1080,
                                "fps", options.fps, "bitrate", options.bitrate, "follow_window", 1, "pointer", 1);
        char *body = json_dumps(ask, JSON_COMPACT);
        json_decref(ask);
        link.send('J', body);
        free(body);

        std::unique_ptr<Decoder> hardware;
        std::unique_ptr<AVCodecContext, void (*)(AVCodecContext *)> codec(nullptr, [](AVCodecContext *c) { avcodec_free_context(&c); });
        std::deque<Packet> waiting;
        int width = 0, height = 0, fed = 0;
        double heard = now(), quiet = 0;
        while (!stopping && !restart) {
            pollfd p[3] = {{link.fd, short((waiting.size() < 4 ? POLLIN : 0) | (link.wantsWrite() ? POLLOUT : 0)), 0},
                           {wake, POLLIN, 0}, {hardware ? hardware->fd : -1, short(POLLIN | POLLPRI | (waiting.empty() ? 0 : POLLOUT)), 0}};
            // (the decoder says POLLERR until it has its first picture, so poll would return at once)
            if (hardware && !hardware->buffers) p[2].events = POLLPRI;
            const int ready = poll(p, 3, link.pending() && waiting.size() < 4 ? 0 : 50);
            if (ready > 0 && p[2].revents & POLLERR && !(p[0].revents | p[1].revents)) SDL_DelayNS(500'000);
            drain();
            std::deque<std::string> out;
            std::vector<std::pair<uint64_t, int>> back;
            { std::lock_guard hold(lock); out.swap(commands); back.swap(returned); }
            for (const auto &c : out) link.send('C', c);
            link.flush();
            if (hardware) for (const auto &[from, index] : back) if (from == stream) hardware->requeue(index);

            for (Packet packet; waiting.size() < 4 && link.read(packet);) { waiting.push_back(std::move(packet)); heard = now(); }
            if (now() - heard > 15) throw Trouble(kSlow);

            while (!waiting.empty()) {
                Packet &packet = waiting.front();
                if (packet.type == 'J') {
                    json_t *j = parsed(packet);
                    const std::string error = text(j, "error");
                    // What the Mac's pointer goes by, on or off (see vr.h). It says so only to an app that asked.
                    if (json_t *wanted = json_object_get(j, "pointer"); json_is_object(wanted)) {
                        across = json_is_true(json_object_get(wanted, "across")), gaze = json_is_true(json_object_get(wanted, "gaze"));
                        json_decref(j);
                        waiting.pop_front();
                        continue;
                    }
                    if (error.empty()) {
                        width = int(json_integer_value(json_object_get(j, "width")));
                        height = int(json_integer_value(json_object_get(j, "height")));
                        std::lock_guard hold(lock);
                        name = text(json_object_get(j, "window"), "app");
                    }
                    const bool hevc = text(j, "codec") == "hevc", close = json_is_true(json_object_get(j, "close"));
                    json_decref(j);
                    if (!error.empty()) { dismissed = close; throw Trouble(error); }
                    if (!hevc || width < 64 || height < 64 || width > 8192 || height > 8192) throw Trouble("Your Mac sent something this app doesn't understand");
                    // A new size is a new stream, with a decoder of its own.
                    { std::lock_guard hold(lock); if (newest.index >= 0) newest = {}, fresh = false; returned.clear(); ++stream; }
                    hardware.reset();
                    codec.reset();
                    fed = 0, quiet = 0;
                    bool soft = software || refused == std::pair{width, height};
                    if (!soft) {
                        hardware = std::make_unique<Decoder>();
                        if (!hardware->open()) { hardware.reset(); soft = true; }
                    }
                    if (soft) {
                        codec.reset(avcodec_alloc_context3(avcodec_find_decoder_by_name("hevc")));
                        codec->flags |= AV_CODEC_FLAG_LOW_DELAY;
                        codec->thread_type = FF_THREAD_SLICE;
                        if (avcodec_open2(codec.get(), nullptr, nullptr) < 0) throw Trouble("This headset can't decode the picture", true);
                    }
                    say("stream: " + std::to_string(width) + "x" + std::to_string(height) + (soft ? ", software decoder" : ", hardware decoder"));
                } else {
                    if (!hardware && !codec) throw Trouble("Your Mac sent something this app doesn't understand");
                    if (hardware && !hardware->feed(packet.data)) break;
                    if (codec) decode(codec.get(), packet.data);
                    ++received;
                    if (!fed++) quiet = now();
                }
                waiting.pop_front();
            }
            if (hardware) {
                hardware->events();
                for (int i; (i = hardware->decoded()) >= 0;) {
                    quiet = 0;
                    // (the decoder rounds sizes up to 8 pixels; the Mac says the right one)
                    Picture made{hardware->buffers, i, stream, nullptr, std::min(width, int(hardware->buffers->width)),
                                 std::min(height, int(hardware->buffers->height))};
                    std::lock_guard hold(lock);
                    if (newest.index >= 0) hardware->requeue(newest.index);  // (nobody took it: this one is newer)
                    shown(std::move(made));
                }
                // The other apps' videos can leave the decoder no room, and it may only say so by silence.
                if (hardware->failed || (quiet > 0 && now() - quiet > 3)) {
                    say("stream: the hardware decoder gives no picture");
                    refused = {width, height};
                    return;
                }
            }
        }
        if (stopping) { try { link.send('C', "blur"); link.send('C', "quit"); } catch (const Trouble &) {} }
        std::lock_guard hold(lock);
        if (newest.index >= 0) newest = {}, fresh = false;
    }

    void decode(AVCodecContext *codec, std::vector<uint8_t> &unit) {
        const int size = int(unit.size());
        unit.resize(unit.size() + AV_INPUT_BUFFER_PADDING_SIZE);
        AVPacket *packet = av_packet_alloc();
        packet->data = unit.data(), packet->size = size;
        avcodec_send_packet(codec, packet);
        av_packet_free(&packet);
        for (;;) {
            std::shared_ptr<AVFrame> frame(av_frame_alloc(), [](AVFrame *f) { av_frame_free(&f); });
            if (avcodec_receive_frame(codec, frame.get()) < 0) return;
            if (frame->format != AV_PIX_FMT_YUV420P && frame->format != AV_PIX_FMT_YUVJ420P) throw Trouble("This headset can't decode the picture", true);
            Picture made{nullptr, -1, stream, frame, frame->width, frame->height};
            std::lock_guard hold(lock);
            shown(std::move(made));
        }
    }

    void shown(Picture &&picture) {   // (with the lock held)
        newest = std::move(picture);
        if (!live) commands.push_back("attention focused");
        live = true;
        message.clear();
        if (!fresh) tell();
        fresh = true;
    }
};

// ---- Drawing it ----

static const char *kVertex = R"(
attribute vec2 at; uniform vec4 box; uniform vec2 part; varying vec2 uv;
void main() { uv = at * part; gl_Position = vec4(box.xy + at * box.zw, 0.0, 1.0); })";
static const char *kHardware = R"(
#extension GL_OES_EGL_image_external : require
precision highp float; uniform samplerExternalOES a; varying vec2 uv;
void main() { gl_FragColor = vec4(texture2D(a, uv).rgb, 1.0); })";
static const char *kSoftware = R"(
precision highp float; uniform sampler2D a, b, c; varying vec2 uv;
void main() {
    float y = (texture2D(a, uv).r - 16.0 / 255.0) * 255.0 / 219.0;
    float u = (texture2D(b, uv).r - 128.0 / 255.0) * 255.0 / 224.0, v = (texture2D(c, uv).r - 128.0 / 255.0) * 255.0 / 224.0;
    gl_FragColor = vec4(y + 1.5748 * v, y - 0.1873 * u - 0.4681 * v, y + 1.8556 * u, 1.0);
})";
static const char *kPlain = R"(
precision highp float; uniform sampler2D a; varying vec2 uv;
void main() { gl_FragColor = texture2D(a, uv); })";

static TTF_Font *font(float size, bool bold = false) {
    static std::map<std::pair<float, bool>, TTF_Font *> kept;
    TTF_Font *&f = kept[{size, bold}];
    if (!f) {
        const std::string style = bold ? "Bold" : "Regular";
        // (a Flatpak has the headset's own fonts in /run/host/fonts, and DejaVu in another place)
        const std::string dejaVu = "DejaVuSans" + std::string(bold ? "-Bold" : "") + ".ttf";
        for (const std::string &path : {"/usr/share/fonts/noto/NotoSans-" + style + ".ttf", "/run/host/fonts/noto/NotoSans-" + style + ".ttf", "/usr/share/fonts/TTF/" + dejaVu, "/usr/share/fonts/dejavu/" + dejaVu})
            if (!f) f = TTF_OpenFont(path.c_str(), size);
        // The rest of the world's writing, for windows' titles.
        for (const char *more : {"/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc", "/run/host/fonts/noto-cjk/NotoSansCJK-Regular.ttc"})
            if (f) if (TTF_Font *other = TTF_OpenFont(more, size)) TTF_AddFallbackFont(f, other);
        if (!f) throw Trouble(std::string("no font: ") + SDL_GetError(), true);
    }
    return f;
}

class Drawing {
public:
    Drawing() {
        for (auto [program, fragment] : {std::pair{&hardware, kHardware}, {&software, kSoftware}, {&plain, kPlain}}) *program = link(fragment);
        makeImage = reinterpret_cast<PFNEGLCREATEIMAGEKHRPROC>(eglGetProcAddress("eglCreateImageKHR"));
        dropImage = reinterpret_cast<PFNEGLDESTROYIMAGEKHRPROC>(eglGetProcAddress("eglDestroyImageKHR"));
        fill = reinterpret_cast<PFNGLEGLIMAGETARGETTEXTURE2DOESPROC>(eglGetProcAddress("glEGLImageTargetTexture2DOES"));
        const float corners[] = {0, 0, 1, 0, 0, 1, 1, 1};
        GLuint buffer;
        glGenBuffers(1, &buffer);
        glBindBuffer(GL_ARRAY_BUFFER, buffer);
        glBufferData(GL_ARRAY_BUFFER, sizeof corners, corners, GL_STATIC_DRAW);
        glEnableVertexAttribArray(0);
        glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, nullptr);
        glGenTextures(3, planes);
        glGenTextures(1, &words);
    }

    // False when the hardware decoder's buffers can't be drawn on this system.
    bool draw(const Picture &p) {
        if (p.frame) { drawSoftware(p); return true; }
        if (p.stream != stream) {
            forget();
            for (int fd : p.buffers->fds) {
                const GLuint t = import(*p.buffers, fd);
                if (!t) return false;
                textures.push_back(t);
            }
            stream = p.stream;
        }
        use(hardware, GL_TEXTURE_EXTERNAL_OES, textures.at(size_t(p.index)));
        quad(hardware, -1, 1, 2, -2, float(p.width) / float(p.buffers->codedWidth), float(p.height) / float(p.buffers->codedHeight));
        return true;
    }

    // A line in the middle, over what's there or, with nothing there, on grey.
    void note(const std::string &line, int width, int height) {
        if (line.empty()) return;
        SDL_Surface *s = TTF_RenderText_Blended_Wrapped(font(30), line.c_str(), 0, {255, 255, 255, 255}, std::max(200, width - 120));
        if (!s) return;
        SDL_Surface *panel = SDL_CreateSurface(s->w + 56, s->h + 36, SDL_PIXELFORMAT_RGBA32);
        SDL_FillSurfaceRect(panel, nullptr, SDL_MapSurfaceRGBA(panel, 30, 32, 38, 255));
        const SDL_Rect at{28, 18, s->w, s->h};
        SDL_BlitSurface(s, nullptr, panel, &at);
        use(plain, GL_TEXTURE_2D, words);
        smooth();
        glPixelStorei(GL_UNPACK_ALIGNMENT, 4);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, panel->w, panel->h, 0, GL_RGBA, GL_UNSIGNED_BYTE, panel->pixels);
        const float w = 2.0f * float(panel->w) / float(width), h = 2.0f * float(panel->h) / float(height);
        quad(plain, -w / 2, h / 2, w, -h, 1, 1);
        SDL_DestroySurface(panel);
        SDL_DestroySurface(s);
    }

private:
    GLuint hardware, software, plain, planes[3], words;
    std::vector<GLuint> textures;
    uint64_t stream = 0;
    PFNEGLCREATEIMAGEKHRPROC makeImage;
    PFNEGLDESTROYIMAGEKHRPROC dropImage;
    PFNGLEGLIMAGETARGETTEXTURE2DOESPROC fill;

    static GLuint link(const char *fragment) {
        const GLuint p = glCreateProgram();
        for (auto [type, source] : {std::pair{GL_VERTEX_SHADER, kVertex}, {GL_FRAGMENT_SHADER, fragment}}) {
            const GLuint s = glCreateShader(GLenum(type));
            glShaderSource(s, 1, &source, nullptr);
            glCompileShader(s);
            glAttachShader(p, s);
        }
        glBindAttribLocation(p, 0, "at");
        glLinkProgram(p);
        GLint ok = 0;
        glGetProgramiv(p, GL_LINK_STATUS, &ok);
        if (!ok) { char log[1000] = ""; glGetProgramInfoLog(p, sizeof log, nullptr, log); say(std::string("shader: ") + log); }
        return p;
    }

    static void smooth() {
        for (auto [name, value] : {std::pair{GL_TEXTURE_MIN_FILTER, GL_LINEAR}, {GL_TEXTURE_MAG_FILTER, GL_LINEAR}, {GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE}, {GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE}})
            glTexParameteri(GL_TEXTURE_2D, GLenum(name), value);
    }

    static void use(GLuint program, GLenum target, GLuint texture) {
        glUseProgram(program);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(target, texture);
        glUniform1i(glGetUniformLocation(program, "a"), 0);
    }

    static void quad(GLuint program, float x, float y, float w, float h, float u, float v) {
        glUniform4f(glGetUniformLocation(program, "box"), x, y, w, h);
        glUniform2f(glGetUniformLocation(program, "part"), u, v);
        glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    }

    void forget() {
        if (!textures.empty()) glDeleteTextures(GLsizei(textures.size()), textures.data());
        textures.clear();
    }

    GLuint import(const Buffers &b, int fd) {
        if (!makeImage || !fill) return 0;
        const EGLint low = EGLint(DRM_FORMAT_MOD_LINEAR & 0xffffffff), high = EGLint(DRM_FORMAT_MOD_LINEAR >> 32);
        const EGLint a[] = {EGL_WIDTH, EGLint(b.codedWidth), EGL_HEIGHT, EGLint(b.codedHeight), EGL_LINUX_DRM_FOURCC_EXT, DRM_FORMAT_NV12,
            EGL_DMA_BUF_PLANE0_FD_EXT, fd, EGL_DMA_BUF_PLANE0_OFFSET_EXT, EGLint(b.offset[0]), EGL_DMA_BUF_PLANE0_PITCH_EXT, EGLint(b.stride[0]),
            EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, low, EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT, high,
            EGL_DMA_BUF_PLANE1_FD_EXT, fd, EGL_DMA_BUF_PLANE1_OFFSET_EXT, EGLint(b.offset[1]), EGL_DMA_BUF_PLANE1_PITCH_EXT, EGLint(b.stride[1]),
            EGL_DMA_BUF_PLANE1_MODIFIER_LO_EXT, low, EGL_DMA_BUF_PLANE1_MODIFIER_HI_EXT, high,
            EGL_YUV_COLOR_SPACE_HINT_EXT, EGL_ITU_REC709_EXT, EGL_SAMPLE_RANGE_HINT_EXT, EGL_YUV_NARROW_RANGE_EXT, EGL_NONE};
        EGLDisplay display = eglGetCurrentDisplay();
        EGLImageKHR image = makeImage(display, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, nullptr, a);
        if (image == EGL_NO_IMAGE_KHR) { say("drawing: EGL can't take a decoded picture"); return 0; }
        GLuint t;
        glGenTextures(1, &t);
        glBindTexture(GL_TEXTURE_EXTERNAL_OES, t);
        glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        while (glGetError() != GL_NO_ERROR) {}
        fill(GL_TEXTURE_EXTERNAL_OES, image);
        dropImage(display, image);  // (the texture keeps it)
        return glGetError() == GL_NO_ERROR ? t : 0;
    }

    void drawSoftware(const Picture &p) {
        glUseProgram(software);
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
        std::vector<uint8_t> tight;
        for (int i = 0; i < 3; ++i) {
            const int w = i ? (p.width + 1) / 2 : p.width, h = i ? (p.height + 1) / 2 : p.height;
            tight.resize(size_t(w) * size_t(h));
            for (int y = 0; y < h; ++y) std::memcpy(&tight[size_t(y) * size_t(w)], p.frame->data[i] + y * p.frame->linesize[i], size_t(w));
            glActiveTexture(GLenum(GL_TEXTURE0 + i));
            glBindTexture(GL_TEXTURE_2D, planes[i]);
            smooth();
            glTexImage2D(GL_TEXTURE_2D, 0, GL_LUMINANCE, w, h, 0, GL_LUMINANCE, GL_UNSIGNED_BYTE, tight.data());
            glUniform1i(glGetUniformLocation(software, i == 0 ? "a" : i == 1 ? "b" : "c"), i);
        }
        quad(software, -1, 1, 2, -2, 1, 1);
    }
};

// ---- One window ----

static void setIcon(SDL_Window *window) {
    SDL_Surface *s = SDL_CreateSurface(64, 64, SDL_PIXELFORMAT_RGBA32);
    auto box = [&](int x, int y, int w, int h, Uint8 r, Uint8 g, Uint8 b) { const SDL_Rect at{x, y, w, h}; SDL_FillSurfaceRect(s, &at, SDL_MapSurfaceRGBA(s, r, g, b, 255)); };
    SDL_FillSurfaceRect(s, nullptr, 0);
    box(6, 8, 38, 30, 90, 110, 140); box(9, 15, 32, 20, 190, 205, 225);
    box(18, 22, 42, 34, 45, 125, 245); box(21, 30, 36, 23, 240, 245, 255);
    SDL_SetWindowIcon(window, s);
    SDL_DestroySurface(s);
}

static void save(SDL_Surface *s) {   // (for the tests)
    if (s) SDL_SaveBMP(s, options.shot.c_str());
    SDL_DestroySurface(s);
}

static struct Typed { std::vector<std::string> commands; std::map<unsigned, Key> held; } typed;
static Uint32 typedEvent;

// Keys straight from X: SDL's own table takes them for a real keyboard's, which SteamVR's isn't.
static bool onX(void *, XEvent *e) {
    if (e->type != KeyPress && e->type != KeyRelease) return true;
    const unsigned k = e->xkey.keycode;
    auto add = [](int code, bool down) { typed.commands.push_back("key " + std::to_string(code) + (down ? " 1" : " 0")); };
    if (e->type == KeyPress) {
        if (typed.held.count(k)) return true;   // (the Mac repeats held keys itself)
        const Key key = macKey(e->xkey.display, k, e->xkey.state);
        typed.held[k] = key;
        if (key.shift) add(KEY_LEFTSHIFT, true);
        add(key.code, true);
    } else if (auto it = typed.held.find(k); it != typed.held.end()) {
        add(it->second.code, false);
        if (it->second.shift) add(KEY_LEFTSHIFT, false);
        typed.held.erase(it);
    }
    SDL_Event wake{};
    wake.type = typedEvent;
    SDL_PushEvent(&wake);
    return true;
}

static int show() {
    typedEvent = SDL_RegisterEvents(2);
    const Uint32 pictureEvent = typedEvent + 1;
    SDL_SetHint(SDL_HINT_VIDEO_FORCE_EGL, "1");
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_ES);
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, 2);
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, 0);
    SDL_GL_SetAttribute(SDL_GL_ALPHA_SIZE, 0);
    int width = 960, height = 600;
    std::string title = options.title.empty() ? "Mac window" : options.title;
    SDL_Window *window = SDL_CreateWindow(title.c_str(), width, height, SDL_WINDOW_OPENGL);
    SDL_GLContext gl = window ? SDL_GL_CreateContext(window) : nullptr;
    if (!gl) throw Trouble(std::string("no window: ") + SDL_GetError(), true);
    SDL_GL_SetSwapInterval(0);
    setIcon(window);
    SDL_SetX11EventHook(onX, nullptr);
    Drawing screen;
    Stream &stream = *new Stream(options.window, pictureEvent);   // (it runs until the process ends: see leave)
    Room room([&](const std::string &c) { stream.command(c); });
    Picture current;
    std::set<int> buttons;
    float x = 0, y = 0;
    bool moved = false, dirty = true, again = false, open = true;
    int drawn = 0;
    double report = now(), began = now(), closing = 0;
    std::string noted;

    // SteamVR's panels are 16:9, and gamescope puts a laser that's on what's left of one, beside this window
    // or above and below it, on the window's edge. That isn't meant for the window, so it's left out; the
    // edge's own line of pixels is the price. A drag goes on out there, as it does with a mouse.
    auto beside = [&](float x, float y) {
        int w, h;
        SDL_GetWindowSize(window, &w, &h);
        if (!buttons.empty()) return false;
        if (w * 9 < h * 16 - 16) return x <= 0 || x >= float(w - 1);
        if (w * 9 > h * 16 + 16) return y <= 0 || y >= float(h - 1);
        return false;
    };
    auto place = [&] {
        moved = false;
        int w, h;
        SDL_GetWindowSize(window, &w, &h);
        if (!current.width) return;
        char c[64];
        std::snprintf(c, sizeof c, "move %.1f %.1f", double(x) * current.width / w, double(y) * current.height / h);
        stream.command(c);
    };
    auto button = [&](int which, bool down) {
        static const std::map<int, int> codes{{SDL_BUTTON_LEFT, BTN_LEFT}, {SDL_BUTTON_RIGHT, BTN_RIGHT}, {SDL_BUTTON_MIDDLE, BTN_MIDDLE}, {SDL_BUTTON_X1, BTN_SIDE}, {SDL_BUTTON_X2, BTN_EXTRA}};
        const auto code = codes.find(which);
        // (a laser's click can come as a touch and as a mouse's: once is enough)
        if (code == codes.end() || down == (buttons.count(which) > 0)) return;
        if (down) buttons.insert(which); else buttons.erase(which);
        place();
        stream.command("button " + std::to_string(code->second) + (down ? " 1" : " 0"));
    };

    while (open) {
        SDL_Event e;
        for (bool some = SDL_WaitEventTimeout(&e, 200); some; some = SDL_PollEvent(&e)) {
            switch (e.type) {
            case SDL_EVENT_QUIT: case SDL_EVENT_WINDOW_CLOSE_REQUESTED: open = false; break;
            case SDL_EVENT_MOUSE_MOTION: if (!beside(e.motion.x, e.motion.y)) x = e.motion.x, y = e.motion.y, moved = true; break;
            case SDL_EVENT_MOUSE_BUTTON_DOWN: case SDL_EVENT_MOUSE_BUTTON_UP: if (!beside(e.button.x, e.button.y)) x = e.button.x, y = e.button.y, button(e.button.button, e.button.down); break;
            case SDL_EVENT_MOUSE_WHEEL: {
                if (beside(e.wheel.mouse_x, e.wheel.mouse_y)) break;
                x = e.wheel.mouse_x, y = e.wheel.mouse_y;
                place();
                static const bool leftIsPositive = SDL_GetVersion() < SDL_VERSIONNUM(3, 4, 6);   // (a mistake it had on X)
                char c[64];
                std::snprintf(c, sizeof c, "scroll %.4f %.4f", leftIsPositive ? -double(e.wheel.x) : double(e.wheel.x), -double(e.wheel.y));
                stream.command(c);
                break;
            }
            case SDL_EVENT_WINDOW_FOCUS_LOST: typed = {}; buttons.clear(); stream.command("blur"); break;
            case SDL_EVENT_WINDOW_EXPOSED: case SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED: dirty = true; break;
            case SDL_EVENT_WINDOW_MINIMIZED: stream.command("attention hidden"); break;
            case SDL_EVENT_WINDOW_RESTORED: stream.command("attention focused"); break;
            default: break;
            }
            for (const auto &c : typed.commands) stream.command(c);
            typed.commands.clear();
        }
        if (moved) place();

        // The place in the room is only needed while the Mac's pointer goes by it, and only if it's there to say it to.
        const bool live = stream.isLive();
        room.width = current.width, room.height = current.height;
        room.panels = live && (stream.across || stream.gaze), room.gaze = live && stream.gaze;
        if (room.naming == Room::Wanted) SDL_SetWindowTitle(window, room.token.c_str()), room.naming = Room::Set;
        else if (room.naming == Room::Found) SDL_SetWindowTitle(window, title.c_str()), room.naming = Room::Named;

        Picture next;
        if (stream.take(next)) {
            stream.done(current);   // (the GPU has finished with it: see glFinish)
            current = std::move(next);
            dirty = true, again = false;
            int w, h;
            SDL_GetWindowSize(window, &w, &h);
            if (w != current.width || h != current.height) {
                SDL_SetWindowSize(window, current.width, current.height);
                // All of it on the screen: past its edge the laser can't go, and gamescope puts a window right only once.
                if (SDL_Rect screen; SDL_GetDisplayBounds(SDL_GetDisplayForWindow(window), &screen))
                    SDL_SetWindowPosition(window, screen.x + std::max(0, (screen.w - current.width) / 2), screen.y + std::max(0, (screen.h - current.height) / 2));
                SDL_SyncWindow(window);
                again = true;
            }
            if (options.title.empty() && !stream.app().empty() && title != stream.app()) SDL_SetWindowTitle(window, (title = stream.app()).c_str());
        }
        if (const std::string s = stream.status(); s != noted) noted = s, dirty = true;
        if (dirty) {
            dirty = again;
            again = false;
            SDL_GetWindowSizeInPixels(window, &width, &height);
            glViewport(0, 0, width, height);
            glClearColor(0.10f, 0.11f, 0.13f, 1);
            glClear(GL_COLOR_BUFFER_BIT);
            if (current.width && !screen.draw(current)) { current = {}; stream.giveUpHardware(); continue; }
            screen.note(noted, width, height);
            glFinish();
            if (!options.shot.empty() && options.seconds > 0 && now() - began > options.seconds) {
                SDL_Surface *s = SDL_CreateSurface(width, height, SDL_PIXELFORMAT_RGBA32);
                glReadPixels(0, 0, width, height, GL_RGBA, GL_UNSIGNED_BYTE, s->pixels);
                SDL_FlipSurface(s, SDL_FLIP_VERTICAL);
                save(s);
                open = false;
            }
            SDL_GL_SwapWindow(window);
            ++drawn;
        }
        if (options.seconds > 0 && !options.shot.empty() && now() - began > options.seconds) dirty = true;
        if (stream.dismissed || session::toClose()) say("closed with the others"), open = false;
        if (stream.closed) { if (!closing) closing = now(); else if (now() - closing > 2.5) open = false; }
        if (const double t = now() - report; t >= 10) {
            if (stream.isLive()) { char line[100]; std::snprintf(line, sizeof line, "stream: %.1f pictures a second in, %.1f drawn", stream.received.exchange(0) / t, drawn / t); say(line); }
            report = now(), drawn = 0;
        }
    }
    SDL_HideWindow(window);   // (the panel goes at once)
    SDL_SyncWindow(window);
    stream.leave();
    return 0;
}

#include "update.h"
#include "grid.h"

// SteamVR's window compositor, gamescope, gives every window a 16:9 panel and fills what the window
// leaves of it with black. It can leave that clear instead, a setting for all its panels, so it's on
// only while there are windows of this app. (Its other way out, a panel in the window's own shape,
// puts the pointer in the wrong place: it reckons with a 16:9 one.)
static void clearEdges(bool on) {
    if (session::env("GAMESCOPE_WAYLAND_DISPLAY").empty()) return;
    if (session::Gamescope().set("vr_transparent_backing", on ? "1" : "0")) say(on ? "edges: clear" : "edges: black again");
    else say("gamescope didn't take vr_transparent_backing: the panels keep their black edges");
}

int main(int argc, char **argv) {
    signal(SIGPIPE, SIG_IGN);
    std::map<std::string, std::string> set;
    for (int i = 1; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "--list") { options.list = true; continue; }
        if (a == "--software") { options.software = true; continue; }
        if (a.rfind("--", 0) != 0 || i + 1 == argc) { std::fprintf(stderr, "macframes: %s?\n", a.c_str()); return 2; }
        set[a.substr(2)] = argv[++i];
    }
    for (const auto &[name, value] : set) {
        if (name == "window") options.window = value;
        else if (name == "title") options.title = value;
        else if (name == "shot") options.shot = value;
        else if (name == "seconds") options.seconds = std::atof(value.c_str());
        else options.mac.set(name, value), options.given[name] = value, options.mac.fixed |= name == "host";   // (its windows' processes need these too)
    }
    options.mac.load();
    for (const auto &[name, value] : set) options.mac.set(name, value);
    try {
        if (options.list) { std::string raw; fetch(&raw); say(raw); return 0; }
        SDL_SetHint(SDL_HINT_VIDEO_DRIVER, "x11");   // (SteamVR's windows come through gamescope's Xwayland)
        SDL_SetHint(SDL_HINT_MOUSE_FOCUS_CLICKTHROUGH, "1");
        SDL_SetHint(SDL_HINT_VIDEO_ALLOW_SCREENSAVER, "1");
        SDL_SetHint(SDL_HINT_APP_ID, "macframes");
        if (!SDL_Init(SDL_INIT_VIDEO) || !TTF_Init()) throw Trouble(std::string("no display: ") + SDL_GetError());
        session::begin(options.window);
        clearEdges(true);
        const int code = options.window.empty() ? pick(argv[0]) : show();
        if (session::alone()) clearEdges(false);
        std::fflush(nullptr);
        _exit(code);   // (OpenGL and SDL have nothing to save, and their way out can hang)
    } catch (const Trouble &t) {
        std::fprintf(stderr, "macframes: %s\n", t.what());
        return 1;
    }
}
