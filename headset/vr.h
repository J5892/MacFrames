// Where this window's panel is in the room, and where the eyes look: from SteamVR, for the Mac, which moves
// its pointer by it (Sources/Pointer.swift). Only while one of the two is switched on. SteamVR's library is
// loaded when it's first needed, so the app runs without it.
#pragma once

#include <atomic>
#include <chrono>
#include <cmath>
#include <dlfcn.h>
#include <filesystem>
#include <fstream>
#include <functional>
#include <string>
#include <thread>

#include "openvr.h"
#include "session.h"

namespace vr {
inline void *library = nullptr;
template <class F> F of(const char *name) { return library ? reinterpret_cast<F>(dlsym(library, name)) : nullptr; }
}
// The few functions openvr.h needs from that library.
extern "C" {
inline uint32_t VR_CALLTYPE mfInit(vr::EVRInitError *e, vr::EVRApplicationType t, const char *s) { auto f = vr::of<uint32_t (*)(vr::EVRInitError *, vr::EVRApplicationType, const char *)>("VR_InitInternal2"); if (!f) { *e = vr::VRInitError_Init_InstallationNotFound; return 0; } return f(e, t, s); }
inline void *VR_CALLTYPE mfInterface(const char *v, vr::EVRInitError *e) { auto f = vr::of<void *(*)(const char *, vr::EVRInitError *)>("VR_GetGenericInterface"); return f ? f(v, e) : nullptr; }
}

class Room {
public:
    std::atomic<bool> panels{false}, gaze{false};   // what the Mac wants
    std::atomic<int> width{0}, height{0};           // the window's picture, within its 16:9 panel
    const std::string token;                        // the window's title for a moment: SteamVR has no other way to tell whose panel is whose
    enum Naming { Named, Wanted, Set, Found };
    std::atomic<int> naming{Named};                 // (the main thread does what's Wanted, and takes it back when it's Found)

    explicit Room(std::function<void(const std::string &)> send) : token("MacFrames panel " + std::to_string(getpid()) + "-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count() % 1000000)), send(std::move(send)), thread([this] { run(); }) {}
    ~Room() { stopping = true; thread.join(); }

private:
    const std::function<void(const std::string &)> send;
    std::atomic<bool> stopping{false};
    vr::IVRSystem *system = nullptr;
    vr::IVROverlay *overlay = nullptr;
    vr::IVRInput *input = nullptr;
    vr::VROverlayHandle_t mine = vr::k_ulOverlayHandleInvalid;
    vr::VRActionHandle_t look = vr::k_ulInvalidActionHandle;
    vr::VRActionSetHandle_t actions = vr::k_ulInvalidActionSetHandle;
    int eyes = -1;                                  // the lock of the one process that sends the gaze
    struct V { double x = 0, y = 0, z = 0; };
    static V of(const vr::HmdMatrix34_t &m) { return {m.m[0][3], m.m[1][3], m.m[2][3]}; }
    static V sub(V a, V b) { return {a.x - b.x, a.y - b.y, a.z - b.z}; }
    static V add(V a, V b, double k) { return {a.x + b.x * k, a.y + b.y * k, a.z + b.z * k}; }
    static double far(V a, V b) { const V d = sub(a, b); return std::sqrt(d.x * d.x + d.y * d.y + d.z * d.z); }
    static bool sane(V a) { return std::isfinite(a.x) && std::isfinite(a.y) && std::isfinite(a.z) && far(a, {}) < 100; }
    static double time() { return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count(); }
    std::thread thread;                             // (last: it uses all the others)

    void rest(int ms) { for (int i = 0; i < ms && !stopping; i += 10) std::this_thread::sleep_for(std::chrono::milliseconds(std::min(10, ms - i))); }

    static std::string cache() { return session::env("XDG_CACHE_HOME").empty() ? session::env("HOME") + "/.cache" : session::env("XDG_CACHE_HOME"); }

    bool begin() {
        if (!vr::library) {
            const std::string home = session::env("VR_OVERRIDE").empty() ? "/opt/steamvr" : session::env("VR_OVERRIDE");
            // SteamVR's library looks for a file in ~/.config that says where SteamVR is. A Flatpak doesn't see that one,
            // so it gets one of its own, with places for a log and settings that are this app's as well.
            if (!session::env("FLATPAK_ID").empty()) {
                const std::string own = cache() + "/openvr";
                std::error_code none;
                std::filesystem::create_directories(own, none);
                { std::ofstream(own + "/paths." + std::to_string(getpid())) << R"({"config":[")" << own << R"("],"external_drivers":null,"jsonid":"vrpathreg","log":[")" << own << R"("],"runtime":[")" << home << R"("],"version":1})"; }
                std::filesystem::rename(own + "/paths." + std::to_string(getpid()), own + "/openvrpaths.vrpath", none);
                setenv("VR_PATHREG_OVERRIDE", (own + "/openvrpaths.vrpath").c_str(), 1);
            }
            vr::library = dlopen((home + "/bin/linuxarm64/libopenvr_api.so").c_str(), RTLD_NOW | RTLD_LOCAL);
            if (!vr::library) { say(std::string("room: no SteamVR here: ") + dlerror()); return false; }
        }
        vr::EVRInitError e = vr::VRInitError_None;
        mfInit(&e, vr::VRApplication_Background, "");   // (one that never starts SteamVR, and never comes to the front)
        if (e == vr::VRInitError_None) {
            system = static_cast<vr::IVRSystem *>(mfInterface(vr::IVRSystem_Version, &e));
            overlay = static_cast<vr::IVROverlay *>(mfInterface(vr::IVROverlay_Version, &e));
            input = static_cast<vr::IVRInput *>(mfInterface(vr::IVRInput_Version, &e));
        }
        if (e != vr::VRInitError_None || !system || !overlay || !input) { say("room: SteamVR didn't take this app (" + std::to_string(int(e)) + ")"); end(); return false; }
        say("room: connected to SteamVR");
        return true;
    }

    void end() {
        if (eyes >= 0) close(eyes), eyes = -1, send("gaze off");
        if (const auto f = vr::of<void (*)()>("VR_ShutdownInternal"); f && system) f();
        system = nullptr, overlay = nullptr, input = nullptr;
        mine = vr::k_ulOverlayHandleInvalid, look = vr::k_ulInvalidActionHandle;
    }

    // SteamVR says beforehand that it's about to quit, and ends those that stay.
    bool quits() {
        vr::VREvent_t e;
        while (system->PollNextEvent(&e, sizeof e)) if (e.eventType == vr::VREvent_Quit) { system->AcknowledgeQuit_Exiting(); return true; }
        return false;
    }

    // gamescope names a panel after its window, and numbers its key.
    void find() {
        if (naming == Named) { naming = Wanted; return; }
        if (naming != Set) return;
        const std::string display = session::env("GAMESCOPE_WAYLAND_DISPLAY"), base = "gamescope." + (display.empty() ? "gamescope-0" : std::filesystem::path(display).filename().string()) + ".window.";
        for (int n = 0; n < 30000 && !stopping; ++n) {
            vr::VROverlayHandle_t h = vr::k_ulOverlayHandleInvalid;
            if (overlay->FindOverlay((base + std::to_string(n)).c_str(), &h) != vr::VROverlayError_None) continue;
            char name[vr::k_unVROverlayMaxNameLength] = "";
            overlay->GetOverlayName(h, name, sizeof name);
            if (token == name) { mine = h; naming = Found; say("room: this panel is " + std::to_string(n)); return; }
        }
    }

    V head() {
        vr::TrackedDevicePose_t pose[1];
        system->GetDeviceToAbsoluteTrackingPose(vr::TrackingUniverseStanding, 0, pose, 1);
        return pose[0].bPoseIsValid ? of(pose[0].mDeviceToAbsoluteTracking) : V{NAN, NAN, NAN};
    }

    struct Place { bool seen = false; V corner, right, up, head; };
    Place told;
    double toldAt = -1e9;

    void place() {
        Place now;
        vr::HmdVector2_t size{};
        const int w = width, h = height;
        if (w > 0 && h > 0 && overlay->IsOverlayVisible(mine) && overlay->GetOverlayMouseScale(mine, &size) == vr::VROverlayError_None && size.v[0] > 0 && size.v[1] > 0) {
            vr::HmdMatrix34_t a{}, b{}, c{};
            const auto at = [&](float x, float y, vr::HmdMatrix34_t &m) { return overlay->GetTransformForOverlayCoordinates(mine, vr::TrackingUniverseStanding, {x, y}, &m) == vr::VROverlayError_None; };
            if (at(0, 0, a) && at(size.v[0], 0, b) && at(0, size.v[1], c)) {
                // The panel, then the part of it that the window's picture has: in the middle, as big as fits.
                const V corner = of(a), right = sub(of(b), corner), up = sub(of(c), corner);
                const double shape = double(w) / h, whole = double(size.v[0]) / size.v[1], x = std::min(1.0, shape / whole), y = std::min(1.0, whole / shape);
                now.corner = add(add(corner, right, (1 - x) / 2), up, (1 - y) / 2);
                now.right = add({}, right, x), now.up = add({}, up, y), now.head = head();
                now.seen = sane(now.corner) && sane(now.right) && sane(now.up) && sane(now.head) && far(now.right, {}) > 0.01 && far(now.up, {}) > 0.01;
            }
        }
        const double t = time();
        const bool other = now.seen != told.seen || (now.seen && (far(now.corner, told.corner) > 0.004 || far(now.right, told.right) > 0.004 || far(now.up, told.up) > 0.004 || far(now.head, told.head) > 0.05));
        if (!other && t - toldAt < 2) return;   // (said again now and then: the Mac may have started over)
        told = now, toldAt = t;
        char line[256];
        if (!now.seen) std::snprintf(line, sizeof line, "place off");
        else std::snprintf(line, sizeof line, "place %.4f %.4f %.4f %.4f %.4f %.4f %.4f %.4f %.4f %.3f %.3f %.3f", now.corner.x, now.corner.y, now.corner.z,
                           now.right.x, now.right.y, now.right.z, now.up.x, now.up.y, now.up.z, now.head.x, now.head.y, now.head.z);
        send(line);
    }

    // SteamVR wants the action it gives the gaze through described in files.
    bool ready() {
        if (look != vr::k_ulInvalidActionHandle) return true;
        const std::string folder = cache() + "/macframes-actions";
        std::error_code none;
        std::filesystem::create_directories(folder, none);
        { std::ofstream(folder + "/actions.json.new") << R"({"default_bindings":[{"controller_type":"frame_hmd","binding_url":"frame_hmd.json"}],"action_sets":[{"name":"/actions/macframes","usage":"leftright"}],"actions":[{"name":"/actions/macframes/in/look","type":"eyetracking","requirement":"optional"}],"localization":[{"language_tag":"en_US","/actions/macframes":"MacFrames","/actions/macframes/in/look":"Where you look"}]})"; }
        { std::ofstream(folder + "/frame_hmd.json.new") << R"({"controller_type":"frame_hmd","name":"MacFrames","description":"The panel you look at","bindings":{"/actions/macframes":{"eyetracking":[{"path":"/user/head/eyetracking","output":"/actions/macframes/in/look"}]}}})"; }
        for (const char *f : {"/actions.json", "/frame_hmd.json"}) std::filesystem::rename(folder + f + ".new", folder + f, none);
        if (input->SetActionManifestPath((folder + "/actions.json").c_str()) != vr::VRInputError_None || input->GetActionSetHandle("/actions/macframes", &actions) != vr::VRInputError_None ||
            input->GetActionHandle("/actions/macframes/in/look", &look) != vr::VRInputError_None) { look = vr::k_ulInvalidActionHandle; return false; }
        return true;
    }

    void looks() {
        if (eyes < 0) {
            eyes = open((session::folder() + "/gaze").c_str(), O_RDWR | O_CREAT | O_CLOEXEC, 0600);
            if (eyes >= 0 && flock(eyes, LOCK_EX | LOCK_NB) != 0) close(eyes), eyes = -1;
            if (eyes < 0) return;                   // (another panel's process does it)
        }
        if (!ready()) return;
        vr::VRActiveActionSet_t set{};
        set.ulActionSet = actions;                  // (at the usual priority: a higher one could take the eyes from a game)
        vr::VREyeTrackingData_t d{};
        if (input->UpdateActionState(&set, sizeof set, 1) != vr::VRInputError_None || input->GetEyeTrackingDataRelativeToNow(look, vr::TrackingUniverseStanding, 0, &d, sizeof d) != vr::VRInputError_None) return;
        if (!d.bActive || !d.bValid || system->GetTrackedDeviceActivityLevel(0) != vr::k_EDeviceActivityLevel_UserInteraction) return;
        const V from{d.vGazeOrigin.v[0], d.vGazeOrigin.v[1], d.vGazeOrigin.v[2]}, to = sub({d.vGazeTarget.v[0], d.vGazeTarget.v[1], d.vGazeTarget.v[2]}, from);
        const double n = far(to, {});
        if (!sane(from) || !sane(to) || n < 1e-6) return;
        char line[128];
        std::snprintf(line, sizeof line, "gaze %.3f %.3f %.3f %.4f %.4f %.4f", from.x, from.y, from.z, to.x / n, to.y / n, to.z / n);
        send(line);
    }

    void run() {
        for (double placed = 0, sought = 0; !stopping;) {
            if (!panels && !gaze) {
                if (system) send("place off"), end(), told = {}, toldAt = -1e9;
                rest(200);
                continue;
            }
            if (!system && !begin()) { rest(5000); continue; }
            if (quits()) { end(); told = {}; rest(5000); continue; }
            const double t = time();
            if (mine == vr::k_ulOverlayHandleInvalid) { if (t - sought > 0.3) sought = t, find(); }
            else if (t - placed >= 0.1) placed = t, place();
            if (gaze && mine != vr::k_ulOverlayHandleInvalid) looks();
            else if (eyes >= 0) close(eyes), eyes = -1, send("gaze off");
            rest(33);
        }
        end();
    }
};
