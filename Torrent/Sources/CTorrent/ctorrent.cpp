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
#include <filesystem>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#include <fcntl.h>
#include <unistd.h>

using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;

namespace {

constexpr int64_t kMB = 1024 * 1024;
constexpr int64_t kWindowBytes = 64 * kMB;
constexpr int64_t kReadaheadBytes = 16 * kMB;
constexpr int64_t kEdgeBytes = 8 * kMB;
constexpr int kBlock = 16 * 1024; // libtorrent's default_block_size
// Deadlines go one after another, a step is the time of one piece at a modest 2 MB/s: if all pieces are
// urgent at once, the first one is ready only when all of them are
constexpr int64_t kDeadlineBytesPerMs = 2 * kMB / 1000;
constexpr int64_t kMinDeadlineStepMs = 300;

struct Stream;

struct Torrent {
    lt::torrent_handle handle;
    std::shared_ptr<const lt::torrent_info> info;
    lt::add_torrent_params source; // to add it again: trackers, web seeds
    int file = -1;
    bool filePrioritySet = false;
    std::string error;
    std::vector<bool> have;
    // Blocks of unfinished pieces that are on the disk: read at once, without waiting for the rest of a 16 MB piece
    std::unordered_map<int, std::vector<bool>> blocks;
    std::set<int> deadlines;
    std::set<Stream *> streams;
};

struct Range { int first = 0, last = -1; };

struct Stream {
    std::shared_ptr<Torrent> torrent;
    std::string path;
    int file = 0, fd = -1;
    int64_t offset = 0, size = 0;
    int pieceLength = 1, lastPiece = 0;
    Range head, tail;
    int window = -1; // the piece being read
    bool cancelled = false;
    int cancels = 0; // a read that waits stops even if dt_stream_resume comes before it wakes up
    int pieceAt(int64_t position) const { return int((offset + position) / pieceLength); }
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

bool has(Torrent const &t, int piece) { return piece < int(t.have.size()) && t.have[size_t(piece)]; }

void setInfo(Torrent &t, std::shared_ptr<const lt::torrent_info> info) {
    if (!info || !info->is_valid()) return;
    t.info = std::move(info);
    t.have.assign(size_t(t.info->num_pieces()), false);
}

// What is needed now is downloaded, nothing else is
void updateWanted(Torrent &t) {
    if (!t.info || !t.handle.is_valid()) return;
    std::vector<lt::download_priority_t> priorities(t.have.size(), lt::dont_download);
    auto want = [&](int first, int last, lt::download_priority_t priority) {
        for (int p = first; p <= last; ++p) priorities[size_t(p)] = std::max(priorities[size_t(p)], priority);
    };
    std::set<int> deadlines;
    for (Stream *s : t.streams) {
        want(s->head.first, s->head.last, lt::top_priority);
        want(s->tail.first, s->tail.last, lt::top_priority);
        if (s->window < 0) continue;
        want(s->window, s->window, lt::top_priority);
        int const next = std::min(s->lastPiece, s->window + int(std::clamp<int64_t>(kReadaheadBytes / s->pieceLength, 2, 64)));
        // Until the piece being read is here (a start, a seek) the window would only take peers away from it
        if (has(t, s->window)) {
            want(s->window, next, lt::default_priority);
            want(s->window, std::min(s->lastPiece, s->window + int(std::clamp<int64_t>(kWindowBytes / s->pieceLength, 2, 512))), lt::low_priority);
        }
        int const step = int(std::max(kMinDeadlineStepMs, s->pieceLength / kDeadlineBytesPerMs));
        for (int p = s->window; p <= next; ++p) {
            if (has(t, p)) continue;
            deadlines.insert(p);
            t.handle.set_piece_deadline(lt::piece_index_t(p), (p - s->window + 1) * step);
        }
    }
    t.handle.prioritize_pieces(priorities);
    for (int p : t.deadlines) if (!deadlines.count(p) && !has(t, p)) t.handle.reset_piece_deadline(lt::piece_index_t(p));
    t.deadlines = std::move(deadlines);
}

void onPiece(Torrent &t, int piece) {
    if (piece < int(t.have.size())) t.have[size_t(piece)] = true;
    t.blocks.erase(piece);
    // The piece being read is here: open the window ahead
    if (std::any_of(t.streams.begin(), t.streams.end(), [&](Stream *s) { return s->window == piece; })) updateWanted(t);
}

void onAlert(lt::alert *alert) {
    auto *ta = dynamic_cast<lt::torrent_alert *>(alert);
    if (!ta) return;
    // By the handle, not the hash: alerts of a deleted instance come after a new one with the same hash is added
    auto it = std::find_if(torrents.begin(), torrents.end(), [&](auto const &t) { return t->handle == ta->handle; });
    if (it == torrents.end()) return;
    Torrent &t = **it;
    if (auto *a = lt::alert_cast<lt::block_finished_alert>(alert)) {
        int const piece = int(a->piece_index);
        if (has(t, piece) || !t.info) return;
        auto &blocks = t.blocks[piece];
        blocks.resize(size_t(t.info->piece_length() / kBlock + 1));
        if (size_t(a->block_index) < blocks.size()) blocks[size_t(a->block_index)] = true;
    } else if (auto *a = lt::alert_cast<lt::piece_finished_alert>(alert)) {
        onPiece(t, int(a->piece_index));
    } else if (auto *a = lt::alert_cast<lt::hash_failed_alert>(alert)) {
        t.blocks.erase(int(a->piece_index));
    } else if (lt::alert_cast<lt::metadata_received_alert>(alert)) {
        if (!t.info) setInfo(t, t.handle.torrent_file());
    } else if (auto *a = lt::alert_cast<lt::file_prio_alert>(alert)) {
        (void)a;
        t.filePrioritySet = true;
    } else if (auto *a = lt::alert_cast<lt::file_error_alert>(alert)) {
        t.error = a->error.message();
    } else if (auto *a = lt::alert_cast<lt::torrent_error_alert>(alert)) {
        t.error = a->error.message();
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
        }
        if (!alerts.empty()) changed.notify_all();
    }
}

// Adds an instance that downloads nothing until a stream is open. The lock is released while waiting.
bool add(Lock &lock, Torrent &t, std::string &error) {
    auto params = t.source;
    // An own folder for every instance: files of the old one are deleted asynchronously
    static int instance = 0;
    params.save_path = cacheDir + "/" + std::to_string(++instance);
    params.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    params.flags |= lt::torrent_flags::default_dont_download | lt::torrent_flags::duplicate_is_error;
    auto const until = Clock::now() + 10s;
    for (;;) {
        lt::error_code ec;
        t.handle = session->add_torrent(params, ec);
        if (!ec) return true;
        // The same torrent, closed a moment ago, is still being removed
        if (ec != lt::errors::duplicate_torrent || Clock::now() > until) {
            error = ec.message();
            return false;
        }
        changed.wait_for(lock, 100ms);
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
    s.set_int(sp::connections_limit, 400);
    s.set_int(sp::connection_speed, 200);
    s.set_int(sp::torrent_connect_boost, 255);
    s.set_int(sp::peer_connect_timeout, 7);
    s.set_int(sp::min_reconnect_time, 1);
    s.set_int(sp::request_timeout, 10);
    s.set_int(sp::piece_timeout, 5);
    s.set_int(sp::max_out_request_queue, 1500);
    s.set_int(sp::max_queued_disk_bytes, int(16 * kMB));
    s.set_bool(sp::smooth_connects, false);
    s.set_bool(sp::prioritize_partial_pieces, true);
    // The last block of the piece being read is asked from idle peers too, not only from the slow one that has it:
    // the first megabyte after a seek came in 1-2 s instead of 1-9 s. It costs some blocks downloaded twice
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

dt_torrent *dt_add(const char *source, char *error, size_t error_size) {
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
    std::string message;
    if (!add(lock, *t, message)) {
        copy(message, error, error_size);
        return nullptr;
    }
    torrents.push_back(t);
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
    return torrent->t->info ? 1 : 0;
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

dt_stats dt_get_stats(dt_torrent *torrent) {
    Lock lock(mutex);
    Torrent &t = *torrent->t;
    dt_stats out{};
    if (!t.handle.is_valid()) return out;
    auto const status = t.handle.status({});
    out.rate = status.download_payload_rate;
    out.peers = status.num_peers;
    if (t.info && t.file >= 0) {
        out.size = t.info->layout().file_size(lt::file_index_t(t.file));
        auto const progress = t.handle.file_progress(lt::torrent_handle::piece_granularity);
        if (size_t(t.file) < progress.size()) out.done = progress[size_t(t.file)];
    }
    return out;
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
        // libtorrent cannot delete one file, so the torrent is added again without files, with the same peers.
        // The player closes the previous file asynchronously
        changed.wait_for(lock, 5s, [&] { return t->streams.empty() || !t->error.empty(); });
        if (!t->error.empty()) return nullptr;
        if (t->streams.empty()) {
            std::vector<lt::peer_info> peers;
            t->handle.get_peer_info(peers);
            session->remove_torrent(t->handle, lt::session::delete_files);
            t->source.ti = std::make_shared<lt::torrent_info>(*t->info);
            t->have.assign(t->have.size(), false);
            t->blocks.clear();
            t->deadlines.clear();
            t->filePrioritySet = false;
            t->file = -1;
            if (!add(lock, *t, t->error)) return nullptr;
            if (!t->error.empty()) { // closed while waiting
                session->remove_torrent(t->handle, lt::session::delete_files);
                return nullptr;
            }
            for (auto const &p : peers) t->handle.connect_peer(p.remote_endpoint());
        }
    }

    auto const &files = t->info->layout();
    auto const fi = lt::file_index_t(index);
    if (t->file != index) {
        t->file = index;
        t->filePrioritySet = false;
        // Pieces of a file with priority 0 are written to .parts, not to the file. The answer comes later and resets
        // the priorities of pieces, so ours are set after it
        t->handle.file_priority(fi, lt::default_priority);
    }
    changed.wait_for(lock, 5s, [&] { return t->filePrioritySet || !t->error.empty(); });
    if (!t->error.empty()) return nullptr;

    auto *stream = new dt_stream;
    Stream &s = stream->s;
    s.torrent = t;
    s.file = index;
    s.path = t->handle.status(lt::torrent_handle::query_save_path).save_path + "/" + files.file_path(fi);
    s.offset = files.file_offset(fi);
    s.size = files.file_size(fi);
    s.pieceLength = t->info->piece_length();
    if (s.size > 0) {
        s.lastPiece = s.pieceAt(s.size - 1);
        int64_t const edge = std::min(s.size, std::max<int64_t>(s.pieceLength, kEdgeBytes));
        s.head = {s.pieceAt(0), s.pieceAt(edge - 1)};
        s.tail = {s.pieceAt(s.size - edge), s.lastPiece};
    }
    t->streams.insert(&s);
    updateWanted(*t);
    // The header and the index are both needed before the first frame. The index is at the very end
    int const step = int(std::max(kMinDeadlineStepMs, s.pieceLength / kDeadlineBytesPerMs));
    for (int p = s.head.first; p <= s.head.last; ++p)
        if (!has(*t, p)) t->handle.set_piece_deadline(lt::piece_index_t(p), (p - s.head.first + 1) * step);
    for (int p = s.tail.first; p <= s.tail.last; ++p)
        if (!has(*t, p)) t->handle.set_piece_deadline(lt::piece_index_t(p), (s.tail.last - p + 1) * step);
    return stream;
}

int64_t dt_stream_read(dt_stream *stream, int64_t position, void *buffer, int64_t size) {
    Stream &s = stream->s;
    int64_t limit = 0;
    {
        Lock lock(mutex);
        Torrent &t = *s.torrent;
        if (s.cancelled) return -1;
        if (position < 0 || size <= 0) return -1;
        if (position >= s.size) return 0;
        int const piece = s.pieceAt(position);
        int64_t const inPiece = (s.offset + position) % s.pieceLength;
        if (piece != s.window) {
            s.window = piece;
            updateWanted(t);
        }
        int const cancels = s.cancels;
        auto announced = Clock::now(), checked = announced;
        for (;;) {
            if (s.cancelled || s.cancels != cancels || !t.error.empty()) return -1;
            if (has(t, piece)) {
                limit = s.pieceLength - inPiece;
                break;
            }
            auto const blocks = t.blocks.find(piece);
            if (blocks != t.blocks.end() && blocks->second[size_t(inPiece / kBlock)]) {
                limit = kBlock - inPiece % kBlock;
                break;
            }
            changed.wait_for(lock, 1s);
            if (Clock::now() - checked < 1s) continue;
            checked = Clock::now();
            // In case an alert was dropped
            if (t.handle.is_valid() && t.handle.have_piece(lt::piece_index_t(piece))) onPiece(t, piece);
            if (t.handle.is_valid() && Clock::now() - announced > 10s) {
                announced = Clock::now();
                if (t.handle.status({}).num_peers == 0) {
                    t.handle.force_reannounce();
                    t.handle.force_dht_announce();
                }
            }
        }
    }
    if (s.fd < 0) s.fd = open(s.path.c_str(), O_RDONLY | O_CLOEXEC);
    if (s.fd < 0) return -1;
    ssize_t const n = pread(s.fd, buffer, size_t(std::min({size, limit, s.size - position})), position);
    // Not the end of the file: the data on the disk is shorter than promised
    return n > 0 ? n : -1;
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
        t.streams.erase(&stream->s);
        if (t.error.empty()) updateWanted(t);
    }
    changed.notify_all();
    if (stream->s.fd >= 0) close(stream->s.fd);
    delete stream;
}
