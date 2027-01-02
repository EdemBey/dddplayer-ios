import Foundation

/// Small JSON answers of a site that a playlist points at: the qualities and the voiceovers of an episode,
/// the skip segments. Lampa hands over the addresses only (UrlQualityLoader.kt of the Android player).
enum SiteAPI {
    static let maxBytes = 2 * 1024 * 1024

    /// The answer as text, nil on any failure. A link to the video itself by mistake must not be read into memory whole.
    static func fetch(_ link: String, headers: [String: String] = [:]) async -> String? {
        guard Playlist.isWeb(link), let url = URL(string: link) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode, http.expectedContentLength <= maxBytes else { return nil }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes { return nil }
            }
            return String(decoding: data, as: UTF8.self)
        } catch { return nil }
    }

    // MARK: - Qualities

    // The order of the online_mod plugin's providers: the first ones are the fastest
    private static let providers = ["dzen", "allvideo", "vk", "ok", "plvideo", "sibnet", "myvi", "ustore", "mail", "youtube"]

    /// The qualities an episode's descriptor lists: providers by speed, every signed link kept (a CDN may pick the variant
    /// by the signature), a quality name once, the faster provider wins. The links are made absolute against the descriptor's origin.
    static func qualities(descriptor: String, body: String) -> [Playlist.Quality] {
        guard let root = object(in: body), let sources = ((root["data"] as? [String: Any]) ?? root)["sources"] as? [[String: Any]] else { return [] }
        let components = URLComponents(string: descriptor)
        let origin = components?.host.map { "\(components?.scheme ?? "https")://\($0)\(components?.port.map { ":\($0)" } ?? "")" } ?? ""
        let candidates = sources.compactMap { source -> (name: String, url: String, rank: Int, weight: Int)? in
            guard let src = [source["src"], source["file"]].lazy.compactMap({ $0 as? String }).first(where: { !$0.isBlank }) else { return nil }
            let url = src.hasPrefix("//") ? "https:" + src : src.hasPrefix("/") ? origin + src : Playlist.isWeb(src) ? src : origin + "/" + src
            guard Playlist.isWeb(url) else { return nil }
            let name = (source["quality"] as? String).flatMap { $0.isBlank ? nil : $0 } ?? "auto"
            let provider = (source["provider"] as? String ?? "").lowercased()
            let rank = providers.firstIndex { provider.contains($0) } ?? providers.count
            return (name, url, rank, Int(name.prefix { $0.isNumber }) ?? 0)
        }
        var files = Set<String>(), covered = Set<String>()
        return candidates.enumerated()
            .sorted { ($0.element.rank, -$0.element.weight, $0.offset) < ($1.element.rank, -$1.element.weight, $1.offset) }
            .compactMap { _, candidate in
                files.insert(candidate.url).inserted && covered.insert(candidate.name).inserted ? Playlist.Quality(name: candidate.name, url: candidate.url) : nil
            }
    }

    /// {"voiceovers":[{"id":"..","name":"..","selected":true,"url":"https://..","qualities":[{"name":"1080p","url":"https://.."}]}]}
    /// An entry with no name or no web link is dropped; with no `id` the name is it.
    static func voiceovers(_ body: String) -> [Playlist.Voiceover] {
        (object(in: body)?["voiceovers"] as? [Any] ?? []).compactMap { item in
            guard let entry = item as? [String: Any], let name = entry["name"] as? String, !name.isBlank,
                  let url = entry["url"] as? String, Playlist.isWeb(url) else { return nil }
            let id = (entry["id"] as? String).flatMap { $0.isBlank ? nil : $0 } ?? name
            let qualities = (entry["qualities"] as? [Any] ?? []).compactMap { quality -> Playlist.Quality? in
                guard let quality = quality as? [String: Any], let name = quality["name"] as? String, !name.isBlank,
                      let url = quality["url"] as? String, Playlist.isWeb(url) else { return nil }
                return Playlist.Quality(name: name, url: url)
            }
            return Playlist.Voiceover(id: id, name: name, url: url, selected: entry["selected"] as? Bool ?? false, qualities: qualities)
        }
    }

    /// The object between the first "{" and the last "}": a site may wrap it.
    private static func object(in body: String) -> [String: Any]? {
        guard let start = body.firstIndex(of: "{"), let end = body.lastIndex(of: "}"), start < end else { return nil }
        return JSON.parse(String(body[start...end])) as? [String: Any]
    }
}

private extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
