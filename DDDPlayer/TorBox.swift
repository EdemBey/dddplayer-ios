import CryptoKit
import Foundation

/// TorBox (torbox.app): a service that fetches a torrent for the user and gives direct links to its files.
/// With a key set, magnet links and .torrent files open through it instead of the built-in torrent client.
enum TorBox {
    static let apiBase = "https://api.torbox.app/v1/api"

    /// The user's API key. It is kept in the Keychain; nil or an empty string removes it.
    static var key: String? {
        get { Keychain.read("torbox") }
        set {
            Keychain.write(newValue, for: "torbox")
            links.clear()
        }
    }

    /// With a key, torrents open through TorBox, unless the user turned that off.
    static var opensTorrents: Bool { key != nil && Settings.bool(.torBoxOpenTorrents) }

    // MARK: - Models

    struct File: Equatable {
        var id: Int
        var name: String
        var shortName: String
        var size: Int64

        /// The name without the folder.
        var displayName: String { shortName.isEmpty ? String(name.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last ?? "") : shortName }
        var path: String { name.isEmpty ? displayName : name.replacingOccurrences(of: "\\", with: "/") }
        var directory: String { path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) : "" }
    }

    struct Torrent: Equatable {
        var id: Int
        var hash: String
        var name: String
        var progress: Double
        var finished: Bool, present: Bool
        var updated: String
        var files: [File]

        var isReady: Bool { finished || present }
        /// 0...100 (the API gives 0...1).
        var percent: Int { min(100, max(0, Int(min(100, max(0, progress > 1 ? progress : progress * 100))))) }

        /// Videos, in the order of their names with the numbers by value ("Episode 2" before "Episode 10").
        var videos: [File] {
            files.filter { videoExtensions.contains(($0.displayName as NSString).pathExtension.lowercased()) }
                .sorted { $0.path.lowercased().localizedStandardCompare($1.path.lowercased()) == .orderedAscending }
        }

        /// Subtitle files in the folder of the video: `movie.mkv` takes `movie.srt` and `movie.ru.srt`.
        func subtitles(of video: File) -> [File] {
            let base = (video.displayName as NSString).deletingPathExtension + "."
            return files.filter {
                $0.id != video.id && $0.directory == video.directory && subtitleExtensions.contains(($0.displayName as NSString).pathExtension.lowercased())
                    && $0.displayName.lowercased().hasPrefix(base.lowercased())
            }.sorted { $0.displayName.lowercased() < $1.displayName.lowercased() }
        }
    }

    /// What the API says when it refuses.
    struct APIError: LocalizedError {
        var detail: String
        var code: String?
        var errorDescription: String? { detail }

        /// The torrent is in the account already.
        var isDuplicate: Bool { [code?.lowercased() ?? "", detail.lowercased()].contains { $0.contains("duplicate") || $0.contains("already") } }
    }

    static let videoExtensions: Set<String> = ["mkv", "mp4", "m4v", "mov", "avi", "webm", "ts", "m2ts", "mts", "mpg", "mpeg", "vob", "wmv", "flv", "3gp", "3gpp", "ogv", "divx"]
    static let subtitleExtensions: Set<String> = ["srt", "vtt", "ass", "ssa", "sup"]

    // MARK: - Links inside the app

    /// `torbox://<torrentId>/<fileId>/<name>`: keeps the key and the expiring links of the CDN out of the history.
    static func link(torrent: Int, file: File) -> String {
        var components = URLComponents()
        components.scheme = "torbox"
        components.host = String(torrent)
        components.path = "/\(file.id)/\(file.displayName.isEmpty ? "video" : file.displayName)"
        return components.string ?? "torbox://\(torrent)/\(file.id)"
    }

    static func reference(_ link: String) -> (torrent: Int, file: Int)? {
        guard let components = URLComponents(string: link), components.scheme?.lowercased() == "torbox",
              let torrent = components.host.flatMap(Int.init), torrent >= 0,
              let file = components.path.split(separator: "/").first.flatMap({ Int($0) }), file >= 0 else { return nil }
        return (torrent, file)
    }

    // MARK: - CDN

    // The nodes of the CDN are the same for one /dld/<id>?token=... path
    static let cdnHosts = [316, 319, 321, 322, 324, 326, 328, 329, 330, 331].map { "nexus-\($0).ceur.tb-cdn.st" }

    /// Nodes that did not work during playback.
    static var failedHosts: Set<String> {
        get { links.failed }
        set { links.failed = newValue }
    }

    /// A live node in place of a failed one, else nil (keep the host).
    static func replacement(for host: String, failed: Set<String>) -> String? {
        let host = host.lowercased()
        guard host.wholeMatch(of: #/nexus-\d+\.ceur\.tb-cdn\.st/#) != nil, failed.contains(host) else { return nil }
        return cdnHosts.first { !failed.contains($0) }
    }

    /// The link is valid for 3 hours; it is kept for 2.
    private static let links = LinkCache()

    private final class LinkCache: @unchecked Sendable {
        private let lock = NSLock()
        private var links: [String: (url: String, expires: Date)] = [:]
        private var hosts = Set<String>()

        var failed: Set<String> {
            get { lock.withLock { hosts } }
            set { lock.withLock { hosts = newValue } }
        }
        func get(_ id: String) -> String? { lock.withLock { links[id].flatMap { $0.expires > .now ? $0.url : nil } } }
        func set(_ id: String, _ url: String) { lock.withLock { links[id] = (url, .now + 2 * 3600) } }
        func remove(_ id: String) { lock.withLock { links[id] = nil } }
        func clear() { lock.withLock { links = [:] } }
    }

    /// A direct link to a file, and the same one while it is valid. `refresh` asks for a new one.
    static func downloadURL(torrent: Int, file: Int, refresh: Bool = false) async throws -> URL {
        let id = "\(torrent)/\(file)"
        if !refresh, let cached = links.get(id).flatMap(useLiveHost), let url = URL(string: cached) { return url }
        guard let key = key else { throw APIError(detail: String(localized: "TorBox API key is not configured"), code: "NO_API_KEY") }
        var components = URLComponents(string: apiBase + "/torrents/requestdl")!
        // The API takes the key in the query here
        components.queryItems = [.init(name: "token", value: key), .init(name: "torrent_id", value: "\(torrent)"), .init(name: "file_id", value: "\(file)")]
        let body = try await send(URLRequest(url: components.url!))
        let link = try parse(body)["data"].flatMap { $0 as? String }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !link.isEmpty, link != "null", let live = useLiveHost(link), Playlist.isWeb(live), let url = URL(string: live) else {
            throw APIError(detail: "Empty download URL")
        }
        links.set(id, live)
        return url
    }

    static func forget(torrent: Int, file: Int) { links.remove("\(torrent)/\(file)") }

    /// The API keeps giving a node that the network cannot reach.
    private static func useLiveHost(_ link: String) -> String? {
        guard var components = URLComponents(string: link), let host = components.host,
              let live = replacement(for: host, failed: links.failed) else { return link }
        components.host = live
        return components.string
    }

    // MARK: - API

    /// The account of the key; an error for a wrong one.
    static func check(_ key: String) async throws -> (email: String, plan: Int, isActive: Bool) {
        let data = try parse(try await send(authorized("/user/me", key: key)))["data"] as? [String: Any]
        guard let data else { throw APIError(detail: "Invalid user response") }
        return (data["email"] as? String ?? "", JSON.int(data["plan"]) ?? 0, data["is_active"] as? Bool ?? false)
    }

    /// What the settings tell about a key: the account, or what is wrong with it.
    static func status(of key: String) async -> (text: String, isValid: Bool) {
        do {
            let account = try await check(key)
            return account.email.isEmpty ? (String(localized: "TorBox connected"), true) : (String(localized: "TorBox connected (\(account.email))"), true)
        } catch {
            return (String(localized: "TorBox: \(error.localizedDescription)"), false)
        }
    }

    /// One torrent by `id`, or all of them.
    static func torrents(id: Int? = nil) async throws -> [Torrent] {
        var request = try authorized("/torrents/mylist", query: [.init(name: "bypass_cache", value: "true")] + (id.map { [.init(name: "id", value: "\($0)")] } ?? []))
        request.timeoutInterval = 30
        let data = try parse(try await send(request))["data"]
        let list = (data as? [[String: Any]]) ?? (data as? [String: Any]).map { [$0] } ?? []
        return list.compactMap(torrent).sorted { ($0.updated, $0.id) > ($1.updated, $1.id) }
    }

    static func torrent(_ entry: [String: Any]) -> Torrent? {
        guard let id = JSON.int(entry["id"]), id >= 0 else { return nil }
        let files = (entry["files"] as? [[String: Any]] ?? []).compactMap { file -> File? in
            guard let id = JSON.int(file["id"]), id >= 0 else { return nil }
            return File(id: id, name: file["name"] as? String ?? "", shortName: file["short_name"] as? String ?? "", size: Int64(max(0, JSON.int(file["size"]) ?? 0)))
        }
        let name = entry["name"] as? String ?? ""
        return Torrent(id: id, hash: (entry["hash"] as? String ?? "").lowercased(), name: name.isEmpty ? "#\(id)" : name,
                       progress: JSON.double(entry["progress"]) ?? 0, finished: entry["download_finished"] as? Bool ?? false,
                       present: entry["download_present"] as? Bool ?? false, updated: entry["updated_at"] as? String ?? "", files: files)
    }

    /// Adds a magnet link, or a .torrent file, to the account. The id and the hash of what the API answers with.
    private static func create(magnet: String? = nil, file: (name: String, data: Data)? = nil) async throws -> (id: Int?, hash: String?) {
        let boundary = UUID().uuidString
        var body = Data()
        func field(_ name: String, _ value: String) { body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)) }
        if let magnet { field("magnet", magnet) }
        if let file {
            let name = file.name.hasSuffix(".torrent") ? file.name : file.name + ".torrent"
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name.replacingOccurrences(of: "\"", with: ""))\"\r\nContent-Type: application/x-bittorrent\r\n\r\n".utf8))
            body.append(file.data)
            body.append(Data("\r\n".utf8))
        }
        field("allow_zip", "false")
        body.append(Data("--\(boundary)--\r\n".utf8))
        var request = try authorized("/torrents/createtorrent")
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let data = try parse(try await send(request))["data"] as? [String: Any]
        let hash = (data?["hash"] as? String)?.lowercased()
        return (JSON.int(data?["torrent_id"]).flatMap { $0 >= 0 ? $0 : nil }, hash?.isEmpty == false ? hash : nil)
    }

    /// Puts the magnet link or the file into the account (it may be there already) and waits up to a minute for the files.
    /// `status` tells the user what happens.
    static func open(magnet: String? = nil, file: (name: String, data: Data)? = nil, status: @MainActor (String) -> Void) async throws -> Torrent {
        guard key != nil else { throw APIError(detail: String(localized: "TorBox API key is not configured"), code: "NO_API_KEY") }
        await status(String(localized: "TorBox: connecting…"))
        var found: Torrent?, id: Int?, hash: String?
        func byHash(_ hash: String) async throws -> Torrent? { try await torrents().first { $0.hash == hash.lowercased() } }
        if let magnet {
            hash = infoHash(magnet: magnet)
            if let hash { found = try await byHash(hash) }
            id = found?.id
        }
        if found == nil {
            await status(String(localized: "TorBox: adding torrent…"))
            do {
                (id, hash) = try await create(magnet: magnet, file: file)
            } catch let error as APIError where error.isDuplicate {
                hash = hash ?? file.flatMap { infoHash(torrentFile: $0.data) }
                if let hash { found = try await byHash(hash) }
                id = found?.id
                if found == nil { throw error }
            }
        }
        for attempt in 0...30 {
            if found == nil || found?.isReady != true || found?.files.isEmpty == true {
                if let id { found = try await torrents(id: id).first { $0.id == id } } else if let hash { found = try await byHash(hash) }
                id = found?.id ?? id
            }
            if let found, found.isReady, !found.files.isEmpty { return found }
            if attempt < 30 {
                if let found, found.percent > 0 {
                    await status(String(localized: "TorBox: downloading \(found.percent)%…"))
                } else {
                    await status(String(localized: "TorBox: preparing files…"))
                }
                try await Task.sleep(for: .seconds(2))
            }
        }
        guard let found else { throw APIError(detail: String(localized: "Torrent was not found in TorBox")) }
        throw APIError(detail: String(localized: "Torrent added to TorBox and still downloading (\(found.percent)%)"))
    }

    // MARK: - Hashes

    /// The 40 hex digits of the info hash in a magnet link, also from the base32 form.
    static func infoHash(magnet: String) -> String? {
        guard let query = magnet.firstIndex(of: "?").map({ String(magnet[magnet.index(after: $0)...]) }) else { return nil }
        if let hex = query.firstMatch(of: #/(?i)(?:^|[?&])xt=urn:btih:([0-9a-f]{40})(?:&|$)/#)?.1 { return hex.lowercased() }
        guard let base32 = query.firstMatch(of: #/(?i)(?:^|[?&])xt=urn:btih:([a-z2-7]{32})(?:&|$)/#)?.1 else { return nil }
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var buffer = 0, bits = 0, result = ""
        for character in base32.uppercased() {
            guard let value = alphabet.firstIndex(of: character) else { return nil }
            buffer = (buffer << 5) | value
            bits += 5
            if bits >= 8 {
                bits -= 8
                result += String(format: "%02x", (buffer >> bits) & 0xFF)
                buffer &= (1 << bits) - 1
            }
        }
        return result.count == 40 ? result : nil
    }

    /// SHA-1 of the "info" dictionary of a .torrent file, as bencoded in it.
    static func infoHash(torrentFile data: Data) -> String? {
        let bytes = [UInt8](data)
        var position = 0
        // Returns the end of the bencoded value that starts at `start`
        func skip(_ start: Int) -> Int? {
            guard start < bytes.count else { return nil }
            switch bytes[start] {
            case UInt8(ascii: "i"):
                return bytes[start...].firstIndex(of: UInt8(ascii: "e")).map { $0 + 1 }
            case UInt8(ascii: "l"), UInt8(ascii: "d"):
                var at = start + 1
                while at < bytes.count, bytes[at] != UInt8(ascii: "e") { guard let next = skip(at) else { return nil }; at = next }
                return at < bytes.count ? at + 1 : nil
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                guard let colon = bytes[start...].firstIndex(of: UInt8(ascii: ":")), let length = Int(String(decoding: bytes[start..<colon], as: UTF8.self)), length >= 0,
                      colon + 1 + length <= bytes.count else { return nil }
                return colon + 1 + length
            default: return nil
            }
        }
        guard bytes.first == UInt8(ascii: "d") else { return nil }
        position = 1
        while position < bytes.count, bytes[position] != UInt8(ascii: "e") {
            guard let keyEnd = skip(position), let colon = bytes[position...].firstIndex(of: UInt8(ascii: ":")) else { return nil }
            let name = String(decoding: bytes[(colon + 1)..<keyEnd], as: UTF8.self)
            guard let valueEnd = skip(keyEnd) else { return nil }
            if name == "info" { return Insecure.SHA1.hash(data: Data(bytes[keyEnd..<valueEnd])).map { String(format: "%02x", $0) }.joined() }
            position = valueEnd
        }
        return nil
    }

    // MARK: - Transport

    private static func authorized(_ path: String, key: String? = nil, query: [URLQueryItem] = []) throws -> URLRequest {
        guard let key = (key ?? self.key)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw APIError(detail: String(localized: "TorBox API key is not configured"), code: "NO_API_KEY")
        }
        var components = URLComponents(string: apiBase + path)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        return request
    }

    private static func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
            // An answer with no JSON is a page of a proxy
            let object = JSON.parse(String(decoding: data, as: UTF8.self)) as? [String: Any]
            let detail = (object?["detail"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (object?["error"] as? String)
            throw APIError(detail: detail ?? "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)", code: object?["error"] as? String)
        }
        return data
    }

    /// The envelope of an answer: `success` must be true.
    static func parse(_ data: Data) throws -> [String: Any] {
        guard let root = JSON.parse(String(decoding: data, as: UTF8.self)) as? [String: Any] else { throw APIError(detail: "TorBox API error") }
        guard root["success"] as? Bool == true else {
            let code = (root["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            throw APIError(detail: (root["detail"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? code ?? "TorBox API error", code: code)
        }
        return root
    }

    /// `abcd…1234`: a key is not shown whole on a TV.
    static func masked(_ key: String) -> String {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? "" : key.count <= 8 ? "••••" : "\(key.prefix(4))…\(key.suffix(4))"
    }
}
