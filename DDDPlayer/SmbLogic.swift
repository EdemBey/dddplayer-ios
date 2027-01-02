import Foundation

/// An SMB share address: server, share and path inside it ("/" separated).
struct SmbAddress: Hashable, Sendable {
    var host: String
    var port: Int?
    var share: String
    var path: String

    /// smb://host[:port]/share/folder
    var url: URL? {
        var components = URLComponents()
        components.scheme = "smb"
        components.host = host
        components.port = port
        components.path = "/" + ([share] + path.split(separator: "/").map(String.init)).joined(separator: "/")
        return components.url
    }
}

extension SmbAddress {
    /// The reverse of `url`: names with spaces, "#" and "%" come back as they were.
    init?(url: URL) {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard url.scheme?.lowercased() == "smb", let host = url.host(percentEncoded: false), let share = parts.first,
              (1...65535).contains(url.port ?? 445) else { return nil }
        self.init(host: host, port: url.port, share: share, path: parts.dropFirst().joined(separator: "/"))
    }
}

/// Pure SMB logic: address parsing, paths inside a share, subtitles next to a video.
enum SmbLogic {
    private static let subtitleExtensions: Set<String> = ["srt", "vtt", "ass", "ssa", "ttml", "dfxp"]

    /// smb://host[:port]/share/folder, \\host\share\folder or host/share/folder. Without a share it is nil.
    static func parseAddress(_ input: String) -> SmbAddress? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/")
        if text.lowercased().hasPrefix("smb://") { text = String(text.dropFirst("smb://".count)) }
        text = String(text.drop { $0 == "/" })
        let parts = text.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard parts.count >= 2 else { return nil }
        let hostPart = parts[0]
        var host = hostPart
        var port: Int?
        if let colon = hostPart.lastIndex(of: ":") {
            if let value = Int(hostPart[hostPart.index(after: colon)...]) {
                port = value
                host = String(hostPart[..<colon])
            }
        }
        // The SMB client crashes on a port that is not one
        guard !host.isEmpty, (1...65535).contains(port ?? 445) else { return nil }
        return SmbAddress(host: host, port: port, share: parts[1], path: parts.dropFirst(2).joined(separator: "/"))
    }

    /// smb://host[:port]/share/folder
    static func format(_ address: SmbAddress) -> String {
        let port = address.port.map { ":\($0)" } ?? ""
        let path = address.path.isEmpty ? "" : "/\(address.path)"
        return "smb://\(address.host)\(port)/\(address.share)\(path)"
    }

    /// `DOMAIN\user` in the field of the user is both, unless the domain has its own field filled.
    static func account(user: String, domain: String) -> (user: String, domain: String) {
        let user = user.trimmingCharacters(in: .whitespacesAndNewlines), domain = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = user.split(separator: "\\", maxSplits: 1).map(String.init)
        return domain.isEmpty && parts.count == 2 ? (parts[1], parts[0]) : (user, domain)
    }

    static func childPath(_ path: String, _ name: String) -> String {
        path.isEmpty ? name : "\(path)/\(name)"
    }

    static func parentPath(_ path: String) -> String {
        path.split(separator: "/").dropLast().joined(separator: "/")
    }

    /// Subtitles for a video among file names: movie.mkv -> movie.srt, movie.ru.srt.
    static func subtitlesFor(videoName: String, fileNames: [String]) -> [String] {
        let base = videoName.split(separator: ".", omittingEmptySubsequences: false).dropLast().joined(separator: ".")
        return fileNames.filter { name in
            let ext = name.split(separator: ".", omittingEmptySubsequences: false).last?.lowercased() ?? ""
            return subtitleExtensions.contains(ext) && name.lowercased().hasPrefix("\(base.lowercased()).")
        }.sorted { $0.lowercased() < $1.lowercased() }
    }

    /// "movie.ru.srt" of "movie" is "ru"; a file with no tag keeps its name.
    static func subtitleTag(_ file: String, base: String) -> String {
        let tag = String((file as NSString).deletingPathExtension.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return tag.isEmpty ? file : tag
    }
}
