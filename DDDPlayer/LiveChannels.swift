import CryptoKit
import Foundation
import SwiftUI

/// The channels of an M3U list: the next one round the list, and the one the list started from last time.
enum LiveChannels {
    private static let key = "last_channels", limit = 100

    static func wrapped(_ index: Int, _ step: Int, count: Int) -> Int { ((index + step) % count + count) % count }

    /// A list is known by its links: the same list from another place is the same list.
    static func listKey(_ urls: [String]) -> String {
        SHA256.hash(data: Data(urls.joined(separator: "\n").utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func remember(_ url: String, in urls: [String], defaults: UserDefaults = .standard) {
        var all = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        all[listKey(urls)] = url
        // shortcut: over the limit any old ones go, not the oldest; keep dates if lists vanish too early
        for old in all.keys.filter({ $0 != listKey(urls) }).prefix(max(0, all.count - limit)) { all[old] = nil }
        defaults.set(all, forKey: key)
    }

    /// The place in the list of the channel that played last, restored only by its exact link.
    static func last(in urls: [String], defaults: UserDefaults = .standard) -> Int? {
        (defaults.dictionary(forKey: key) as? [String: String])?[listKey(urls)].flatMap { urls.firstIndex(of: $0) }
    }
}

/// "LIVE" next to the time; the dot is red at the live edge and grey when the viewer is behind it.
struct LiveBadge: View {
    let isAtEdge: Bool

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(isAtEdge ? Color.red : Color.gray).frame(width: 8, height: 8)
            Text("LIVE").bold()
        }
        .accessibilityElement(children: .combine)
    }
}
