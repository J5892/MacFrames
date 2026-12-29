// The Frame's hardware HEVC decoder (iris, V4L2), cut down from Frametop's stream/iris.h and
// stream/visible.h (MIT, Copyright (c) 2026 DeeJanuz; see LICENSE-frametop). Its pictures are
// plain NV12, handed out as dmabufs that OpenGL draws without a copy. (It also has Qualcomm's compressed
// layout, which Frametop uses, but SteamOS's OpenGL, zink on turnip, draws that one scrambled.)
#pragma once

#include <drm_fourcc.h>
#include <fcntl.h>
#include <linux/videodev2.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <vector>

struct Rect { int32_t left = 0, top = 0; uint32_t width = 0, height = 0; };

// The part of a decoded buffer that is the picture. From SteamOS 0.5.10 on, setting the format makes
// the crop the whole buffer (the picture rounded up to 128 x 32), so the one read before counts then.
inline Rect visible(const Rect &before, const Rect &after, uint32_t w, uint32_t h) {
    auto inside = [&](const Rect &r) {
        return r.left >= 0 && r.top >= 0 && r.width && r.height && uint64_t(r.left) + r.width <= w && uint64_t(r.top) + r.height <= h;
    };
    if (!inside(after)) return inside(before) ? before : Rect{0, 0, w, h};
    if (after.width < w || after.height < h) return after;
    const bool rounds = (before.width + 127) / 128 == (w + 127) / 128 && (before.height + 31) / 32 == (h + 31) / 32;
    return inside(before) && rounds ? before : after;
}

// The decoder's picture buffers, as whoever draws them needs them. They outlive the decoder: the
// kernel frees each once its last file descriptor and OpenGL image are gone.
struct Buffers {
    std::vector<int> fds;
    uint32_t width = 0, height = 0, codedWidth = 0, codedHeight = 0;
    uint32_t offset[2]{}, stride[2]{};
    ~Buffers() { for (int fd : fds) close(fd); }
};

struct Decoder {
    int fd = -1;
    std::shared_ptr<Buffers> buffers;   // set once the stream's size is known
    bool failed = false;
    struct Slot { void *map; size_t size; bool busy; };
    std::vector<Slot> slots;
    uint32_t planes = 1;

    static int call(int fd, unsigned long request, void *arg) {
        int r;
        do r = ioctl(fd, request, arg); while (r < 0 && errno == EINTR);
        return r;
    }

    bool open() {
        fd = ::open("/dev/video-dec0", O_RDWR | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) return problem("open");
        v4l2_format f{};
        f.type = V4L2_BUF_TYPE_VIDEO_OUTPUT_MPLANE;
        f.fmt.pix_mp.pixelformat = V4L2_PIX_FMT_HEVC;
        f.fmt.pix_mp.width = 1920, f.fmt.pix_mp.height = 1080;  // (the stream says its own)
        f.fmt.pix_mp.num_planes = 1;
        f.fmt.pix_mp.plane_fmt[0].sizeimage = 4 << 20;
        if (call(fd, VIDIOC_S_FMT, &f) < 0) return problem("S_FMT");
        v4l2_format c{};
        c.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
        if (call(fd, VIDIOC_G_FMT, &c) == 0) {
            c.fmt.pix_mp.pixelformat = V4L2_PIX_FMT_NV12;
            call(fd, VIDIOC_S_FMT, &c);
        }
        v4l2_event_subscription sub{};
        sub.type = V4L2_EVENT_SOURCE_CHANGE;
        if (call(fd, VIDIOC_SUBSCRIBE_EVENT, &sub) < 0) return problem("SUBSCRIBE_EVENT");
        v4l2_requestbuffers rb{};
        rb.type = V4L2_BUF_TYPE_VIDEO_OUTPUT_MPLANE, rb.memory = V4L2_MEMORY_MMAP, rb.count = 6;
        if (call(fd, VIDIOC_REQBUFS, &rb) < 0) return problem("REQBUFS");
        for (uint32_t i = 0; i < rb.count; ++i) {
            v4l2_plane p[VIDEO_MAX_PLANES]{};
            v4l2_buffer b{};
            b.type = V4L2_BUF_TYPE_VIDEO_OUTPUT_MPLANE, b.memory = V4L2_MEMORY_MMAP, b.index = i;
            b.m.planes = p, b.length = VIDEO_MAX_PLANES;
            if (call(fd, VIDIOC_QUERYBUF, &b) < 0) return problem("QUERYBUF");
            void *map = mmap(nullptr, p[0].length, PROT_READ | PROT_WRITE, MAP_SHARED, fd, p[0].m.mem_offset);
            if (map == MAP_FAILED) return problem("mmap");
            slots.push_back({map, p[0].length, false});
        }
        int type = V4L2_BUF_TYPE_VIDEO_OUTPUT_MPLANE;
        return call(fd, VIDIOC_STREAMON, &type) == 0 || problem("STREAMON");
    }

    // Takes one access unit; false while the decoder still has every input buffer.
    bool feed(const std::vector<uint8_t> &unit) {
        for (;;) {
            v4l2_plane p[VIDEO_MAX_PLANES]{};
            v4l2_buffer b{};
            b.type = V4L2_BUF_TYPE_VIDEO_OUTPUT_MPLANE, b.memory = V4L2_MEMORY_MMAP;
            b.m.planes = p, b.length = VIDEO_MAX_PLANES;
            if (call(fd, VIDIOC_DQBUF, &b) < 0) break;
            if (b.index < slots.size()) slots[b.index].busy = false;
        }
        auto it = std::find_if(slots.begin(), slots.end(), [](const Slot &s) { return !s.busy; });
        if (it == slots.end()) return false;
        if (unit.size() > it->size) return failed = true;
        std::memcpy(it->map, unit.data(), unit.size());
        v4l2_plane p{};
        p.bytesused = uint32_t(unit.size());
        v4l2_buffer b{};
        b.type = V4L2_BUF_TYPE_VIDEO_OUTPUT_MPLANE, b.memory = V4L2_MEMORY_MMAP;
        b.index = uint32_t(it - slots.begin());
        b.m.planes = &p, b.length = 1;
        if (call(fd, VIDIOC_QBUF, &b) < 0) problem("QBUF"); else it->busy = true;
        return true;
    }

    // True when the picture buffers have just been made.
    bool events() {
        bool changed = false;
        v4l2_event e{};
        while (call(fd, VIDIOC_DQEVENT, &e) == 0) changed |= e.type == V4L2_EVENT_SOURCE_CHANGE;
        if (!changed) return false;
        if (buffers) { failed = true; return false; }  // (each new size comes with a new decoder)
        return setUp();
    }

    Rect crop() const {
        for (uint32_t type : {V4L2_BUF_TYPE_VIDEO_CAPTURE, V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE}) {
            v4l2_selection s{};
            s.type = type, s.target = V4L2_SEL_TGT_COMPOSE;
            if (call(fd, VIDIOC_G_SELECTION, &s) == 0) return {s.r.left, s.r.top, s.r.width, s.r.height};
        }
        return {};
    }

    bool setUp() {
        v4l2_format f{};
        f.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
        if (call(fd, VIDIOC_G_FMT, &f) < 0) return problem("G_FMT");
        const Rect before = crop();
        f.fmt.pix_mp.pixelformat = V4L2_PIX_FMT_NV12;
        if (call(fd, VIDIOC_S_FMT, &f) < 0 || call(fd, VIDIOC_G_FMT, &f) < 0) return problem("S_FMT picture");
        const auto &pm = f.fmt.pix_mp;
        if (pm.pixelformat != V4L2_PIX_FMT_NV12) return problem("picture format");
        planes = pm.num_planes;
        const Rect seen = visible(before, crop(), pm.width, pm.height);
        auto made = std::make_shared<Buffers>();
        made->width = seen.width, made->height = seen.height;
        made->codedWidth = pm.width, made->codedHeight = pm.height;
        const uint32_t stride = (pm.width + 127) / 128 * 128;
        made->stride[0] = made->stride[1] = planes == 1 && pm.plane_fmt[0].bytesperline ? pm.plane_fmt[0].bytesperline : stride;
        made->offset[1] = made->stride[0] * ((pm.height + 31) / 32 * 32);
        v4l2_control min{};
        min.id = V4L2_CID_MIN_BUFFERS_FOR_CAPTURE;
        v4l2_requestbuffers rb{};
        rb.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE, rb.memory = V4L2_MEMORY_MMAP;
        rb.count = uint32_t(call(fd, VIDIOC_G_CTRL, &min) == 0 ? min.value : 4) + 4;
        if (call(fd, VIDIOC_REQBUFS, &rb) < 0) return problem("REQBUFS picture");
        for (uint32_t i = 0; i < rb.count; ++i) {
            v4l2_exportbuffer e{};
            e.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE, e.index = i, e.flags = O_RDONLY | O_CLOEXEC;
            if (call(fd, VIDIOC_EXPBUF, &e) < 0) return problem("EXPBUF");
            made->fds.push_back(e.fd);
        }
        int type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
        if (call(fd, VIDIOC_STREAMON, &type) < 0) return problem("STREAMON picture");
        buffers = made;
        for (uint32_t i = 0; i < rb.count; ++i) requeue(int(i));
        return !failed;
    }

    void requeue(int i) {
        v4l2_plane p[VIDEO_MAX_PLANES]{};
        v4l2_buffer b{};
        b.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE, b.memory = V4L2_MEMORY_MMAP, b.index = uint32_t(i);
        b.m.planes = p, b.length = planes;
        if (call(fd, VIDIOC_QBUF, &b) < 0) problem("QBUF picture");
    }

    // The next picture's buffer, or -1.
    int decoded() {
        while (buffers) {
            v4l2_plane p[VIDEO_MAX_PLANES]{};
            v4l2_buffer b{};
            b.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE, b.memory = V4L2_MEMORY_MMAP;
            b.m.planes = p, b.length = planes;
            if (call(fd, VIDIOC_DQBUF, &b) < 0) return -1;
            if (p[0].bytesused && !(b.flags & V4L2_BUF_FLAG_ERROR)) return int(b.index);
            requeue(int(b.index));
        }
        return -1;
    }

    ~Decoder() {
        if (fd < 0) return;
        for (int type : {V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE, V4L2_BUF_TYPE_VIDEO_OUTPUT_MPLANE}) call(fd, VIDIOC_STREAMOFF, &type);
        for (auto &s : slots) munmap(s.map, s.size);
        close(fd);
    }

private:
    bool problem(const char *what) {
        std::fprintf(stderr, "hardware decoder: %s: %s\n", what, std::strerror(errno));
        failed = true;
        return false;
    }
};
