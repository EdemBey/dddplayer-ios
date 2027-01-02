// Port of the Android player's TorrentEngine.kt. Streams like TorrServer: only the window ahead of the reading
// position and the edges of the open file (container header and index) are downloaded.
#include "ctorrent.h"

#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/peer_info.hpp>
#include <libtorrent/posix_disk_io.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>

#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <climits>
#include <cstring>
#include <filesystem>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#include <fcntl.h>
#include <sys/statvfs.h>
#include <unistd.h>

using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;

namespace {

constexpr int64_t kMB = 1024 * 1024;
constexpr int64_t kWindowBytes = 64 * kMB;
constexpr int64_t kReadaheadBytes = 16 * kMB;
constexpr int64_t kEdgeBytes = 8 * kMB;
// Left free on the disk: the pieces on their way and the edges of the file come on top of the window
constexpr int64_t kDiskReserveBytes = 64 * kMB;
// With less than this downloaded, deleting it and starting anew does not help
constexpr int64_t kMinTrimBytes = 64 * kMB;
constexpr int kBlock = 16 * 1024; // libtorrent's default_block_size
// The window while the reader waits is what the swarm loads in this time: with nothing left to ask for the fast peers stand idle
constexpr int64_t kBusySeconds = 6;
// A block the reader waits for is stuck at a slow peer: how soon to ask the others for its piece. Much sooner is worse, the
// blocks on their way are asked for again and again
constexpr auto kStuck = 500ms;
constexpr auto kMaxRetry = 2000ms;
// Stuck means that this many others came meanwhile; if not, the whole swarm is slow, and asking again only harms
constexpr int kStuckOthers = 16;
constexpr auto kHurry = 100ms;
constexpr auto kAskPiece = 500ms;
// uTP yields the line to others and gains speed for seconds, but some peers behind NAT answer only to it:
// new connections are TCP until something is waited for this long
constexpr auto kUtpAfter = 3s;
// How long the window of a closed stream stays: without wanted pieces the peers stop sending, and the speed grows from zero again
constexpr auto kClosedWindow = 3s;
constexpr int kFarDeadlineMs = 60000;
constexpr int kMaxPeers = 200; // the greatest option of the setting

struct Stream;

struct Range { int first = 0, last = -1; };
struct Want { Range pieces; int priority; };

struct Torrent {
    lt::torrent_handle handle;
    std::shared_ptr<const lt::torrent_info> info;
    lt::add_torrent_params source; // to add it again: trackers, web seeds
    std::string dir;
    int instance = 0; // grows when the torrent is added anew
    int file = -1;
    int maxPeers = 60;
    int64_t rate = 0, preload = 0;
    std::string error;
    std::string diskError; // libtorrent stops loading after it
    std::vector<bool> whole; // libtorrent says that the piece is on the disk
    // Blocks that are on the disk: read at once, without waiting for the rest of a 16 MB piece
    std::unordered_map<int, std::vector<bool>> blocks;
    int received = 0;
    std::vector<Stream *> streams; // the oldest first
    std::vector<Want> lingering; // of a closed stream
    Clock::time_point lingeringUntil;
    Clock::time_point added;

    /// How many blocks of the piece in a row from this one on are here.
    int ready(int piece, int block) const {
        if (piece < int(whole.size()) && whole[size_t(piece)]) return INT_MAX;
        auto const it = blocks.find(piece);
        if (it == blocks.end()) return 0;
        size_t end = size_t(block);
        while (end < it->second.size() && it->second[end]) ++end;
        return int(end) - block;
    }
};

struct Stream {
    std::shared_ptr<Torrent> torrent;
    int file = 0, fd = -1, instance = 0;
    int64_t offset = 0, size = 0;
    int pieceLength = 1, lastPiece = 0;
    std::vector<Want> edges, wants;
    bool edgesWanted = true;
    int window = -1, windowEnd = -1; // the piece being read and the last one asked for
    int startBlock = 0; // the piece being read is loaded from this block on, the ones before it come last
    int64_t start = 0; // where the reader jumped last
    bool isMain = false;
    bool isHere = false; // all that the reader needs of the piece is here
    bool isCut = false; // the window is smaller than it should be: no room on the disk
    Clock::duration retryAfter = kStuck;
    Clock::time_point retriedAt;
    int retriedReceived = 0;
    bool cancelled = false;
    int cancels = 0; // a read that waits stops even if dt_stream_resume comes before it wakes up

    int pieceAt(int64_t position) const { return int((offset + position) / pieceLength); }
    /// After it there may be padding, which is never downloaded.
    int lastBlock(int piece) const {
        return int((std::min(int64_t(piece + 1) * pieceLength, offset + size) - 1) % pieceLength / kBlock);
    }
    bool hasPiece(int piece) const { return torrent->ready(piece, 0) > lastBlock(piece); }
    bool hasRest(int piece) const { return piece == window && torrent->ready(piece, startBlock) > lastBlock(piece) - startBlock; }
};

// Never destroyed: the alert thread uses these until the process ends
std::mutex &mutex = *new std::mutex;
std::condition_variable &changed = *new std::condition_variable;
lt::session *session = nullptr;
std::string &cacheDir = *new std::string;
std::vector<std::shared_ptr<Torrent>> &torrents = *new std::vector<std::shared_ptr<Torrent>>;

using Lock = std::unique_lock<std::mutex>;

void copy(std::string const &text, char *out, size_t size) {
    if (out && size) strlcpy(out, text.c_str(), size);
}

void setInfo(Torrent &t, std::shared_ptr<const lt::torrent_info> info) {
    if (!info || !info->is_valid()) return;
    t.info = std::move(info);
    t.whole.assign(size_t(t.info->num_pieces()), false);
}

int64_t freeBytes() {
    struct statvfs fs;
    if (statvfs(cacheDir.c_str(), &fs) != 0) return INT64_MAX;
    return std::max<int64_t>(0, int64_t(fs.f_bavail) * int64_t(fs.f_frsize) - kDiskReserveBytes);
}

void setUtp(bool isOn) {
    static bool isUtpOn = false;
    if (isUtpOn == isOn) return;
    isUtpOn = isOn;
    lt::settings_pack settings;
    settings.set_bool(lt::settings_pack::enable_outgoing_utp, isOn);
    session->apply_settings(settings);
}

// What is needed now is downloaded, nothing else is
void applyPriorities(Torrent &t) {
    if (!t.info || !t.handle.is_valid()) return;
    std::vector<lt::download_priority_t> priorities(t.whole.size(), lt::dont_download);
    auto add = [&](std::vector<Want> const &wants) {
        for (auto const &want : wants)
            for (int p = want.pieces.first; p <= want.pieces.last; ++p)
                priorities[size_t(p)] = std::max(priorities[size_t(p)], lt::download_priority_t(std::uint8_t(want.priority)));
    };
    for (Stream *s : t.streams) add(s->wants);
    add(t.lingering);
    t.handle.prioritize_pieces(priorities);
}

// The player's own stream. The engine opens more of them for subtitles and stills: these must not take the peers away from it
Stream *mainStream(Torrent &t) {
    auto const it = std::find_if(t.streams.begin(), t.streams.end(), [](Stream *s) { return !s->cancelled; });
    return it == t.streams.end() ? nullptr : *it;
}

// The window ahead of the reader with steps of priority, like TorrServer. No deadlines: they make the pieces equal
void moveWindow(Stream &s, int piece, int block) {
    Torrent &t = *s.torrent;
    bool const isJump = piece < s.window || piece > s.windowEnd || (piece == s.window && block < s.startBlock);
    s.window = piece;
    s.startBlock = block;
    s.isMain = mainStream(t) == &s;
    s.isHere = s.hasRest(piece);
    s.isCut = false;
    s.wants = s.edges;
    if (!s.isMain) {
        s.windowEnd = piece;
        s.wants.push_back({{piece, piece}, 7});
        return applyPriorities(t);
    }
    t.lingering.clear();
    // The edges would take a part of the speed while a place in the middle is waited for
    s.edgesWanted = s.isHere || std::any_of(s.edges.begin(), s.edges.end(), [&](Want const &e) { return piece >= e.pieces.first && piece <= e.pieces.last; });
    if (!s.edgesWanted) s.wants.clear();

    int64_t const length = s.pieceLength;
    int const window = std::max(int(std::clamp<int64_t>(kWindowBytes / length, 2, 512)), int(t.preload / length) + 1);
    int const readahead = int(std::clamp<int64_t>(kReadaheadBytes / length, 2, 64));
    int const ahead = s.isHere ? window : int(std::min<int64_t>(window, std::max<int64_t>(readahead, t.rate * kBusySeconds / length)));
    int end = std::min(piece + ahead, s.lastPiece);
    int64_t room = freeBytes() / length;
    s.isCut = room < end - piece;
    if (s.isCut) {
        int p = piece;
        while (p <= end && (s.hasPiece(p) || --room >= 0)) ++p;
        end = std::max(p - 1, piece);
    }
    s.windowEnd = end;
    // The nearest 1/16 goes first, then 1/8 and so on: with a fixed near part a fast swarm would load mostly what is far ahead
    for (auto [part, priority] : {std::pair{16, 6}, {8, 5}, {4, 4}, {2, 3}, {1, 1}})
        s.wants.push_back({{piece, std::min(piece + std::max(ahead / part, 1), end)}, priority});
    s.wants.push_back({{piece, piece}, 7});
    applyPriorities(t);
    if (isJump) s.start = int64_t(piece) * length + int64_t(block) * kBlock - s.offset;
    // After a seek the peers would first send all that was asked for the old place
    t.handle.set_piece_deadline(lt::piece_index_t(piece), isJump && !s.isHere ? -1 - block : block, lt::torrent_handle::start_block);
}

void refreshWindow(Stream &s) { if (s.window >= 0) moveWindow(s, s.window, s.startBlock); }

// Takes the piece and the next ones back from the peers that keep them, to be asked for anew from those that answer.
// libtorrent has no call for it, but the first deadline cancels the requests of all pieces without one
void retryPiece(Stream &s, int piece) {
    Torrent &t = *s.torrent;
    int const stuckEnd = piece + (int(std::clamp<int64_t>(kReadaheadBytes / s.pieceLength, 2, 64)) - 1) / 2;
    std::set<int> kept;
    auto keep = [&](int p) { if ((p < piece || p > stuckEnd) && !s.hasPiece(p)) kept.insert(p); };
    for (int p = stuckEnd + 1; p <= s.windowEnd; ++p) keep(p);
    if (s.edgesWanted) for (auto const &e : s.edges) for (int p = e.pieces.first; p <= e.pieces.last; ++p) keep(p);
    // With nothing to keep, the last of the stuck ones but the first gets the deadline
    for (int p = std::min(stuckEnd, s.lastPiece); kept.empty() && p > piece; --p) if (!s.hasPiece(p)) kept.insert(p);
    for (int p : kept) t.handle.set_piece_deadline(lt::piece_index_t(p), kFarDeadlineMs);
    // A synchronous call: after it the deadlines are set and the cancelling is queued
    (void)t.handle.status({});
    // This lowers the priority of the piece, so all of them are set again
    for (int p : kept) t.handle.reset_piece_deadline(lt::piece_index_t(p));
    applyPriorities(t);
}

// How many blocks of the piece are here if this one just waits for its turn (many before it are missing, few after it are here), else -1
int blocksInLine(Stream const &s, int piece, int block) {
    auto const it = s.torrent->blocks.find(piece);
    int before = 0, after = 0;
    if (it != s.torrent->blocks.end())
        for (int b = s.startBlock; b < int(it->second.size()); ++b) if (it->second[size_t(b)]) ++(b < block ? before : after);
    return block - s.startBlock - before >= kStuckOthers && after < kStuckOthers ? before + after : -1;
}

void onAlert(lt::alert *alert) {
    auto *ta = dynamic_cast<lt::torrent_alert *>(alert);
    if (!ta) return;
    // By the handle, not the hash: alerts of a deleted instance come after a new one with the same hash is added
    auto it = std::find_if(torrents.begin(), torrents.end(), [&](auto const &t) { return t->handle == ta->handle; });
    if (it == torrents.end()) return;
    Torrent &t = **it;
    if (auto *a = lt::alert_cast<lt::block_finished_alert>(alert)) {
        if (!t.info) return;
        int const piece = int(a->piece_index);
        ++t.received;
        auto &blocks = t.blocks[piece];
        blocks.resize(size_t((t.info->piece_length() + kBlock - 1) / kBlock));
        if (size_t(a->block_index) < blocks.size()) blocks[size_t(a->block_index)] = true;
        // The piece being read may never be complete: the blocks before the start of the reading come last
        for (Stream *s : t.streams) if (s->isMain && !s->isHere && s->hasRest(piece)) refreshWindow(*s);
    } else if (auto *a = lt::alert_cast<lt::piece_finished_alert>(alert)) {
        // Not `whole` yet: the hash check may pass before the last blocks are written
        int const piece = int(a->piece_index);
        for (Stream *s : t.streams) if (s->isMain && (s->window == piece || s->isCut)) refreshWindow(*s);
    } else if (auto *a = lt::alert_cast<lt::hash_failed_alert>(alert)) {
        t.blocks.erase(int(a->piece_index));
    } else if (lt::alert_cast<lt::metadata_received_alert>(alert)) {
        if (!t.info) setInfo(t, t.handle.torrent_file());
    } else if (lt::alert_cast<lt::file_prio_alert>(alert)) {
        // libtorrent has just given all pieces of the file the same priority (see dt_stream_open)
        applyPriorities(t);
    } else if (auto *a = lt::alert_cast<lt::file_error_alert>(alert)) {
        // Out of memory is the only one libtorrent goes on after
        if (a->error != boost::system::errc::not_enough_memory) t.diskError = a->error.message();
    } else if (auto *a = lt::alert_cast<lt::torrent_error_alert>(alert)) {
        t.diskError = a->error.message();
    }
}

void alertLoop() {
    std::vector<lt::alert *> alerts;
    for (;;) {
        session->wait_for_alert(1s);
        {
            Lock lock(mutex);
            session->pop_alerts(&alerts);
            for (auto *a : alerts) onAlert(a);
            for (auto const &t : torrents)
                if (!t->lingering.empty() && Clock::now() > t->lingeringUntil) {
                    t->lingering.clear();
                    applyPriorities(*t);
                }
        }
        if (!alerts.empty()) changed.notify_all();
    }
}

// Adds a paused instance that downloads nothing until a stream is open. The lock is released while waiting.
bool add(Lock &lock, Torrent &t, std::string &error) {
    auto params = t.source;
    // An own folder for every instance: files of the old one are deleted asynchronously
    static int instance = 0;
    t.dir = cacheDir + "/" + std::to_string(++instance);
    params.save_path = t.dir;
    params.max_connections = t.maxPeers;
    // Resumed when pieces are wanted: the trackers would get "paused" instead of "started"
    params.flags &= ~lt::torrent_flags::auto_managed;
    params.flags |= lt::torrent_flags::paused | lt::torrent_flags::default_dont_download | lt::torrent_flags::duplicate_is_error;
    setUtp(false);
    auto const until = Clock::now() + 10s;
    for (;;) {
        lt::error_code ec;
        t.handle = session->add_torrent(params, ec);
        if (!ec) {
            t.instance = instance;
            t.added = Clock::now();
            return true;
        }
        // The same torrent, closed a moment ago, is still being removed
        if (ec != lt::errors::duplicate_torrent || Clock::now() > until) {
            error = ec.message();
            return false;
        }
        changed.wait_for(lock, 100ms);
    }
}

// libtorrent cannot delete one file or a part of it, so the torrent is added again without files, with the same peers.
// False if it failed or the torrent was closed meanwhile
bool addAnew(Lock &lock, Torrent &t) {
    std::vector<lt::peer_info> peers;
    t.handle.get_peer_info(peers);
    session->remove_torrent(t.handle, lt::session::delete_files);
    auto const old = t.dir;
    t.source.ti = std::make_shared<lt::torrent_info>(*t.info);
    t.whole.assign(t.whole.size(), false);
    t.blocks.clear();
    t.lingering.clear();
    t.received = 0;
    t.diskError.clear();
    t.file = -1;
    if (!add(lock, t, t.error)) return false;
    // The room is needed at once, and the disk thread deletes the files later
    auto const until = Clock::now() + 10s;
    std::error_code ec;
    while (freeBytes() == 0 && std::filesystem::exists(old, ec) && Clock::now() < until && t.error.empty()) changed.wait_for(lock, 200ms);
    if (!t.error.empty()) { // closed while waiting
        session->remove_torrent(t.handle, lt::session::delete_files);
        return false;
    }
    for (auto const &p : peers) t.handle.connect_peer(p.remote_endpoint());
    return true;
}

void enableFile(Torrent &t, int index) {
    if (t.file == index) return;
    t.file = index;
    // Pieces of a file with priority 0 are written to .parts, not to the file. The answer comes later and resets
    // the priorities of pieces, ours are set again after it
    t.handle.file_priority(lt::file_index_t(index), lt::default_priority);
}

// Waits for the block. How many blocks from it on are here, 0 if the torrent was added anew, -1 on failure or cancel
int awaitData(Lock &lock, Stream &s, int piece, int block) {
    Torrent &t = *s.torrent;
    int const cancels = s.cancels, instance = t.instance;
    auto const start = Clock::now();
    auto asked = start, announced = start - 10s, hurried = start;
    // Since when it is the turn of the block, or the line to it does not move
    auto turn = start;
    int received = t.received, inLine = -1;
    for (;;) {
        if (s.cancelled || s.cancels != cancels || !t.error.empty()) return -1;
        if (t.instance != instance) return 0;
        if (int const ready = t.ready(piece, block)) return ready;
        changed.wait_for(lock, kHurry);
        auto const now = Clock::now();
        if (t.instance != instance || !t.error.empty() || s.cancelled || t.ready(piece, block)) continue;
        if (now - asked >= kAskPiece) {
            asked = now;
            // In case an alert was lost. Not under the lock: the alerts wait for it
            auto const handle = t.handle;
            lock.unlock();
            bool const isReady = handle.is_valid() && handle.have_piece(lt::piece_index_t(piece));
            bool const isAlone = now - announced >= 10s && handle.is_valid() && handle.status({}).num_peers == 0;
            lock.lock();
            if (t.instance != instance || !t.error.empty()) continue;
            if (isReady) {
                t.whole[size_t(piece)] = true;
                if (s.isMain) refreshWindow(s);
                continue;
            }
            if (isAlone) {
                announced = now;
                t.handle.force_reannounce();
                t.handle.force_dht_announce();
            }
            bool const isFull = freeBytes() == 0;
            if (isFull || !t.diskError.empty()) {
                if (int64_t(t.received) * kBlock < kMinTrimBytes) {
                    // The files of the previous torrent may still be being deleted
                    if (t.diskError.empty() && now - start < 10s) continue;
                    t.error = t.diskError.empty() ? std::strerror(ENOSPC) : t.diskError;
                    return -1;
                }
                // What is watched goes away, the loading goes on from here
                return addAnew(lock, t) ? 0 : -1;
            }
        }
        if (now - start > kUtpAfter) setUtp(true);
        if (!s.isMain) continue;
        int const line = blocksInLine(s, piece, block);
        // It moves if at least half of what comes is from it
        if (line > inLine && (line - inLine) * 2 >= t.received - received) {
            inLine = line;
            turn = now;
            received = t.received;
        }
        if (now - hurried >= kHurry) {
            hurried = now;
            t.handle.set_piece_deadline(lt::piece_index_t(piece), lt::torrent_handle::hurry + block, lt::torrent_handle::start_block);
        }
        if (now - turn >= kStuck && now - s.retriedAt >= s.retryAfter && t.received - std::max(received, s.retriedReceived) >= kStuckOthers) {
            retryPiece(s, piece);
            s.retriedAt = now;
            s.retriedReceived = t.received;
            s.retryAfter = std::min<Clock::duration>(s.retryAfter * 2, kMaxRetry);
        }
    }
}

} // namespace

struct dt_torrent { std::shared_ptr<Torrent> t; };
struct dt_stream { Stream s; };

void dt_start(const char *dir) {
    Lock lock(mutex);
    if (session) return;
    cacheDir = dir;
    std::error_code ignored;
    std::filesystem::remove_all(cacheDir, ignored);
    std::filesystem::create_directories(cacheDir, ignored);

    using sp = lt::settings_pack;
    lt::session_params params;
    auto &s = params.settings;
    // Some peers do not serve unknown clients: qBittorrent, as TorrServer does
    s.set_str(sp::user_agent, "qBittorrent/4.3.9");
    s.set_str(sp::peer_fingerprint, "-qB4390-");
    s.set_str(sp::dht_bootstrap_nodes, "dht.libtorrent.org:25401,router.bittorrent.com:6881,"
        "router.utorrent.com:6881,dht.transmissionbt.com:6881");
    s.set_int(sp::alert_mask, lt::alert_category::error | lt::alert_category::status | lt::alert_category::storage
        | lt::alert_category::piece_progress | lt::alert_category::block_progress);
    s.set_int(sp::alert_queue_size, 20000);
    // shortcut: no port mapping, these make iOS ask for access to the local network (multicast also needs an
    // entitlement); allow NAT-PMP if torrents behind NAT turn out slow
    s.set_bool(sp::enable_lsd, false);
    s.set_bool(sp::enable_upnp, false);
    s.set_bool(sp::enable_natpmp, false);
    // Many public trackers are dead: one after another they take minutes
    s.set_bool(sp::announce_to_all_trackers, true);
    s.set_bool(sp::announce_to_all_tiers, true);
    // Before a file is open no piece is wanted, the torrent is "finished" and would drop its seeds
    s.set_bool(sp::close_redundant_connections, false);
    // Streaming: a piece comes in blocks from all peers, not whole from one
    s.set_int(sp::whole_pieces_threshold, 1);
    // By default the first 4 pieces are random, whatever the priorities: with pieces of 16 MB the start waits for 64 MB
    s.set_int(sp::initial_picker_threshold, 0);
    // Of the whole session, more than of a torrent: the next one opens while the old one is still there
    s.set_int(sp::connections_limit, kMaxPeers + 100);
    // Slow peers give way to new ones: 10% every 20 s
    s.set_int(sp::peer_turnover, 10);
    s.set_int(sp::peer_turnover_interval, 20);
    s.set_int(sp::connection_speed, 200);
    s.set_int(sp::torrent_connect_boost, 255);
    // 15 s by default. A peer behind NAT connects to us itself, but not while our own attempt is still waiting
    s.set_int(sp::peer_connect_timeout, 3);
    s.set_int(sp::min_reconnect_time, 1);
    s.set_int(sp::request_timeout, 10);
    s.set_int(sp::piece_timeout, 5);
    s.set_int(sp::max_out_request_queue, 1500);
    s.set_int(sp::request_queue_time, 1); // see TorrentQueueTuner
    s.set_int(sp::max_queued_disk_bytes, int(16 * kMB));
    s.set_bool(sp::smooth_connects, false);
    s.set_bool(sp::enable_outgoing_utp, false); // see kUtpAfter
    s.set_bool(sp::strict_end_game_mode, false);
    // The default maps whole files into memory: iOS has not enough address space for a 60 GB one
    params.disk_io_constructor = lt::posix_disk_io_constructor;
    session = new lt::session(std::move(params));
    std::thread(alertLoop).detach();
}

void dt_reopen_network(void) {
    Lock lock(mutex);
    if (!session) return;
    // reopen_network_sockets keeps sockets whose address has not changed, dead or not
    using sp = lt::settings_pack;
    auto const interfaces = session->get_settings().get_str(sp::listen_interfaces);
    for (auto const &value : {std::string(), interfaces}) {
        sp settings;
        settings.set_str(sp::listen_interfaces, value);
        session->apply_settings(settings);
    }
}

dt_torrent *dt_add(const char *source, int max_peers, char *error, size_t error_size) {
    Lock lock(mutex);
    if (!session) return nullptr;
    lt::add_torrent_params params;
    lt::error_code ec;
    std::string const text = source;
    if (strncasecmp(source, "magnet:", 7) == 0) lt::parse_magnet_uri(text, params, ec);
    else params = lt::load_torrent_file(text, ec, lt::load_torrent_limits{});
    if (ec) {
        copy(ec.message(), error, error_size);
        return nullptr;
    }
    auto t = std::make_shared<Torrent>();
    setInfo(*t, params.ti);
    t->source = std::move(params);
    t->maxPeers = max_peers;
    std::string message;
    if (!add(lock, *t, message)) {
        copy(message, error, error_size);
        return nullptr;
    }
    torrents.push_back(t);
    // Peers are needed for the list of files
    if (!t->info) t->handle.resume();
    return new dt_torrent{std::move(t)};
}

void dt_add_trackers(dt_torrent *torrent, const char *const *urls, int count) {
    Lock lock(mutex);
    Torrent &t = *torrent->t;
    if (!t.handle.is_valid() || (t.info && t.info->priv())) return;
    for (int i = 0; i < count; ++i) {
        auto &known = t.source.trackers;
        if (std::find(known.begin(), known.end(), urls[i]) != known.end()) continue;
        known.emplace_back(urls[i]);
        t.handle.add_tracker(lt::announce_entry(urls[i]));
    }
}

bool dt_web_seed(dt_torrent *torrent, int index, char *url, size_t url_size) {
    Lock lock(mutex);
    if (!torrent->t->handle.is_valid()) return false;
    auto const seeds = torrent->t->handle.url_seeds();
    if (index < 0 || size_t(index) >= seeds.size()) return false;
    copy(*std::next(seeds.begin(), index), url, url_size);
    return true;
}

void dt_add_web_seed(dt_torrent *torrent, const char *url) {
    Lock lock(mutex);
    Torrent &t = *torrent->t;
    auto &known = t.source.url_seeds;
    if (!t.handle.is_valid() || std::find(known.begin(), known.end(), url) != known.end()) return;
    known.emplace_back(url);
    t.handle.add_url_seed(url);
}

int dt_ready(dt_torrent *torrent) {
    Lock lock(mutex);
    if (!torrent->t->error.empty()) return -1;
    if (torrent->t->info) return 1;
    if (Clock::now() - torrent->t->added > kUtpAfter) setUtp(true);
    return 0;
}

int dt_file_count(dt_torrent *torrent) {
    Lock lock(mutex);
    return torrent->t->info ? torrent->t->info->num_files() : 0;
}

int64_t dt_file(dt_torrent *torrent, int index, char *path, size_t path_size) {
    Lock lock(mutex);
    auto const &info = torrent->t->info;
    if (!info || index < 0 || index >= info->num_files()) return -1;
    copy(info->layout().file_path(lt::file_index_t(index)), path, path_size);
    return info->layout().file_size(lt::file_index_t(index));
}

dt_stats dt_get_stats(dt_torrent *torrent, int64_t position) {
    Lock lock(mutex);
    Torrent &t = *torrent->t;
    dt_stats out{};
    if (!t.handle.is_valid()) return out;
    auto const status = t.handle.status({});
    out.rate = t.rate = status.download_payload_rate;
    out.peers = status.num_peers;
    out.connections = status.num_connections;
    out.resting = status.is_finished;
    if (!t.info || t.file < 0) return out;
    auto const fi = lt::file_index_t(t.file);
    int64_t const offset = t.info->layout().file_offset(fi);
    out.size = t.info->layout().file_size(fi);
    auto const progress = t.handle.file_progress();
    if (size_t(t.file) < progress.size()) out.done = progress[size_t(t.file)];
    // The bytes just before the place where the reader jumped may stay missing, and the estimate of the position may get there
    Stream const *main = mainStream(t);
    if (main && main->file == t.file && main->start > position && main->start - position < kWindowBytes) position = main->start;
    int64_t const length = t.info->piece_length();
    int64_t at = offset + std::max<int64_t>(position, 0);
    while (at < offset + out.size) {
        int const piece = int(at / length), block = int(at % length / kBlock), ready = t.ready(piece, block);
        if (ready == 0) break;
        at = std::min((piece + 1) * length, piece * length + (int64_t(block) + ready) * kBlock);
    }
    out.ready = std::max<int64_t>(0, std::min(at, offset + out.size) - offset - position);
    out.room = t.diskError.empty() ? freeBytes() / length * length : 0;
    return out;
}

void dt_set_preload(dt_torrent *torrent, int64_t bytes) {
    Lock lock(mutex);
    Torrent &t = *torrent->t;
    if (!t.error.empty()) return;
    bool const isSame = t.preload == bytes;
    t.preload = bytes;
    // More room may have appeared on the disk
    for (Stream *s : t.streams) if (s->isMain && (!isSame || s->isCut)) refreshWindow(*s);
}

void dt_set_max_peers(dt_torrent *torrent, int count) {
    Lock lock(mutex);
    torrent->t->maxPeers = count;
    if (torrent->t->handle.is_valid()) torrent->t->handle.set_max_connections(count);
}

void dt_set_queue_seconds(int seconds) {
    Lock lock(mutex);
    if (!session) return;
    lt::settings_pack settings;
    settings.set_int(lt::settings_pack::request_queue_time, seconds);
    session->apply_settings(settings);
}

void dt_get_error(dt_torrent *torrent, char *error, size_t error_size) {
    Lock lock(mutex);
    copy(torrent->t->error, error, error_size);
}

void dt_close(dt_torrent *torrent) {
    {
        Lock lock(mutex);
        auto &t = torrent->t;
        t->error = "closed";
        if (t->handle.is_valid()) session->remove_torrent(t->handle, lt::session::delete_files);
        torrents.erase(std::remove(torrents.begin(), torrents.end(), t), torrents.end());
    }
    changed.notify_all();
    delete torrent;
}

dt_stream *dt_stream_open(dt_torrent *torrent, int index) {
    Lock lock(mutex);
    auto t = torrent->t;
    if (!t->info || !t->error.empty() || index < 0 || index >= t->info->num_files()) return nullptr;

    if (t->file >= 0 && t->file != index) {
        // The player closes the previous file asynchronously
        changed.wait_for(lock, 5s, [&] { return t->streams.empty() || !t->error.empty(); });
        if (!t->error.empty()) return nullptr;
        if (t->streams.empty() && !addAnew(lock, *t)) return nullptr;
    }
    enableFile(*t, index);

    auto const &files = t->info->layout();
    auto const fi = lt::file_index_t(index);
    auto *stream = new dt_stream;
    Stream &s = stream->s;
    s.torrent = t;
    s.file = index;
    s.instance = t->instance;
    s.offset = files.file_offset(fi);
    s.size = files.file_size(fi);
    s.pieceLength = t->info->piece_length();
    if (s.size > 0) {
        // The header and the index are both needed before the first frame, the index is at the very end. But after the place
        // being read: with one slow peer they would keep it waiting for tens of seconds
        s.lastPiece = s.pieceAt(s.size - 1);
        int64_t const edge = std::min(s.size, std::max<int64_t>(s.pieceLength, kEdgeBytes));
        s.edges = {{{s.pieceAt(0), s.pieceAt(edge - 1)}, 5}, {{s.pieceAt(s.size - edge), s.lastPiece}, 5}};
    }
    t->streams.push_back(&s);
    if (t->lingering.empty()) s.wants = s.edges;
    applyPriorities(*t);
    t->handle.resume();
    return stream;
}

int64_t dt_stream_read(dt_stream *stream, int64_t position, void *buffer, int64_t size) {
    Stream &s = stream->s;
    Lock lock(mutex);
    Torrent &t = *s.torrent;
    if (position < 0 || size <= 0) return -1;
    if (position >= s.size) return s.cancelled ? -1 : 0;
    for (;;) {
        if (s.cancelled || !t.error.empty()) return -1;
        if (s.instance != t.instance) {
            if (s.fd >= 0) close(s.fd);
            s.fd = s.window = s.windowEnd = -1;
            s.instance = t.instance;
            s.retriedReceived = 0;
            enableFile(t, s.file);
            t.handle.resume();
        }
        int const piece = s.pieceAt(position);
        int64_t const inPiece = (s.offset + position) % s.pieceLength;
        int const block = int(inPiece / kBlock);
        if (piece != s.window || block < s.startBlock || s.isMain != (mainStream(t) == &s)) {
            moveWindow(s, piece, block);
            // The next piece is here already: the swarm keeps up
            if (s.isHere) s.retryAfter = kStuck;
        }
        int const ready = awaitData(lock, s, piece, block);
        if (ready < 0) return -1;
        if (ready == 0) continue;
        int64_t const limit = std::min(int64_t(ready) * kBlock - inPiece % kBlock, s.pieceLength - inPiece);
        auto const path = t.dir + "/" + t.info->layout().file_path(lt::file_index_t(s.file));
        int const instance = t.instance;
        lock.unlock();
        if (s.fd < 0) s.fd = open(path.c_str(), O_RDONLY | O_CLOEXEC);
        ssize_t const n = s.fd < 0 ? -1 : pread(s.fd, buffer, size_t(std::min({size, limit, s.size - position})), position);
        if (n > 0) return n;
        lock.lock();
        if (t.instance != instance) continue;
        // The system has emptied the cache, or the data on the disk is shorter than promised
        if (int64_t(t.received) * kBlock < kMinTrimBytes || !addAnew(lock, t)) return -1;
    }
}

void dt_stream_cancel(dt_stream *stream) {
    { Lock lock(mutex); stream->s.cancelled = true; ++stream->s.cancels; }
    changed.notify_all();
}

void dt_stream_resume(dt_stream *stream) {
    Lock lock(mutex);
    stream->s.cancelled = false;
}

void dt_stream_close(dt_stream *stream) {
    {
        Lock lock(mutex);
        Torrent &t = *stream->s.torrent;
        t.streams.erase(std::find(t.streams.begin(), t.streams.end(), &stream->s));
        if (t.error.empty()) {
            if (stream->s.isMain && stream->s.instance == t.instance) {
                t.lingering = std::move(stream->s.wants);
                t.lingeringUntil = Clock::now() + kClosedWindow;
            }
            applyPriorities(t);
        }
    }
    changed.notify_all();
    if (stream->s.fd >= 0) close(stream->s.fd);
    delete stream;
}
