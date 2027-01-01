import Foundation

/// Pure parts of the Alloha helper (a Swift port of server/alloha-sign.mjs and the signing bits of alloha.mjs).
enum AllohaSign {
    static let yb = "e25a003f3c581b3202043118d9aa32bbfbfe66857bdae8a4d6d0334092cd99ad"
    static let qualities = ["360", "480", "720", "1080", "1440", "2160"]

    // app.js YX/Yg: the viewport fingerprint that goes into the Borth header.
    static func borthFor(_ viewport: String) -> String {
        yb + "|" + shuffle(weave(weave(Array(viewport), bitLength, false), trailingZeros, true))
    }

    private static func shuffle(_ s: [Character]) -> String {
        let n = s.count
        if n <= 1 { return String(s) }
        var p = max(2, n + 1)
        while !isPrime(p) { p += 1 }
        var used = [Bool](repeating: false, count: n)
        var order: [Int] = []
        var cur = 0
        while order.count < n {
            cur = (cur + 2) % p
            if cur < n && !used[cur] { order.append(cur); used[cur] = true }
        }
        var out = [Character](repeating: " ", count: n)
        for (i, pos) in order.enumerated() { out[pos] = s[i] }
        return String(out)
    }

    private static func isPrime(_ n: Int) -> Bool {
        if n < 2 { return false }
        if n % 2 == 0 { return n == 2 }
        var d = 3
        while d * d <= n { if n % d == 0 { return false }; d += 2 }
        return true
    }

    private static func weave(_ s: [Character], _ groupOf: (Int, Int) -> Int, _ up: Bool) -> [Character] {
        let n = s.count
        if n <= 1 { return s }
        var k = 0
        while (1 << k) < n { k += 1 }
        var cnt = [Int](repeating: 0, count: k + 1)
        for i in 0..<n { cnt[groupOf(i, k)] += 1 }
        var parts = [[Character]](repeating: [], count: k + 1)
        var pos = 0
        for step in 0...k {
            let g = up ? step : k - step
            parts[g] = Array(s[pos..<(pos + cnt[g])])
            pos += cnt[g]
        }
        var idx = [Int](repeating: 0, count: k + 1)
        var out = [Character](repeating: " ", count: n)
        for i in 0..<n {
            let g = groupOf(i, k)
            out[i] = parts[g][idx[g]]
            idx[g] += 1
        }
        return out
    }

    private static func bitLength(_ c: Int, _ k: Int) -> Int {
        var m = 0
        var x = c
        while x > 0 { m += 1; x >>= 1 }
        return m
    }

    private static func trailingZeros(_ c: Int, _ k: Int) -> Int {
        if c == 0 { return k }
        var m = 0
        var x = c
        while x & 1 == 0 { m += 1; x >>= 1 }
        return m
    }

    // MARK: - Signing and parsing

    static func bareLabel(_ s: String?) -> String {
        guard let s else { return "" }
        guard let r = s.range(of: #"\s+\d+$"#, options: .regularExpression) else { return s }
        return String(s[..<r.lowerBound])
    }

    static func skipsOf(_ skipTime: String?) -> AllohaSkips {
        var out = AllohaSkips(intro: [], credits: [])
        guard let skipTime, !skipTime.isEmpty else { return out }
        let parts = skipTime.split(separator: ",", omittingEmptySubsequences: false).prefix(2)
        for (i, part) in parts.enumerated() {
            let nums = part.split(separator: "-", omittingEmptySubsequences: false).map { Double($0) ?? 0 }
            guard nums.count >= 2, nums[0] >= 0, nums[1] > nums[0] else { continue }
            let mark = AllohaSkipMark(start_ms: Int(nums[0] * 1000), end_ms: Int(nums[1] * 1000))
            if i == 0 { out.intro.append(mark) } else { out.credits.append(mark) }
        }
        return out
    }

    static func numberSame(_ sources: [AllohaSource]) -> [AllohaSource] {
        var seen: [String: Int] = [:]
        return sources.map { source in
            guard let label = source.label else { return source }
            let n = (seen[label] ?? 0) + 1
            seen[label] = n
            return n > 1 ? source.renamed(label + " \(n)") : source
        }
    }

    static func sourceFor(_ info: AllohaEpisode, _ src: String) -> AllohaSource? {
        let sources = info.sources
        let raw = queryParam(src, "audio")
        if let raw, !raw.isEmpty {
            if let hit = sources.first(where: { $0.label == raw }) { return hit }
            let bare = bareLabel(raw)
            if let hit = sources.first(where: { $0.label != nil && bareLabel($0.label) == bare }) { return hit }
        }
        return sources.first(where: { $0.isDefault }) ?? sources.first
    }

    static func pickQuality(_ qualities: [String: String], _ want: String) throws -> String {
        let have = AllohaSign.qualities.filter { qualities[$0] != nil }
        guard !have.isEmpty else { throw AllohaError("no qualities") }
        let w = Double(want) ?? 0
        let below = have.filter { (Double($0) ?? 0) <= w }
        return below.last ?? have[0]
    }

    /// One key per episode; cache-busting params are ignored.
    static func episodeKey(_ src: String) -> String {
        guard let u = URLComponents(string: src), let host = u.host else { return src }
        let fields = ["token_movie", "token", "id", "translation", "season", "episode"]
        var items: [String: String] = [:]
        for item in u.queryItems ?? [] { if items[item.name] == nil { items[item.name] = item.value ?? "" } }
        let query = fields.map { "\($0)=\(items[$0] ?? "")" }.joined(separator: "&")
        return host + u.path + "?" + query
    }

    static func originOf(_ src: String) -> String {
        guard let u = URLComponents(string: src), let scheme = u.scheme?.lowercased(), let host = u.host?.lowercased() else { return "" }
        let port = u.port.flatMap { ($0 == 443 && scheme == "https") || ($0 == 80 && scheme == "http") ? nil : $0 }
        return scheme + "://" + host + (port.map { ":\($0)" } ?? "")
    }

    static func queryParam(_ url: String, _ name: String) -> String? {
        guard let u = URLComponents(string: url) else { return nil }
        return u.queryItems?.first(where: { $0.name == name })?.value
    }

    static func resolve(_ ref: String, _ base: String) -> String {
        guard let baseURL = URL(string: base), let url = URL(string: ref, relativeTo: baseURL) else { return ref }
        return url.absoluteURL.absoluteString
    }

    /// encodeURIComponent: keeps A-Z a-z 0-9 - _ . ! ~ * ' ( )
    static func encode(_ s: String) -> String {
        var out = ""
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
        for byte in s.utf8 {
            if byte < 128, let scalar = UnicodeScalar(Int(byte)), allowed.contains(scalar) {
                out.append(Character(scalar))
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    /// application/x-www-form-urlencoded: what URLSearchParams puts in a body.
    static func formEncode(_ s: String) -> String {
        var out = ""
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789*-._")
        for byte in s.utf8 {
            if byte == 32 { out += "+" }
            else if byte < 128, let scalar = UnicodeScalar(Int(byte)), allowed.contains(scalar) { out.append(Character(scalar)) }
            else { out += String(format: "%%%02X", byte) }
        }
        return out
    }

    static func dirOf(_ url: String) -> String {
        guard let at = url.lastIndex(of: "/") else { return url }
        return String(url[...at])
    }

    /// Rewrites every URI in an HLS playlist. Segments carry their start second and their number, tags and variants do not.
    static func mapPlaylist(_ text: String, _ playlistUrl: String, _ proxy: (String, Double?, Int) -> String) -> String {
        var start = 0.0
        var dur: Double? = nil
        var n = 0
        var lines: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(line)
            let l = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if l.isEmpty { lines.append(line); continue }
            if l.hasPrefix("#EXTINF:") {
                let head = l.dropFirst(8).split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
                dur = Double(head) ?? 0
            }
            if l.hasPrefix("#") {
                lines.append(mapTagURIs(line) { proxy(resolve($0, playlistUrl), nil, 0) })
                continue
            }
            let out = proxy(resolve(l, playlistUrl), dur == nil ? nil : start, n)
            if let d = dur { start += d; dur = nil; n += 1 }
            lines.append(out)
        }
        return lines.joined(separator: "\n")
    }

    /// Where the viewer is, by the segments his player asks for: they follow one another. What asks for a segment here and there
    /// (DDD's pictures for seeking) is not him: reported as his place, it had him jump all over the episode, and the CDN blocked
    /// the session.
    final class Place {
        private var last = -1
        private var apart: [Int] = [] // the last ones that did not follow: a seek, once the next one follows it

        /// A segment was served: its number in the playlist. Whether it is the viewer's.
        func served(_ n: Int) -> Bool {
            if n == last { return false } // asked again
            if last >= 0 && n != last + 1 && !apart.contains(n - 1) {
                apart = Array((apart + [n]).suffix(3))
                return false
            }
            last = n
            return true
        }
    }

    /// Replaces every URI="..." attribute of an HLS tag.
    static func mapTagURIs(_ line: String, _ transform: (String) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "URI=\"([^\"]+)\"") else { return line }
        let ns = line as NSString
        let matches = regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return line }
        var out = ""
        var pos = 0
        for m in matches {
            let r = m.range
            out += ns.substring(with: NSRange(location: pos, length: r.location - pos))
            let uri = ns.substring(with: m.range(at: 1))
            out += "URI=\"\(transform(uri))\""
            pos = r.location + r.length
        }
        out += ns.substring(from: pos)
        return out
    }

}

struct AllohaSkipMark: Codable, Equatable {
    let start_ms: Int
    let end_ms: Int
}

struct AllohaSkips: Codable, Equatable {
    var intro: [AllohaSkipMark]
    var credits: [AllohaSkipMark]
}

struct AllohaSubtitle: Equatable {
    let label: String
    let isDefault: Bool
    let src: String
}

/// One voice track of an episode. A class: sourceFor returns the same object that the voiceovers list marks selected.
final class AllohaSource {
    let label: String?
    let audioId: String?
    let isDefault: Bool
    let qualities: [String: String]

    init(label: String?, audioId: String?, isDefault: Bool, qualities: [String: String]) {
        self.label = label
        self.audioId = audioId
        self.isDefault = isDefault
        self.qualities = qualities
    }

    func renamed(_ label: String) -> AllohaSource {
        AllohaSource(label: label, audioId: audioId, isDefault: isDefault, qualities: qualities)
    }
}

struct AllohaError: Error, LocalizedError {
    let message: String
    var until: Double?

    init(_ message: String, until: Double? = nil) {
        self.message = message
        self.until = until
    }

    var errorDescription: String? { message }
}
