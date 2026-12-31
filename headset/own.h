// This headset's own pairing with the Mac: a key made here, a code to show each other they're the ones
// meant, and finding the Mac on the network. All of it is in ~/.config/macframes.
#pragma once

#include <ifaddrs.h>
#include <net/if.h>
#include <openssl/pem.h>
#include <openssl/rand.h>
#include <openssl/rsa.h>
#include <openssl/sha.h>
#include <sys/stat.h>

#include "link.h"

inline std::string base64(const std::string &bytes) {
    std::string out(4 * ((bytes.size() + 2) / 3) + 1, 0);
    out.resize(size_t(EVP_EncodeBlock(reinterpret_cast<unsigned char *>(out.data()), reinterpret_cast<const unsigned char *>(bytes.data()), int(bytes.size()))));
    return out;
}
inline std::string unbase64(const std::string &text) {
    if (text.empty() || text.size() % 4) return "";
    std::string out(text.size() / 4 * 3, 0);
    const int n = EVP_DecodeBlock(reinterpret_cast<unsigned char *>(out.data()), reinterpret_cast<const unsigned char *>(text.data()), int(text.size()));
    if (n < 0) return "";
    out.resize(size_t(n) - (text[text.size() - 1] == '=') - (text[text.size() - 2] == '='));
    return out;
}
inline std::string sha256(const std::string &bytes) {
    unsigned char digest[SHA256_DIGEST_LENGTH];
    SHA256(reinterpret_cast<const unsigned char *>(bytes.data()), bytes.size(), digest);
    return {reinterpret_cast<char *>(digest), sizeof digest};
}
inline std::string randomBytes(int n) {
    std::string out(size_t(n), 0);
    if (RAND_bytes(reinterpret_cast<unsigned char *>(out.data()), n) != 1) throw Trouble("no random numbers", true);
    return out;
}

// This headset's certificate (DER), made with its key if there's none yet.
inline std::string certificate(const std::string &folder) {
    const std::string cert = folder + "/client.pem", key = folder + "/key.pem";
    std::error_code none;
    if (!std::filesystem::exists(cert, none) || !std::filesystem::exists(key, none)) {
        std::filesystem::create_directories(folder, none);
        chmod(folder.c_str(), 0700);
        const mode_t before = umask(077);
        EVP_PKEY *pair = EVP_RSA_gen(2048);
        X509 *x = X509_new();
        X509_set_version(x, 2);
        const std::string serial = randomBytes(8);
        uint64_t number;
        std::memcpy(&number, serial.data(), 8);
        ASN1_INTEGER_set_uint64(X509_get_serialNumber(x), number >> 1);
        X509_gmtime_adj(X509_getm_notBefore(x), -86400);
        X509_gmtime_adj(X509_getm_notAfter(x), 86400L * 7300);
        X509_set_pubkey(x, pair);
        X509_NAME *name = X509_NAME_new();   // (made apart: OpenSSL 4 doesn't let the certificate's own be changed)
        X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_ASC, reinterpret_cast<const unsigned char *>("MacFrames headset"), -1, -1, 0);
        X509_set_subject_name(x, name);
        X509_set_issuer_name(x, name);
        X509_NAME_free(name);
        bool ok = pair && X509_sign(x, pair, EVP_sha256());
        if (FILE *f = ok ? fopen((key + ".new").c_str(), "w") : nullptr) { ok = PEM_write_PrivateKey(f, pair, nullptr, nullptr, 0, nullptr, nullptr); ok = !fclose(f) && ok; } else ok = false;
        if (FILE *f = ok ? fopen((cert + ".new").c_str(), "w") : nullptr) { ok = PEM_write_X509(f, x); ok = !fclose(f) && ok; } else ok = false;
        ok = ok && !rename((key + ".new").c_str(), key.c_str()) && !rename((cert + ".new").c_str(), cert.c_str());
        X509_free(x);
        EVP_PKEY_free(pair);
        umask(before);
        if (!ok) throw Trouble("This headset can't save a key in " + folder, true);
    }
    FILE *f = fopen(cert.c_str(), "r");
    X509 *x = f ? PEM_read_X509(f, nullptr, nullptr, nullptr) : nullptr;
    if (f) fclose(f);
    if (!x) throw Trouble("This headset's key in " + folder + " can't be read", true);
    const std::string der = derOf(x);
    X509_free(x);
    return der;
}

// Which computers here listen on the port: asks every address of the networks this headset is on.
inline std::vector<std::string> scan(const std::string &port) {
    std::vector<in_addr_t> addresses;
    ifaddrs *all = nullptr;
    getifaddrs(&all);
    for (ifaddrs *i = all; i; i = i->ifa_next) {
        if (!i->ifa_addr || i->ifa_addr->sa_family != AF_INET || !i->ifa_netmask || !(i->ifa_flags & IFF_RUNNING) || i->ifa_flags & IFF_LOOPBACK) continue;
        const in_addr_t me = ntohl(reinterpret_cast<sockaddr_in *>(i->ifa_addr)->sin_addr.s_addr);
        // (of a network bigger than usual, the 256 addresses around this one)
        const in_addr_t mask = ntohl(reinterpret_cast<sockaddr_in *>(i->ifa_netmask)->sin_addr.s_addr) | 0xffffff00;
        for (in_addr_t a = (me & mask) + 1; a < (me | ~mask); ++a) if (a != me) addresses.push_back(a);
    }
    freeifaddrs(all);
    std::vector<std::string> found;
    for (size_t from = 0; from < addresses.size(); from += 128) {
        std::vector<pollfd> tries;
        std::vector<in_addr_t> whose;
        for (size_t i = from; i < std::min(from + 128, addresses.size()); ++i) {
            const int fd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
            if (fd < 0) break;
            sockaddr_in to{};
            to.sin_family = AF_INET;
            to.sin_port = htons(uint16_t(std::atoi(port.c_str())));
            to.sin_addr.s_addr = htonl(addresses[i]);
            (void)::connect(fd, reinterpret_cast<sockaddr *>(&to), sizeof to);
            tries.push_back({fd, POLLOUT, 0});
            whose.push_back(addresses[i]);
        }
        for (const auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(900); std::chrono::steady_clock::now() < end;) {
            if (poll(tries.data(), nfds_t(tries.size()), 100) <= 0) continue;
            for (size_t i = 0; i < tries.size(); ++i) {
                if (tries[i].fd < 0 || !tries[i].revents) continue;
                int error = 1;
                socklen_t size = sizeof error;
                getsockopt(tries[i].fd, SOL_SOCKET, SO_ERROR, &error, &size);
                if (!error) {
                    char text[INET_ADDRSTRLEN];
                    const in_addr a{htonl(whose[i])};
                    found.push_back(inet_ntop(AF_INET, &a, text, sizeof text));
                }
                close(tries[i].fd);
                tries[i].fd = -1;
            }
        }
        for (auto &t : tries) if (t.fd >= 0) close(t.fd);
    }
    return found;
}

// A connection to the paired Mac, wherever it is now: its address can change, its key doesn't.
inline std::unique_ptr<Link> reach(Mac &mac) {
    static double looked = -1e9;
    try { return std::make_unique<Link>(mac); } catch (const Astray &) {
        const double t = std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
        if (!mac.own || mac.fixed || t - looked < 20) throw;
        looked = t;
        for (const std::string &host : scan(mac.port)) {
            Mac there = mac;
            there.host = host;
            try {
                auto link = std::make_unique<Link>(there);
                (mac = there).save();
                return link;
            } catch (const Trouble &) {}
        }
        throw;
    }
}

// The headset's half of the pairing; the Mac's, and why it's done like this, is Proof in Sources/Own.swift.
inline std::string commitment(const char *role, int round, uint32_t code, const std::string &nonce, const std::string &both) {
    std::string all = std::string("macframes pairing 1 ") + role;
    all += char(round);
    all += char(code >> (19 - round) & 1);
    return sha256(all + nonce + both);
}
