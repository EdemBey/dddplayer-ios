import SwiftUI

/// A release of the player. The app cannot install itself: SideStore, AltStore or LiveContainer takes the IPA.
struct Release: Equatable {
    let version: String
    let changes: String
    let ipa: URL

    static let page = URL(string: "https://github.com/EdemBey/dddplayer-ios/releases/latest")!
    /// The source for SideStore and AltStore, made by scripts/altstore-source.py
    static let source = URL(string: "https://github.com/EdemBey/dddplayer-ios/releases/latest/download/apps.json")!

    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// The newest release when it is newer than `version`.
    static func newer(than version: String, in source: Data) throws -> Release? {
        struct Source: Decodable {
            struct App: Decodable { let versions: [Version] }
            struct Version: Decodable { let version: String, localizedDescription: String?, downloadURL: URL }
            let apps: [App]
        }
        guard let last = try JSONDecoder().decode(Source.self, from: source).apps.first?.versions.first,
              last.downloadURL.scheme == "https",
              last.version.compare(version, options: .numeric) == .orderedDescending else { return nil }
        return Release(version: last.version, changes: last.localizedDescription ?? "", ipa: last.downloadURL)
    }

    static func check() async throws -> Release? {
        let request = URLRequest(url: source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try newer(than: current, in: data)
    }

    #if os(iOS)
    static var isInLiveContainer: Bool { getenv("LC_HOME_PATH") != nil }

    /// The links which install `ipa`, the best first.
    static func installers(of ipa: URL, inLiveContainer: Bool) -> [URL] {
        links(inLiveContainer ? ["livecontainer"] : ["sidestore", "altstore-classic", "altstore"], "install", ipa)
    }

    static func links(_ schemes: [String], _ action: String, _ target: URL) -> [URL] {
        schemes.compactMap {
            var link = URLComponents()
            (link.scheme, link.host, link.queryItems) = ($0, action, [URLQueryItem(name: "url", value: target.absoluteString)])
            return link.url
        }
    }

    /// Opens the first link some app takes, otherwise the page of the release.
    @MainActor static func open(_ links: [URL]) async {
        for link in links + [page] where await UIApplication.shared.open(link) { return }
    }
    #endif
}

private struct UpdateOffer: ViewModifier {
    @Binding var release: Release?
    @AppStorage("update_declined") private var declined = ""

    func body(content: Content) -> some View {
        content.alert("Version \(release?.version ?? "") is out", isPresented: Binding(
            get: { release != nil }, set: { if !$0 { release = nil } }
        ), presenting: release) { release in
            #if os(iOS)
            Button("Update") {
                // LiveContainer asks to restart it first; then «+» takes the link from the clipboard
                if Release.isInLiveContainer { UIPasteboard.general.url = release.ipa }
                Task { await Release.open(Release.installers(of: release.ipa, inLiveContainer: Release.isInLiveContainer)) }
            }
            Button("Later", role: .cancel) { declined = release.version }
            #else
            Button("OK", role: .cancel) { declined = release.version }
            #endif
        } message: { release in
            #if os(iOS)
            if Release.isInLiveContainer {
                Text("If LiveContainer asks to restart, open it again and install from the link: it is in the clipboard.")
            } else {
                Text(verbatim: release.changes)
            }
            #else
            Text("Apple TV cannot install it by itself. Install the tvOS file from the computer, as the first time: \(Release.page.absoluteString)")
            #endif
        }
    }
}

extension View {
    func updateOffer(_ release: Binding<Release?>) -> some View { modifier(UpdateOffer(release: release)) }
}

/// The row of the settings.
struct UpdateRow: View {
    @State private var release: Release?
    @State private var status: LocalizedStringKey?
    @State private var isChecking = false

    var body: some View {
        Button {
            isChecking = true
            status = nil
            Task {
                do {
                    release = try await Release.check()
                    if release == nil { status = "You have the latest version" }
                } catch { status = "Could not check for updates" }
                isChecking = false
            }
        } label: {
            LabeledContent("Check for updates") {
                if isChecking { ProgressView() } else if let status { Text(status) }
            }
        }
        .disabled(isChecking)
        .updateOffer($release)
        #if os(iOS)
        if !Release.isInLiveContainer {
            Button("Add to SideStore") { Task { await Release.open(Release.links(["sidestore", "altstore-classic", "altstore"], "source", Release.source)) } }
        }
        #endif
    }
}
