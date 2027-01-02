import Foundation
import Torrent

/// The part of TorrServer's API that the TorBox plugin of our Lampa asks for when there is no TorBox key (/ts of `LocalServer`).
/// The built-in torrent client does the work, and the player knows the address of a file by `reference`.
/// shortcut: nothing is served over HTTP, so these files do not play in Lampa's own player
actor TorrentServer {
    static let shared = TorrentServer()

    private var hash = ""
    private var opening: Task<Torrent, Error>?
    /// The player may hold it longer than we do: libtorrent refuses the same torrent twice.
    private weak var opened: Torrent?
    private var peers = 0
    private var links: [String: String] = [:]
    private var idle: Task<Void, Never>?

    /// The torrent and the file of an address that the plugin gives to the player.
    static func reference(_ link: String) -> (hash: String, file: Int)? {
        guard let server = LocalServer.shared.baseURL, let parts = URLComponents(string: link),
              link.hasPrefix(server.absoluteString + "/ts/stream/") else { return nil }
        func value(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
        guard let hash = value("link").flatMap(hash), let index = value("index").flatMap({ Int($0) }) else { return nil }
        return (hash, index - 1)
    }

    private static func hash(_ text: String) -> String? {
        text.wholeMatch(of: /[0-9a-fA-F]{40}/).map { _ in text.lowercased() }
    }

    func answer(_ body: Data) -> HTTPReply {
        guard let request = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return HTTPReply(status: 400) }
        let found: String?
        switch request["action"] as? String {
        case "add":
            guard let link = request["link"] as? String, TorrentLogic.isMagnet(link) else { return HTTPReply(status: 400) }
            found = link.firstMatch(of: /(?i)urn:btih:([0-9a-f]{40})/).map { $0.1.lowercased() }
            // A base32 hash: the plugin asks for the files by the hexadecimal one
            guard let found else { return Self.json(["hash": ""]) }
            links[found] = link
        case "get": found = (request["hash"] as? String).flatMap(Self.hash)
        default: found = nil
        }
        guard let found else { return HTTPReply(status: 400) }
        open(found)
        // The plugin would wait for the files for a minute and a half
        if let opened, opened.videos.isEmpty { return HTTPReply(status: 415) }
        // TorrServer counts files from 1
        let files = (opened?.videos ?? []).map { ["id": $0.id + 1, "path": $0.path, "length": $0.size] as [String: Any] }
        return Self.json(["hash": found, "active_peers": peers, "total_peers": peers, "file_stats": files])
    }

    func torrent(_ hash: String) async throws -> Torrent {
        let task = open(hash)
        // The player that waits may be closed
        return try await withTaskCancellationHandler { try await task.value } onCancel: {
            Task { await self.drop(task) }
        }
    }

    private func drop(_ task: Task<Torrent, Error>) { if opening == task { release() } }

    /// Before the same torrent is opened by its link.
    func release() {
        opening?.cancel()
        opening = nil
    }

    @discardableResult
    private func open(_ hash: String) -> Task<Torrent, Error> {
        idle?.cancel()
        // With Lampa left open it would go on sharing
        idle = Task {
            try? await Task.sleep(for: .seconds(300))
            if !Task.isCancelled { release() }
        }
        // A full disk stops a torrent for good
        if opened?.error != nil {
            release()
            opened = nil
        }
        if hash == self.hash, let opening { return opening }
        let alive = hash == self.hash ? opened : nil
        release()
        (self.hash, opened, peers) = (hash, alive, 0)
        let link = links[hash] ?? "magnet:?xt=urn:btih:\(hash)"
        let task = Task {
            if let alive { return alive }
            do {
                let torrent = try await Self.open(magnet: link) { count in Task { await self.found(count, of: hash) } }
                try Task.checkCancellation()
                opened = torrent
                return torrent
            } catch {
                // The next request tries again
                if !Task.isCancelled { opening = nil }
                throw error
            }
        }
        opening = task
        return task
    }

    private func found(_ count: Int, of hash: String) { if hash == self.hash { peers = count } }

    static func open(magnet link: String, onPeers: (@Sendable (Int) -> Void)? = nil) async throws -> Torrent {
        Torrent.maxPeers = Settings.int(.torrentPeers)
        do { return try await Torrent.open(link, onPeers: onPeers) } catch let error as URLError where error.code == .timedOut {
            throw TorrentError(errorDescription: String(localized: "No one is sharing this torrent now, or there is no connection to the network"))
        }
    }

    private static func json(_ object: [String: Any]) -> HTTPReply {
        HTTPReply(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"],
                  body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }
}
