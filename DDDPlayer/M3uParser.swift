import Foundation

/// An entry of an M3U/IPTV list.
struct M3uItem: Equatable, Identifiable {
    var url: String
    var title: String?
    var poster: URL?
    var group: String?
    var headers: [String: String]
    /// The list gives no length (-1) and the link is not one of a video file.
    var isLive = false
    var id: String { url + "\u{0}" + (title ?? "") }
}

/// M3U playlists (IPTV and file lists). HLS playlists (any `#EXT-X-` tag) are not channel lists.
enum M3uParser {
    private static let attrRegex = try! NSRegularExpression(pattern: #"([a-zA-Z0-9_-]+)=((?:"[^"]*")|(?:[^\s,]+))"#)

    /// The server answer may be the video or audio itself; M3U lists are often served as `audio/x-mpegurl`.
    static func isMediaContentType(_ contentType: String?) -> Bool {
        let type = contentType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        if type.contains("mpegurl") { return false }
        return type.hasPrefix("video/") || type.hasPrefix("audio/")
    }

    /// A link that may be a list, by its ending as in the Android player; any other is a video, with no extra request.
    static func mayBeList(_ url: URL) -> Bool {
        Playlist.isWeb(url.absoluteString) && FileBrowserLogic.isPlaylist(url.lastPathComponent)
    }

    /// The text at the address; nil if it is a video or a stream without an end.
    static func download(_ url: URL, limit: Int = 32_000_000) async throws -> String? {
        let (bytes, response) = try await URLSession.shared.bytes(from: url)
        defer { bytes.task.cancel() }
        guard (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { throw URLError(.badServerResponse) }
        guard !isMediaContentType(response.mimeType), response.expectedContentLength <= Int64(limit) else { return nil }
        var data = Data()
        for try await byte in bytes {
            // No text has a zero byte, a video has one near its start
            if byte == 0 || data.count >= limit { return nil }
            data.append(byte)
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The lines without the mark some editors put at the start of a file (U+FEFF).
    private static func lines(_ content: String) -> [Substring] {
        content.drop { $0 == "\u{FEFF}" }.split(whereSeparator: \.isNewline)
    }

    /// True for an M3U playlist with items (`#EXTINF`), not HLS.
    static func isPlaylist(_ content: String) -> Bool {
        var hasExtInf = false
        for raw in lines(content) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.lowercased().hasPrefix("#ext-x-") { return false }
            if line.lowercased().hasPrefix("#extinf") { hasExtInf = true }
        }
        return hasExtInf
    }

    /// A plain list of links has no `#EXTINF`; an HLS playlist has its own tags.
    static func isList(_ content: String) -> Bool {
        if isPlaylist(content) { return true }
        let links = lines(content).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.hasPrefix("#") && !$0.isEmpty }
        return !content.lowercased().contains("#ext-x-") && !links.isEmpty && links.allSatisfy(Playlist.isWeb)
    }

    static func parse(_ content: String, baseURL: URL?, parentHeaders: [String: String] = [:]) -> [M3uItem] {
        var items: [M3uItem] = []
        var title: String?
        var poster: URL?
        var group: String?
        var defGroup: String?
        var headers: [String: String] = [:]
        var hasNoLength = false

        for raw in lines(content) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let lower = line.lowercased()
            if lower.hasPrefix("#extgrp") {
                let value = afterColon(line).trimmingCharacters(in: .whitespaces)
                defGroup = value.isEmpty ? nil : value
            } else if lower.hasPrefix("#extinf") {
                let (attrs, name) = splitExtInf(afterColon(line))
                hasNoLength = attrs.trimmingCharacters(in: .whitespaces).hasPrefix("-1")
                title = name.isEmpty ? nil : name
                let ns = attrs as NSString
                for match in attrRegex.matches(in: attrs, range: NSRange(location: 0, length: ns.length)) {
                    let key = ns.substring(with: match.range(at: 1)).lowercased()
                    let value = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    switch key {
                    case "tvg-logo", "logo":
                        if !value.trimmingCharacters(in: .whitespaces).isEmpty { poster = URL(string: value) }
                    case "group-title":
                        group = value.trimmingCharacters(in: .whitespaces).isEmpty ? nil : value
                    default: break
                    }
                }
            } else if lower.hasPrefix("#extvlcopt") {
                parseVlcOpt(afterColon(line).trimmingCharacters(in: .whitespaces), into: &headers)
            } else if lower.hasPrefix("#exthttp") {
                parseExtHttp(afterColon(line).trimmingCharacters(in: .whitespaces), into: &headers)
            } else if !line.hasPrefix("#") {
                let resolved = URL(string: line, relativeTo: baseURL)?.absoluteURL.absoluteString ?? line
                items.append(M3uItem(
                    url: resolved,
                    title: title,
                    poster: poster,
                    group: group ?? defGroup,
                    headers: parentHeaders.merging(headers) { $1 },
                    // A .ts is a channel more often than a file
                    isLive: hasNoLength && (!FileBrowserLogic.isVideo(URL(string: resolved)?.path ?? "") || URL(string: resolved)?.pathExtension.lowercased() == "ts")
                ))
                title = nil
                poster = nil
                group = nil
                headers = [:]
                hasNoLength = false
            }
        }
        return items
    }

    private static func afterColon(_ line: String) -> String {
        guard let index = line.firstIndex(of: ":") else { return "" }
        return String(line[line.index(after: index)...])
    }

    /// Splits the text after `#EXTINF:` into attributes and the title (everything after the first comma outside quotes).
    private static func splitExtInf(_ value: String) -> (String, String) {
        var inQuotes = false
        for index in value.indices {
            let char = value[index]
            if char == "\"" { inQuotes.toggle() }
            else if char == ",", !inQuotes {
                return (String(value[..<index]), String(value[value.index(after: index)...]).trimmingCharacters(in: .whitespaces))
            }
        }
        return (value, "")
    }

    private static func parseVlcOpt(_ opt: String, into headers: inout [String: String]) {
        guard let eq = opt.firstIndex(of: "=") else { return }
        let key = String(opt[..<eq]).lowercased()
        let value = String(opt[opt.index(after: eq)...])
        guard !value.isEmpty else { return }
        switch key {
        case "http-user-agent": headers["User-Agent"] = value
        case "http-referrer", "http-referer": headers["Referer"] = value
        case "http-cookie": headers["Cookie"] = value
        default: break
        }
    }

    private static func parseExtHttp(_ json: String, into headers: inout [String: String]) {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        for (key, value) in object {
            if let string = value as? String { headers[key] = string }
        }
    }
}
