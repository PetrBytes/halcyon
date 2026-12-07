#include <winsock2.h>
#include <ws2tcpip.h>

#include <windows.h>

#include <iphlpapi.h>
#include <windns.h>

#include <algorithm>
#include <atomic>
#include <cstring>

#include "../core/peer.h"
#include "keystore.h"
#include "server.h"
#include "util.h"

#ifndef DNS_REQUEST_PENDING
#define DNS_REQUEST_PENDING 9506L
#endif

namespace hl {

namespace {

constexpr size_t kBackedUp = 256 * 1024;   // a Mac this far behind gets no new updates
constexpr uint64_t kLevelsInterval = 45;   // about 20 a second
constexpr uint64_t kCloseGrace = 1000;

// ---------------------------------------------------------------- local network only

std::string address_text(const sockaddr_storage& a) {
    char buffer[INET6_ADDRSTRLEN] = {};
    if (a.ss_family == AF_INET) {
        inet_ntop(AF_INET, const_cast<in_addr*>(&reinterpret_cast<const sockaddr_in*>(&a)->sin_addr), buffer,
                  sizeof buffer);
    } else if (a.ss_family == AF_INET6) {
        inet_ntop(AF_INET6, const_cast<in6_addr*>(&reinterpret_cast<const sockaddr_in6*>(&a)->sin6_addr), buffer,
                  sizeof buffer);
    }
    return buffer;
}

bool prefix_match(const uint8_t* a, const uint8_t* b, unsigned bits) {
    unsigned whole = bits / 8;
    if (std::memcmp(a, b, whole) != 0) return false;
    unsigned rest = bits % 8;
    if (rest == 0) return true;
    uint8_t mask = static_cast<uint8_t>(0xff << (8 - rest));
    return (a[whole] & mask) == (b[whole] & mask);
}

/// Is `peer` inside the subnet of the local interface that owns `local`?
bool same_subnet(int family, const uint8_t* local, const uint8_t* peer, unsigned size) {
    ULONG bytes = 16 * 1024;
    std::vector<uint8_t> buffer;
    IP_ADAPTER_ADDRESSES* list = nullptr;
    for (int attempt = 0; attempt < 3 && !list; attempt++) {
        buffer.resize(bytes);
        auto* candidate = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data());
        ULONG rc = GetAdaptersAddresses(static_cast<ULONG>(family),
                                        GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST |
                                            GAA_FLAG_SKIP_DNS_SERVER | GAA_FLAG_SKIP_FRIENDLY_NAME,
                                        nullptr, candidate, &bytes);
        if (rc == ERROR_SUCCESS) list = candidate;
        else if (rc != ERROR_BUFFER_OVERFLOW) return false;
    }
    for (auto* adapter = list; adapter; adapter = adapter->Next) {
        for (auto* unicast = adapter->FirstUnicastAddress; unicast; unicast = unicast->Next) {
            const sockaddr* sa = unicast->Address.lpSockaddr;
            if (!sa || sa->sa_family != family) continue;
            const uint8_t* address =
                family == AF_INET
                    ? reinterpret_cast<const uint8_t*>(&reinterpret_cast<const sockaddr_in*>(sa)->sin_addr)
                    : reinterpret_cast<const uint8_t*>(&reinterpret_cast<const sockaddr_in6*>(sa)->sin6_addr);
            if (std::memcmp(address, local, size) != 0) continue;
            unsigned bits = unicast->OnLinkPrefixLength;
            // A /32 (or /128) interface has nobody else on its link.
            if (bits == 0 || bits >= size * 8) return false;
            return prefix_match(local, peer, bits);
        }
    }
    return false;
}

/// The second line of defence after TTL 1: only loopback, IPv6 link-local, or an address
/// in the subnet of the interface the connection arrived on.
bool on_link(SOCKET s, const sockaddr_storage& peer) {
    sockaddr_storage local{};
    int length = sizeof local;
    if (getsockname(s, reinterpret_cast<sockaddr*>(&local), &length) != 0) return false;
    if (peer.ss_family != local.ss_family) return false;
    if (peer.ss_family == AF_INET) {
        const in_addr& p = reinterpret_cast<const sockaddr_in*>(&peer)->sin_addr;
        const in_addr& l = reinterpret_cast<const sockaddr_in*>(&local)->sin_addr;
        if ((ntohl(p.s_addr) >> 24) == 127) return true;
        return same_subnet(AF_INET, reinterpret_cast<const uint8_t*>(&l), reinterpret_cast<const uint8_t*>(&p), 4);
    }
    if (peer.ss_family == AF_INET6) {
        const in6_addr& p = reinterpret_cast<const sockaddr_in6*>(&peer)->sin6_addr;
        const in6_addr& l = reinterpret_cast<const sockaddr_in6*>(&local)->sin6_addr;
        if (IN6_IS_ADDR_LOOPBACK(&p) || IN6_IS_ADDR_LINKLOCAL(&p)) return true;
        if (IN6_IS_ADDR_V4MAPPED(&p)) return false;
        return same_subnet(AF_INET6, reinterpret_cast<const uint8_t*>(&l), reinterpret_cast<const uint8_t*>(&p),
                           16);
    }
    return false;
}

void one_hop(SOCKET s, int family) {
    DWORD one = 1;
    if (family == AF_INET) setsockopt(s, IPPROTO_IP, IP_TTL, reinterpret_cast<const char*>(&one), sizeof one);
    else setsockopt(s, IPPROTO_IPV6, IPV6_UNICAST_HOPS, reinterpret_cast<const char*>(&one), sizeof one);
}

void hard_close(SOCKET s) {
    linger now{1, 0};
    setsockopt(s, SOL_SOCKET, SO_LINGER, reinterpret_cast<const char*>(&now), sizeof now);
    closesocket(s);
}

// ---------------------------------------------------------------- mDNS advertisement

/// Announces `_halcyonlink._tcp` through the Windows DNS client. Nothing in this process
/// opens a UDP socket for it.
class Advertiser {
public:
    ~Advertiser() { stop(); }

    void start(uint16_t port, const std::string& fingerprint) {
        stop();
        std::wstring host = computer_name();
        std::wstring instance = host + L"._halcyonlink._tcp.local";
        std::wstring host_name = host + L".local";
        std::wstring id = widen(fingerprint);
        PCWSTR keys[] = {L"id", L"v"};
        PCWSTR values[] = {id.c_str(), L"1"};
        auto* r = new Registration();
        r->instance = DnsServiceConstructInstance(instance.c_str(), host_name.c_str(), nullptr, nullptr, port, 0,
                                                  0, 2, keys, values);
        r->done = CreateEventW(nullptr, TRUE, FALSE, nullptr);
        if (!r->instance || !r->done) {
            destroy(r);
            return;
        }
        r->request.Version = DNS_QUERY_REQUEST_VERSION1;
        r->request.InterfaceIndex = 0;
        r->request.pServiceInstance = r->instance;
        r->request.pRegisterCompletionCallback = &Advertiser::completed;
        r->request.pQueryContext = r;
        r->request.unicastEnabled = FALSE;
        if (DnsServiceRegister(&r->request, nullptr) != DNS_REQUEST_PENDING) {
            destroy(r);
            return;
        }
        registration_ = r;
    }

    void stop() {
        Registration* r = registration_;
        registration_ = nullptr;
        if (!r) return;
        // The register call must have finished before it can be undone.
        if (WaitForSingleObject(r->done, 2000) != WAIT_OBJECT_0) return;  // leak rather than free under a callback
        if (r->ok) {
            ResetEvent(r->done);
            if (DnsServiceDeRegister(&r->request, nullptr) == DNS_REQUEST_PENDING &&
                WaitForSingleObject(r->done, 2000) != WAIT_OBJECT_0)
                return;
        }
        destroy(r);
    }

    bool registered() const { return registration_ && registration_->ok; }

private:
    struct Registration {
        DNS_SERVICE_REGISTER_REQUEST request{};
        PDNS_SERVICE_INSTANCE instance = nullptr;
        HANDLE done = nullptr;
        std::atomic<bool> ok{false};
    };

    static VOID WINAPI completed(DWORD status, PVOID context, PDNS_SERVICE_INSTANCE instance) {
        auto* r = static_cast<Registration*>(context);
        if (instance) DnsServiceFreeInstance(instance);
        r->ok = status == ERROR_SUCCESS;
        SetEvent(r->done);
    }

    static void destroy(Registration* r) {
        if (r->instance) DnsServiceFreeInstance(r->instance);
        if (r->done) CloseHandle(r->done);
        delete r;
    }

    Registration* registration_ = nullptr;
};

struct Command {
    enum class Kind { OpenPairing, ClosePairing, SubmitCode, Revoke } kind;
    std::string text;
    Bytes key;
};

struct Conn {
    SOCKET socket = INVALID_SOCKET;
    std::string address;
    std::unique_ptr<Peer> peer;
    uint64_t stats_rev = 0, procs_rev = 0, claude_rev = 0, last_levels = 0;
    uint64_t last_stats = 0, last_procs = 0;  // when each was last sent (the Mac's `every`)
    uint64_t closing_since = 0;
    bool shut = false;  // our side is finished sending
    bool dead = false;  // the socket is gone
};

bool same_status(const LinkStatus& a, const LinkStatus& b) {
    if (a.listening != b.listening || a.port != b.port || a.advertised != b.advertised || a.pair != b.pair ||
        a.pair_closes_at != b.pair_closes_at || a.pair_mac != b.pair_mac || a.pair_note != b.pair_note ||
        a.code_tries_left != b.code_tries_left || a.sessions.size() != b.sessions.size())
        return false;
    for (size_t i = 0; i < a.sessions.size(); i++) {
        if (a.sessions[i].fingerprint != b.sessions[i].fingerprint || a.sessions[i].address != b.sessions[i].address)
            return false;
    }
    return true;
}

}  // namespace

struct Server::Impl final : PeerHost {
    using Pair = LinkStatus::Pair;

    KeyStore& keys;
    LinkSource& source;
    ServerOptions options;
    std::function<void()> on_change;

    std::thread thread;
    HANDLE wake_event = nullptr;
    HANDLE socket_event = nullptr;
    std::atomic<bool> stopping{false};

    std::mutex command_mutex;
    std::vector<Command> commands;
    mutable std::mutex status_mutex;
    LinkStatus status;

    // Everything below belongs to the network thread.
    SOCKET listen4 = INVALID_SOCKET, listen6 = INVALID_SOCKET;
    uint16_t port = 0;
    uint64_t listen_retry_at = 0;
    std::vector<std::unique_ptr<Conn>> conns;
    proto::PairingGate gate;
    proto::AbuseLimiter limiter;
    Advertiser advertiser;
    uint64_t now = 0;
    std::string name;
    proto::Subscriptions demand;
    Pair pair = Pair::Closed;
    uint64_t pair_closes_at = 0;
    std::string pair_mac, pair_note;
    int code_tries_left = 0;

    Impl(KeyStore& k, LinkSource& s) : keys(k), source(s) {}

    // ------------------------------------------------------------ PeerHost

    const crypto::PrivateKey& identity() override { return keys.identity(); }
    std::string pc_name() override { return name; }
    std::string info_message() override { return source.info_message(); }
    bool is_paired(ByteView mac_key) override { return keys.is_paired(mac_key); }

    proto::PairingGate::Answer pairing_request(Peer& peer) override { return gate.request(&peer, now); }

    void pairing_ready(Peer& peer) override {
        pair = Pair::EnterCode;
        pair_mac = peer.mac_name();
        pair_note.clear();
        code_tries_left = proto::kPairCheckAttempts;
    }

    void pairing_ended(Peer& peer, PairEnd how) override {
        gate.release(&peer);
        if (how == PairEnd::Paired) {
            bool saved = keys.add(peer.mac_key(), peer.mac_name());
            gate.close();
            pair = saved ? Pair::Done : Pair::Failed;
            pair_note = saved ? "" : "The pairing couldn't be saved on this PC.";
            return;
        }
        switch (how) {
        case PairEnd::WrongCode: pair_note = "That code was wrong. Start pairing again on the Mac."; break;
        case PairEnd::CancelledByMac: pair_note = "Pairing was cancelled on the Mac."; break;
        case PairEnd::TimedOut: pair_note = "That took too long. Start pairing again on the Mac."; break;
        case PairEnd::Disconnected: pair_note = "The Mac disconnected before pairing finished."; break;
        default: pair_note.clear(); break;
        }
        if (gate.is_open(now) && !gate.exhausted()) {
            pair = Pair::Waiting;
        } else {
            gate.close();
            pair = Pair::Failed;
            if (pair_note.empty()) pair_note = "Pairing was closed.";
        }
    }

    void session_started(Peer& peer) override {
        for (auto& c : conns) {
            if (c->peer.get() == &peer) {
                limiter.auth_ok(c->address);
            } else if (c->peer->in_session() && ct_equal(c->peer->mac_key(), peer.mac_key())) {
                // A Mac has one session, and a new one replaces it. The old one is usually a
                // connection that died without this PC hearing of it yet.
                c->peer->close();
            }
        }
        keys.touch(peer.mac_key());
    }

    void subscriptions_changed(Peer& peer) override {
        // A Mac that starts watching the mixer gets the whole state straight away.
        if (peer.subscriptions().audio) peer.audio_revision_sent = 0;
    }

    void command(Peer&, const proto::SetCommand& c) override { source.command(c); }

    // ------------------------------------------------------------ listening

    SOCKET make_listener(int family, uint16_t want_port) {
        SOCKET s = socket(family, SOCK_STREAM, IPPROTO_TCP);
        if (s == INVALID_SOCKET) return s;
        BOOL yes = TRUE;
        // Nobody else may bind this port alongside us.
        setsockopt(s, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, reinterpret_cast<const char*>(&yes), sizeof yes);
        one_hop(s, family);
        int rc;
        if (family == AF_INET) {
            sockaddr_in a{};
            a.sin_family = AF_INET;
            a.sin_port = htons(want_port);
            a.sin_addr.s_addr = htonl(options.loopback_only ? INADDR_LOOPBACK : INADDR_ANY);
            rc = bind(s, reinterpret_cast<sockaddr*>(&a), sizeof a);
        } else {
            setsockopt(s, IPPROTO_IPV6, IPV6_V6ONLY, reinterpret_cast<const char*>(&yes), sizeof yes);
            sockaddr_in6 a{};
            a.sin6_family = AF_INET6;
            a.sin6_port = htons(want_port);
            rc = bind(s, reinterpret_cast<sockaddr*>(&a), sizeof a);
        }
        if (rc != 0 || listen(s, 8) != 0 || WSAEventSelect(s, socket_event, FD_ACCEPT) != 0) {
            closesocket(s);
            return INVALID_SOCKET;
        }
        return s;
    }

    void open_listeners() {
        if (now < listen_retry_at) return;
        listen4 = make_listener(AF_INET, options.port);
        if (listen4 == INVALID_SOCKET) listen4 = make_listener(AF_INET, 0);  // the usual port is taken
        if (listen4 == INVALID_SOCKET) {
            listen_retry_at = now + 5000;
            return;
        }
        sockaddr_in bound{};
        int length = sizeof bound;
        getsockname(listen4, reinterpret_cast<sockaddr*>(&bound), &length);
        port = ntohs(bound.sin_port);
        if (!options.loopback_only) {
            listen6 = make_listener(AF_INET6, port);  // optional: IPv4 alone is enough
            advertiser.start(port, keys.fingerprint());
        }
    }

    void close_listeners() {
        advertiser.stop();
        if (listen4 != INVALID_SOCKET) closesocket(listen4);
        if (listen6 != INVALID_SOCKET) closesocket(listen6);
        listen4 = listen6 = INVALID_SOCKET;
        port = 0;
        for (auto& c : conns) {
            c->peer->close();
            c->dead = true;
        }
    }

    void accept_all(SOCKET listener, int family) {
        if (listener == INVALID_SOCKET) return;
        for (int i = 0; i < 16; i++) {
            sockaddr_storage from{};
            int length = sizeof from;
            SOCKET s = accept(listener, reinterpret_cast<sockaddr*>(&from), &length);
            if (s == INVALID_SOCKET) return;
            std::string address = address_text(from);
            // Off-link peers and anything over the limits are dropped without a reply.
            if (address.empty() || !on_link(s, from) || !limiter.admit(address, now)) {
                hard_close(s);
                continue;
            }
            BOOL yes = TRUE;
            setsockopt(s, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&yes), sizeof yes);
            setsockopt(s, SOL_SOCKET, SO_KEEPALIVE, reinterpret_cast<const char*>(&yes), sizeof yes);
            one_hop(s, family);
            if (WSAEventSelect(s, socket_event, FD_READ | FD_WRITE | FD_CLOSE) != 0) {
                limiter.closed(address);
                hard_close(s);
                continue;
            }
            auto c = std::make_unique<Conn>();
            c->socket = s;
            c->address = std::move(address);
            c->peer = std::make_unique<Peer>(*this, now);
            conns.push_back(std::move(c));
        }
    }

    // ------------------------------------------------------------ bytes in and out

    void read_all() {
        uint8_t buffer[16 * 1024];
        // Index loop: nothing in here adds connections, but callbacks reach into `conns`.
        for (size_t i = 0; i < conns.size(); i++) {
            Conn& c = *conns[i];
            if (c.dead) continue;
            for (int round = 0; round < 4; round++) {
                int n = recv(c.socket, reinterpret_cast<char*>(buffer), sizeof buffer, 0);
                if (n > 0) {
                    // Once the peer is finished, anything more is read only to be thrown away.
                    if (!c.peer->closed()) c.peer->receive(ByteView(buffer, static_cast<size_t>(n)), now);
                    continue;
                }
                if (n == 0 || WSAGetLastError() != WSAEWOULDBLOCK) {
                    c.peer->connection_lost();
                    c.dead = true;
                }
                break;
            }
        }
    }

    void write_all() {
        for (auto& holder : conns) {
            Conn& c = *holder;
            if (c.dead) continue;
            Bytes& out = c.peer->outbox();
            size_t sent = 0;
            while (sent < out.size()) {
                int chunk = static_cast<int>(std::min<size_t>(out.size() - sent, 64 * 1024));
                int n = send(c.socket, reinterpret_cast<const char*>(out.data()) + sent, chunk, 0);
                if (n > 0) {
                    sent += static_cast<size_t>(n);
                    continue;
                }
                if (WSAGetLastError() != WSAEWOULDBLOCK) {
                    c.peer->connection_lost();
                    c.dead = true;
                }
                break;
            }
            if (!c.dead && sent > 0) out.erase(out.begin(), out.begin() + static_cast<ptrdiff_t>(sent));
        }
    }

    void reap() {
        for (auto& holder : conns) {
            Conn& c = *holder;
            if (c.dead || !c.peer->closed()) continue;
            if (c.closing_since == 0) c.closing_since = now;
            // Say goodbye properly so the Mac receives the reason before the socket goes.
            if (!c.shut && c.peer->outbox().empty()) {
                shutdown(c.socket, SD_SEND);
                c.shut = true;
            }
            if (now - c.closing_since >= kCloseGrace) c.dead = true;
        }
        std::erase_if(conns, [&](std::unique_ptr<Conn>& holder) {
            Conn& c = *holder;
            if (!c.dead) return false;
            if (!c.peer->closed()) c.peer->connection_lost();
            limiter.closed(c.address);
            if (c.peer->auth_failed()) limiter.auth_failed(c.address, now);
            if (c.shut) closesocket(c.socket);
            else hard_close(c.socket);
            return true;
        });
    }

    void stream() {
        uint64_t mixer_rev = source.mixer_revision();
        std::string text, levels_text;
        bool levels_asked = false, levels_have = false;
        for (auto& holder : conns) {
            Conn& c = *holder;
            Peer& p = *c.peer;
            if (c.dead || !p.in_session() || p.outbox().size() > kBackedUp) continue;
            const proto::Subscriptions subs = p.subscriptions();
            // A Mac on a slow link asks for stats every few seconds instead of every second.
            // Readings in between are skipped, not queued, so what arrives is always current.
            const uint64_t stats_gap = static_cast<uint64_t>(subs.every) * 1000 - 150;
            const uint64_t procs_gap = static_cast<uint64_t>(std::max(2, subs.every * 2)) * 1000 - 150;
            if (subs.stats && (subs.every <= 1 || now - c.last_stats >= stats_gap)) {
                text.clear();
                uint64_t rev = source.stats_message(c.stats_rev, text);
                if (rev != c.stats_rev && !text.empty() && p.send(text)) c.last_stats = now;
                c.stats_rev = rev;
            }
            if (subs.procs && (subs.every <= 1 || now - c.last_procs >= procs_gap)) {
                text.clear();
                uint64_t rev = source.procs_message(c.procs_rev, text);
                if (rev != c.procs_rev && !text.empty() && p.send(text)) c.last_procs = now;
                c.procs_rev = rev;
            }
            if (subs.claude) {
                text.clear();
                uint64_t rev = source.claude_message(c.claude_rev, text);
                if (rev != c.claude_rev && !text.empty()) p.send(text);
                c.claude_rev = rev;
            } else {
                c.claude_rev = 0;  // the whole picture again when the Mac next asks
            }
            if (subs.audio && (p.audio_revision_sent != mixer_rev || p.audio_owed)) {
                bool more = false;
                std::vector<std::string> listed;
                text = source.audio_message([&](const std::string& id) { return p.claim_icon(id); }, more, listed);
                if (!text.empty() && p.send(text)) {
                    p.audio_revision_sent = mixer_rev;
                    p.audio_owed = more;
                    p.forget_icons_except([&](const std::string& id) {
                        return std::find(listed.begin(), listed.end(), id) != listed.end();
                    });
                }
            }
            if (subs.levels && now - c.last_levels >= kLevelsInterval) {
                c.last_levels = now;
                // One reading per pass, shared by every Mac that is due.
                if (!levels_asked) {
                    levels_have = source.levels_message(levels_text);
                    levels_asked = true;
                }
                if (levels_have) p.send(levels_text);
            }
        }
    }

    // ------------------------------------------------------------ pairing and commands

    Peer* pairing_peer() {
        const void* who = gate.holder();
        for (auto& c : conns) {
            if (c->peer.get() == who) return c->peer.get();
        }
        return nullptr;
    }

    void run_commands() {
        std::vector<Command> batch;
        {
            std::lock_guard lock(command_mutex);
            batch.swap(commands);
        }
        for (Command& command : batch) {
            switch (command.kind) {
            case Command::Kind::OpenPairing:
                if (Peer* p = pairing_peer()) p->cancel_pairing();
                if (keys.count() >= KeyStore::kMaxMacs) {
                    gate.close();
                    pair = Pair::Failed;
                    pair_note = "This PC already has 16 paired Macs. Remove one first.";
                    break;
                }
                // The owner is at the PC, so earlier blocks no longer protect anything.
                limiter.clear_blocks();
                gate.open(now);
                pair = Pair::Waiting;
                pair_closes_at = now + proto::kPairWindowLifetime;
                pair_mac.clear();
                pair_note.clear();
                break;
            case Command::Kind::ClosePairing:
                if (Peer* p = pairing_peer()) p->cancel_pairing();
                gate.close();
                pair = Pair::Closed;
                pair_note.clear();
                break;
            case Command::Kind::SubmitCode:
                if (Peer* p = pairing_peer()) {
                    switch (p->submit_pairing_code(command.text, now)) {
                    case Peer::CodeResult::Accepted: pair = Pair::Checking; break;
                    case Peer::CodeResult::Mismatch:
                        code_tries_left = std::max(0, code_tries_left - 1);
                        pair_note = "That isn't the code on the Mac. Check it and try again.";
                        break;
                    default: break;  // a final mismatch ends the exchange through pairing_ended
                    }
                }
                break;
            case Command::Kind::Revoke:
                keys.remove(command.key);
                for (auto& c : conns) {
                    if (ct_equal(c->peer->mac_key(), command.key)) c->peer->close();
                }
                break;
            }
        }
    }

    void expire_pairing() {
        bool active = pair == Pair::Waiting || pair == Pair::EnterCode || pair == Pair::Checking;
        if (!active || gate.is_open(now)) return;
        if (Peer* p = pairing_peer()) p->cancel_pairing();
        gate.close();
        pair = Pair::Failed;
        pair_note = "Pairing closed after five minutes. Open it again when you're ready.";
    }

    void publish() {
        proto::Subscriptions any;
        LinkStatus next;
        for (auto& c : conns) {
            if (c->dead || !c->peer->in_session()) continue;
            const proto::Subscriptions& s = c->peer->subscriptions();
            any.stats |= s.stats;
            any.procs |= s.procs;
            any.audio |= s.audio;
            any.levels |= s.levels;
            any.claude |= s.claude;
            next.sessions.push_back({proto::fingerprint(c->peer->mac_key()), c->address});
        }
        if (!(any == demand)) {
            demand = any;
            source.demand_changed(any);
        }
        next.listening = listen4 != INVALID_SOCKET;
        next.port = port;
        next.advertised = advertiser.registered();
        next.pair = pair;
        next.pair_closes_at = pair_closes_at;
        next.pair_mac = pair_mac;
        next.pair_note = pair_note;
        next.code_tries_left = code_tries_left;
        bool changed;
        {
            std::lock_guard lock(status_mutex);
            changed = !same_status(status, next);
            if (changed) {
                next.revision = status.revision + 1;
                status = std::move(next);
            }
        }
        if (changed && on_change) on_change();
    }

    DWORD wait_time() const {
        bool levels = false, session = false;
        for (auto& c : conns) {
            session = true;
            levels |= c->peer->in_session() && c->peer->subscriptions().levels;
        }
        if (levels) return 50;
        if (session) return 250;
        if (pair == Pair::Waiting || listen4 == INVALID_SOCKET) return 1000;
        return 5000;
    }

    void run() {
        WSADATA wsa;
        if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) return;
        name = proto::clean_name(narrow(computer_name()), "Windows PC");
        while (!stopping) {
            HANDLE handles[2] = {wake_event, socket_event};
            WaitForMultipleObjects(2, handles, FALSE, wait_time());
            if (stopping) break;
            // Reset before looking at the sockets, so anything arriving meanwhile wakes us again.
            WSAResetEvent(socket_event);
            now = now_ms();
            run_commands();
            expire_pairing();

            bool want = keys.count() > 0 || gate.is_open(now);
            if (want && listen4 == INVALID_SOCKET) open_listeners();
            if (!want && listen4 != INVALID_SOCKET) close_listeners();

            accept_all(listen4, AF_INET);
            accept_all(listen6, AF_INET6);
            read_all();
            for (size_t i = 0; i < conns.size(); i++) conns[i]->peer->tick(now);
            stream();
            write_all();
            reap();
            publish();
        }
        close_listeners();
        reap();
        WSACleanup();
    }
};

Server::Server(KeyStore& keys, LinkSource& source) : impl_(std::make_unique<Impl>(keys, source)) {}

Server::~Server() { stop(); }

void Server::start(const ServerOptions& options, std::function<void()> on_change) {
    if (impl_->thread.joinable()) return;
    impl_->options = options;
    impl_->on_change = std::move(on_change);
    impl_->wake_event = CreateEventW(nullptr, FALSE, TRUE, nullptr);  // signalled: run once at once
    impl_->socket_event = WSACreateEvent();
    impl_->stopping = false;
    impl_->thread = std::thread([this] { impl_->run(); });
}

void Server::stop() {
    if (!impl_->thread.joinable()) return;
    impl_->stopping = true;
    SetEvent(impl_->wake_event);
    impl_->thread.join();
    CloseHandle(impl_->wake_event);
    WSACloseEvent(impl_->socket_event);
    impl_->wake_event = impl_->socket_event = nullptr;
}

void Server::wake() {
    if (impl_->wake_event) SetEvent(impl_->wake_event);
}

namespace {
void post(std::mutex& mutex, std::vector<Command>& queue, Command command) {
    std::lock_guard lock(mutex);
    if (queue.size() < 64) queue.push_back(std::move(command));
}
}  // namespace

void Server::open_pairing() {
    post(impl_->command_mutex, impl_->commands, {Command::Kind::OpenPairing, {}, {}});
    wake();
}

void Server::close_pairing() {
    post(impl_->command_mutex, impl_->commands, {Command::Kind::ClosePairing, {}, {}});
    wake();
}

void Server::submit_code(const std::string& digits) {
    post(impl_->command_mutex, impl_->commands, {Command::Kind::SubmitCode, digits, {}});
    wake();
}

void Server::revoke(const Bytes& mac_key) {
    post(impl_->command_mutex, impl_->commands, {Command::Kind::Revoke, {}, mac_key});
    wake();
}

LinkStatus Server::status() const {
    std::lock_guard lock(impl_->status_mutex);
    return impl_->status;
}

}  // namespace hl
