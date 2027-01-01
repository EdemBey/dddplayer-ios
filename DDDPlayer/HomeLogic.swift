import Foundation

/// Pure start screen logic: history and labels.
enum HomeLogic {
    static let maxHistory = 30

    /// "41:20" or "1:52:00" from seconds.
    static func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = total % 3600 / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// History caption: "41:20 / 1:52:00", empty for live or the start of a video.
    static func progressLabel(position: Double, duration: Double) -> String {
        if position <= 0 { return "" }
        if duration <= 0 { return formatTime(position) }
        return "\(formatTime(position)) / \(formatTime(duration))"
    }

    /// History source for a media server folder: server description address and folder id.
    static func dlnaSource(serverLocation: String, objectId: String) -> String {
        "\(serverLocation)\n\(objectId)"
    }

    static func parseDlnaSource(_ source: String) -> (location: String, objectId: String)? {
        let parts = source.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard let location = parts.first.map(String.init), !location.isEmpty,
              parts.count > 1, !parts[1].isEmpty else { return nil }
        return (location, String(parts[1]))
    }

    private static let schemePrefix = try! NSRegularExpression(pattern: "^(?:[a-zA-Z][a-zA-Z0-9+.-]*://|(?i:magnet|content|file):)")

    /// Adds http:// to an address without a scheme, trimming spaces.
    static func normalizeStreamUrl(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        return schemePrefix.firstMatch(in: trimmed, range: range) != nil ? trimmed : "http://\(trimmed)"
    }

    /// Default name of a single network stream: the file name in the path or the host.
    static func defaultStreamTitle(_ url: String) -> String {
        guard let components = URLComponents(string: url) else { return url }
        let last = components.path.split(separator: "/").last.map(String.init)
        if let last, !last.isEmpty { return last }
        if let host = components.host, !host.isEmpty { return host }
        return url
    }

    /// Default name of a playlist link: the host or the file name.
    static func defaultPlaylistName(_ url: String) -> String {
        guard let components = URLComponents(string: url) else { return url }
        if let host = components.host, !host.isEmpty { return host }
        let last = components.path.split(separator: "/").last.map(String.init)
        if let last, !last.isEmpty { return last }
        return url
    }

    /// "Русский (Russian)" or "System Default" for the language pickers.
    static func languageName(_ code: String) -> String {
        switch code {
        case "system": return String(localized: "System Default")
        case "device": return String(localized: "Device languages")
        case "", "und": return code == "und" ? String(localized: "Unknown") : String(localized: "Default (from file)")
        default:
            let locale = Locale(identifier: code)
            let native = locale.localizedString(forIdentifier: code).map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? code
            let english = Locale(identifier: "en").localizedString(forIdentifier: code).map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? code
            return native.caseInsensitiveCompare(english) == .orderedSame ? native : "\(native) (\(english))"
        }
    }
}
