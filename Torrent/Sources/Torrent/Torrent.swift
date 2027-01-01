import CTorrent
import Foundation

public struct TorrentError: LocalizedError {
    public let errorDescription: String?
    public init(errorDescription: String?) { self.errorDescription = errorDescription }
}

/// An open torrent. Its files are deleted when it is released (each open stream holds it).
public final class Torrent: @unchecked Sendable {
    public struct Stats: Sendable {
        public let bytesPerSecond, downloaded, size: Int64
        public let peers: Int
    }

    private let handle: OpaquePointer
    public private(set) var videos: [TorrentFile] = []

    private init(handle: OpaquePointer) { self.handle = handle }

    deinit { dt_close(handle) }

    /// Opens a magnet link or a .torrent file at a path and waits for the list of files.
    public static func open(_ source: String) async throws -> Torrent {
        // Caches: the system may clear it, and Apple TV has no other place to write to
        dt_start(URL.cachesDirectory.appending(path: "torrents").path)
        var message = [CChar](repeating: 0, count: 256)
        guard let handle = dt_add(source, &message, message.count) else { throw TorrentError(errorDescription: string(message)) }
        let torrent = Torrent(handle: handle)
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
            if ContinuousClock.now > deadline { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(200))
        }
        torrent.videos = TorrentLogic.videos((0..<Int(dt_file_count(handle))).map { index in
            var path = [CChar](repeating: 0, count: 4096)
            let size = dt_file(handle, Int32(index), &path, path.count)
            return TorrentFile(id: index, path: string(path), size: size)
        })
        return torrent
    }

    /// iOS closes the sockets of a suspended app.
    public static func reopenNetwork() { dt_reopen_network() }

    public var error: String? {
        var message = [CChar](repeating: 0, count: 256)
        dt_get_error(handle, &message, message.count)
        return message[0] == 0 ? nil : Self.string(message)
    }

    public var stats: Stats {
        let s = dt_get_stats(handle)
        return Stats(bytesPerSecond: s.rate, downloaded: s.done, size: s.size, peers: Int(s.peers))
    }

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
