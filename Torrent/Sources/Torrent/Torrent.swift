import CTorrent
import Foundation

public struct TorrentError: LocalizedError {
    public let errorDescription: String?
    public init(errorDescription: String?) { self.errorDescription = errorDescription }
}

/// An open torrent. Its files are deleted when it is released (each open stream holds it).
public final class Torrent: @unchecked Sendable {
    public struct Stats: Sendable {
        public var bytesPerSecond: Int64 = 0, downloaded: Int64 = 0, size: Int64 = 0
        /// Downloaded in a row from the place being watched, and how much more fits on the disk.
        public var ready: Int64 = 0, room: Int64 = 0
        public var peers = 0
        public init() {}
    }

    /// For the torrents that open from now on, see `TorrentLogic.maxPeersOptions`.
    public static nonisolated(unsafe) var maxPeers = TorrentLogic.defaultMaxPeers
    private var peerTuner: TorrentPeerTuner?
    private var queueTuner = TorrentQueueTuner()

    private let handle: OpaquePointer
    public private(set) var videos: [TorrentFile] = []

    private init(handle: OpaquePointer, tuner: TorrentPeerTuner?) { (self.handle, peerTuner) = (handle, tuner) }

    deinit { dt_close(handle) }

    /// Opens a magnet link or a .torrent file at a path and waits for the list of files.
    public static func open(_ source: String, onPeers: (@Sendable (Int) -> Void)? = nil) async throws -> Torrent {
        // Caches: the system may clear it, and Apple TV has no other place to write to
        dt_start(URL.cachesDirectory.appending(path: "torrents").path)
        var message = [CChar](repeating: 0, count: 256)
        let tuner = maxPeers == 0 ? TorrentPeerTuner() : nil
        guard let handle = dt_add(source, Int32(tuner?.limit ?? maxPeers), &message, message.count) else {
            throw TorrentError(errorDescription: string(message))
        }
        dt_set_queue_seconds(Int32(TorrentQueueTuner.short))
        let torrent = Torrent(handle: handle, tuner: tuner)
        torrent.addTrackers(TorrentLogic.defaultTrackers)
        Task.detached { [weak torrent] in
            let list = await fetchTrackers()
            torrent?.addTrackers(list)
        }
        // The same limit as on Android: a minute and a half for a magnet
        let deadline = ContinuousClock.now + .seconds(90)
        while true {
            let ready = dt_ready(handle)
            if ready > 0 { break }
            if ready < 0 { throw TorrentError(errorDescription: torrent.error) }
            onPeers?(Int(dt_get_stats(handle, 0).peers))
            if ContinuousClock.now > deadline { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(200))
        }
        torrent.videos = TorrentLogic.videos((0..<Int(dt_file_count(handle))).map { index in
            var path = [CChar](repeating: 0, count: 4096)
            let size = dt_file(handle, Int32(index), &path, path.count)
            return TorrentFile(id: index, path: string(path), size: size)
        })
        // A torrent of one file has no pieces shared by files
        if let video = torrent.videos.first, dt_file_count(handle) > 1 {
            for seed in torrent.webSeeds.prefix(4).compactMap(URL.init) where seed.scheme?.hasPrefix("http") == true {
                Task.detached { [weak torrent] in
                    for _ in 0..<3 where torrent != nil {
                        guard let answered = await answer(of: seed, path: video.path) else {
                            try? await Task.sleep(for: .seconds(3))
                            continue
                        }
                        if let root = TorrentLogic.webSeedRoot(answered, path: video.path, seed: seed) { torrent?.addWebSeed(root) }
                        break
                    }
                }
            }
        }
        return torrent
    }

    private var webSeeds: [String] {
        var url = [CChar](repeating: 0, count: 2048), seeds: [String] = []
        while dt_web_seed(handle, Int32(seeds.count), &url, url.count) { seeds.append(Self.string(url)) }
        return seeds
    }

    private func addWebSeed(_ url: String) { dt_add_web_seed(handle, url) }

    /// Where a web seed has the file after its redirects (archive.org). libtorrent follows a redirect for one file only and then never
    /// asks for a piece shared with the next file: the video would wait for its first piece forever.
    private static func answer(of seed: URL, path: String) async -> URL? {
        var request = URLRequest(url: seed.appending(path: path), timeoutInterval: 15)
        request.httpMethod = "HEAD"
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return response.url
    }

    /// iOS closes the sockets of a suspended app.
    public static func reopenNetwork() { dt_reopen_network() }

    public var error: String? {
        var message = [CChar](repeating: 0, count: 256)
        dt_get_error(handle, &message, message.count)
        return message[0] == 0 ? nil : Self.string(message)
    }

    /// Call it about once a second from one place while the video plays (`speed` times as fast): it also tunes the torrent.
    public func stats(position: Double, duration: Double, speed: Double) -> Stats {
        let size = dt_get_stats(handle, 0).size
        let isKnown = duration > 0 && size > 0
        let s = dt_get_stats(handle, isKnown ? min(size - 1, Int64(Double(size) * max(0, position) / duration)) : 0)
        let sample = TorrentSample(
            now: ProcessInfo.processInfo.systemUptime, position: position, rate: s.rate,
            needed: isKnown ? Int64(Double(size) / duration * speed) : 0, isResting: s.resting, peers: Int(s.connections))
        if sample.needed > 0, var tuner = peerTuner {
            tuner.update(sample)
            if tuner.limit != peerTuner?.limit { dt_set_max_peers(handle, Int32(tuner.limit)) }
            peerTuner = tuner
        }
        let seconds = queueTuner.seconds
        var answering = sample
        answering.peers = Int(s.peers)
        queueTuner.update(answering)
        if queueTuner.seconds != seconds { dt_set_queue_seconds(Int32(queueTuner.seconds)) }
        var out = Stats()
        (out.bytesPerSecond, out.downloaded, out.size, out.ready, out.room, out.peers) = (s.rate, s.done, size, s.ready, s.room, Int(s.peers))
        return out
    }

    /// Bytes to load ahead before the start, 0 is the usual window.
    public func preload(_ bytes: Int64) { dt_set_preload(handle, bytes) }

    /// Blocks for up to several seconds, not for the main thread. Another file's data is deleted.
    public func stream(_ file: TorrentFile) throws -> TorrentStream {
        guard let stream = dt_stream_open(handle, Int32(file.id)) else { throw TorrentError(errorDescription: error) }
        return TorrentStream(handle: stream, torrent: self, file: file)
    }

    private func addTrackers(_ urls: [String]) {
        let pointers = urls.map { UnsafePointer(strdup($0)) }
        defer { pointers.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        dt_add_trackers(handle, pointers, Int32(pointers.count))
    }

    private static func fetchTrackers() async -> [String] {
        var request = URLRequest(url: TorrentLogic.trackerListURL)
        request.timeoutInterval = 5
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return [] }
        return TorrentLogic.parseTrackerList(String(decoding: data, as: UTF8.self))
    }

    private static func string(_ chars: [CChar]) -> String {
        String(decoding: chars.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}

/// Reads one file of a torrent; a read waits until the data is downloaded.
public final class TorrentStream: @unchecked Sendable {
    private let handle: OpaquePointer
    public let torrent: Torrent
    public let file: TorrentFile

    fileprivate init(handle: OpaquePointer, torrent: Torrent, file: TorrentFile) {
        self.handle = handle
        self.torrent = torrent
        self.file = file
    }

    deinit { dt_stream_close(handle) }

    /// Bytes read, 0 at the end of the file, -1 on failure or `cancel()`.
    public func read(at position: Int64, into buffer: UnsafeMutableRawPointer, size: Int) -> Int {
        Int(dt_stream_read(handle, position, buffer, Int64(size)))
    }

    /// Interrupts reads, also those that start later, until `resume()`.
    public func cancel() { dt_stream_cancel(handle) }
    public func resume() { dt_stream_resume(handle) }
}
