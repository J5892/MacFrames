// The connection to MacFrames on the Mac: KWin Window Stream's protocol
// (github.com/utrack/kwin-window-stream, MIT) over TLS, with a key the Mac was paired with, and the
// Mac known by its own key, pinned then too.
#pragma once

#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/tcp.h>
#include <openssl/evp.h>
#include <openssl/ssl.h>
#include <openssl/x509.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <stdexcept>
#include <string>
#include <vector>

struct Trouble : std::runtime_error {
    bool last;   // no use trying again
    Trouble(const std::string &what, bool last = false) : std::runtime_error(what), last(last) {}
};

// What it's like when the Wi-Fi is full: a big download on either side does that.
inline const char *kSlow = "Your Mac is slow to answer. A big download on the Wi-Fi can do that";

// Nobody there, or somebody else: the Mac may have another address now.
struct Astray : Trouble { using Trouble::Trouble; };

struct Mac {
    std::string host, port = "14502", pin;
    std::vector<std::string> keys;   // folders with client.pem and key.pem
    std::string folder;              // this app's own
    bool own = false;                // paired with this app, not by way of Frametop
    bool fixed = false;              // an address given by hand stays

    // What this app saved when it was paired (mac.conf: host=, port=, pin=, and keys= for a folder of
    // another key) or, without that, what Frametop saved when it was.
    void load() {
        namespace fs = std::filesystem;
        const std::string home = getenv("HOME") ? getenv("HOME") : "";
        if (folder.empty()) folder = home + "/.config/macframes";
        std::error_code none;
        std::ifstream conf(folder + "/mac.conf");
        for (std::string line; std::getline(conf, line);) {
            const auto eq = line.find('=');
            if (line.empty() || line[0] == '#' || eq == std::string::npos) continue;
            set(line.substr(0, eq), line.substr(eq + 1));
        }
        if (!pin.empty()) {
            own = true;
            if (keys.empty()) keys = {folder};
            return;
        }
        const fs::path saved = home + "/.local/share/frametop-stream";
        std::string there;
        for (const auto &e : fs::directory_iterator(saved / "hosts", none))
            if (e.path().extension() == ".pin") there = e.path().stem().string();
        std::vector<std::string> found;
        for (const auto &e : fs::directory_iterator(saved, none))
            if (fs::exists(e.path() / "client.pem", none) && fs::exists(e.path() / "key.pem", none)) found.push_back(e.path().string());
        if (there.empty() || found.empty()) return;
        std::ifstream(saved / "hosts" / (there + ".pin")) >> pin;
        if (pin.empty()) return;
        host = there;
        port = "14501";
        keys = found;
        std::sort(keys.begin(), keys.end());
    }

    bool paired() const { return !pin.empty(); }

    void save() const {
        const std::string file = folder + "/mac.conf";
        {
            std::ofstream out(file + ".new");
            out << "host=" << host << "\nport=" << port << "\npin=" << pin << "\n";
            if (!out.flush()) throw Trouble("This headset can't save the pairing in " + folder, true);
        }
        std::error_code failed;
        std::filesystem::rename(file + ".new", file, failed);
        if (failed) throw Trouble("This headset can't save the pairing in " + folder, true);
    }

    void set(const std::string &name, const std::string &value) {
        if (name == "host") host = value;
        else if (name == "port") port = value;
        else if (name == "pin") pin = value;
        else if (name == "keys") keys = {value};
        else if (name == "config") folder = value;
    }
};

inline std::string derOf(X509 *certificate) {
    unsigned char *der = nullptr;
    const int n = certificate ? i2d_X509(certificate, &der) : -1;
    const std::string out = n > 0 ? std::string(reinterpret_cast<char *>(der), size_t(n)) : "";
    OPENSSL_free(der);
    return out;
}

inline std::string pinOf(X509 *certificate) {
    unsigned char *der = nullptr, digest[EVP_MAX_MD_SIZE], text[EVP_MAX_MD_SIZE * 2];
    unsigned size = 0;
    const int n = certificate ? i2d_X509_PUBKEY(X509_get_X509_PUBKEY(certificate), &der) : -1;
    const bool ok = n > 0 && EVP_Digest(der, size_t(n), digest, &size, EVP_sha256(), nullptr);
    OPENSSL_free(der);
    return ok ? "sha256//" + std::string(reinterpret_cast<char *>(text), size_t(EVP_EncodeBlock(text, digest, int(size)))) : "";
}

struct Packet { char type; std::vector<uint8_t> data; };

class Link {
public:
    int fd = -1;
    bool wantsWrite() const { return written < out.size() || readNeedsWrite; }
    bool pending() const { return tls && SSL_pending(tls) > 0; }

    std::string peer, peerPin;   // the certificate the Mac showed (DER), and its key's pin

    // `stranger`: to a Mac it isn't paired with yet, to do that.
    explicit Link(const Mac &mac, bool stranger = false) {
        pin.any = stranger;
        if (stranger) { connect(mac, mac.folder); return; }
        if (mac.host.empty() || mac.pin.rfind("sha256//", 0) != 0 || mac.keys.empty())
            throw Trouble("This headset isn't paired with your Mac yet", true);
        // Each display of the Mac was paired with a key of its own; any one that it still knows will do.
        for (size_t i = 0; i < mac.keys.size(); ++i) {
            try { connect(mac, mac.keys[i]); return; }
            catch (const Refused &) { drop(); if (i + 1 == mac.keys.size()) throw Trouble("Your Mac doesn't know this headset any more. Pair it again"); }
            catch (...) { drop(); throw; }
        }
    }
    ~Link() { drop(); }
    Link(const Link &) = delete;

    void send(char type, const std::string &body) {
        if (out.size() - written > 65536) throw Trouble("The connection to your Mac is stuck");
        const uint32_t n = htonl(uint32_t(body.size()));
        out += type;
        out.append(reinterpret_cast<const char *>(&n), 4);
        out += body;
        flush();
    }

    void flush() {
        while (written < out.size()) {
            const int n = SSL_write(tls, out.data() + written, int(out.size() - written));
            if (n <= 0) {
                const int e = SSL_get_error(tls, n);
                if (e == SSL_ERROR_WANT_READ || e == SSL_ERROR_WANT_WRITE) return;
                throw Trouble("The connection to your Mac was lost");
            }
            written += size_t(n);
        }
        out.clear();
        written = 0;
    }

    // What has come in, one packet at a time; false when there is no whole one yet.
    bool read(Packet &packet) {
        for (;;) {
            if (in.size() >= 5) {
                uint32_t n;
                std::memcpy(&n, in.data() + 1, 4);
                n = ntohl(n);
                if ((in[0] != 'J' && in[0] != 'V' && in[0] != 'P') || !n || n > (in[0] == 'J' ? 1u << 20 : 4u << 20)) throw Trouble("Your Mac sent something this app doesn't understand");
                if (in.size() >= size_t(n) + 5) {
                    packet.type = char(in[0]);
                    packet.data.assign(in.begin() + 5, in.begin() + 5 + n);
                    in.erase(in.begin(), in.begin() + 5 + n);
                    return true;
                }
            }
            uint8_t bytes[32768];
            const int n = SSL_read(tls, bytes, sizeof bytes);
            readNeedsWrite = false;
            if (n <= 0) {
                const int e = SSL_get_error(tls, n);
                readNeedsWrite = e == SSL_ERROR_WANT_WRITE;
                if (e == SSL_ERROR_WANT_READ || e == SSL_ERROR_WANT_WRITE) return false;
                // (TLS 1.3 tells a client that its key was refused only after the handshake)
                throw Trouble("The connection to your Mac was lost");
            }
            in.insert(in.end(), bytes, bytes + n);
        }
    }

private:
    struct Refused {};
    SSL_CTX *context = nullptr;
    SSL *tls = nullptr;
    struct Pin { std::string want; bool any = false, wrong = false; } pin;
    std::string out;
    size_t written = 0;
    std::vector<uint8_t> in;
    bool readNeedsWrite = false;

    void drop() {
        if (tls) SSL_free(tls);
        if (context) SSL_CTX_free(context);
        if (fd >= 0) close(fd);
        tls = nullptr, context = nullptr, fd = -1;
    }

    // The Mac's certificate is its own, so no chain vouches for it: its pinned key does, and it is
    // checked before this headset's certificate goes out.
    static int check(int, X509_STORE_CTX *store) {
        if (X509_STORE_CTX_get_error_depth(store) != 0) return 1;
        auto *s = static_cast<SSL *>(X509_STORE_CTX_get_ex_data(store, SSL_get_ex_data_X509_STORE_CTX_idx()));
        auto *pin = s ? static_cast<Pin *>(SSL_get_app_data(s)) : nullptr;
        if (!pin) return 0;
        const std::string seen = pinOf(X509_STORE_CTX_get_current_cert(store));
        pin->wrong = seen.empty() || (!pin->any && seen != pin->want);
        return !pin->wrong;
    }

    void connect(const Mac &mac, const std::string &key) {
        pin.want = mac.pin;
        pin.wrong = false;
        context = SSL_CTX_new(TLS_client_method());
        SSL_CTX_set_min_proto_version(context, TLS1_2_VERSION);
        SSL_CTX_set_verify(context, SSL_VERIFY_PEER, check);
        if (SSL_CTX_use_certificate_file(context, (key + "/client.pem").c_str(), SSL_FILETYPE_PEM) != 1 ||
            SSL_CTX_use_PrivateKey_file(context, (key + "/key.pem").c_str(), SSL_FILETYPE_PEM) != 1) throw Refused{};
        addrinfo hints{}, *found = nullptr;
        hints.ai_socktype = SOCK_STREAM;
        if (getaddrinfo(mac.host.c_str(), mac.port.c_str(), &hints, &found)) throw Astray("Can't find your Mac on the network");
        for (const addrinfo *a = found; a && fd < 0; a = a->ai_next) {
            fd = socket(a->ai_family, SOCK_STREAM | SOCK_CLOEXEC, a->ai_protocol);
            if (fd < 0) continue;
            timeval limit{10, 0};
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof limit);
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof limit);
            if (::connect(fd, a->ai_addr, a->ai_addrlen) != 0) close(fd), fd = -1;
        }
        freeaddrinfo(found);
        if (fd < 0) throw Astray("Can't reach your Mac. Is it awake, with MacFrames open?");
        int one = 1;
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
        tls = SSL_new(context);
        SSL_set_fd(tls, fd);
        SSL_set_app_data(tls, &pin);
        if (const int n = SSL_connect(tls); n != 1) {
            const int e = SSL_get_error(tls, n);
            if (e == SSL_ERROR_WANT_READ || e == SSL_ERROR_WANT_WRITE) throw Trouble(kSlow);   // (out of time)
            if (pin.wrong) throw Astray("The computer at your Mac's address isn't the one this headset was paired with");
            throw Refused{};
        }
        // Looked at again here, whatever became of check().
        X509 *shown = SSL_get1_peer_certificate(tls);
        peer = derOf(shown), peerPin = pinOf(shown);
        X509_free(shown);
        if (peer.empty() || peerPin.empty() || (!pin.any && peerPin != pin.want)) throw Astray("The computer at your Mac's address isn't the one this headset was paired with");
        SSL_set_mode(tls, SSL_MODE_ENABLE_PARTIAL_WRITE | SSL_MODE_ACCEPT_MOVING_WRITE_BUFFER);
        SSL_set_options(tls, SSL_OP_NO_RENEGOTIATION);
        fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
    }
};
