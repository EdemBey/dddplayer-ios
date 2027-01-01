import Foundation
import Testing
@testable import DDDPlayer

@Test func newerReleaseIsOffered() throws {
    func source(_ version: String, _ link: String = "https://a.com/x.ipa") -> Data {
        Data(#"{"apps":[{"name":"DDD Player","versions":[{"version":"\#(version)","localizedDescription":"New","downloadURL":"\#(link)","size":1}]}]}"#.utf8)
    }
    #expect(try Release.newer(than: "0.4.9", in: source("0.4.10"))?.version == "0.4.10", "numbers, not letters")
    #expect(try Release.newer(than: "0.4.10", in: source("0.4.9")) == nil)
    #expect(try Release.newer(than: "0.5.0", in: source("0.5.0")) == nil)
    #expect(try Release.newer(than: "0.1", in: source("0.5.0", "file:///x.ipa")) == nil)
    #expect(try Release.newer(than: "0.1", in: Data(#"{"apps":[]}"#.utf8)) == nil)
    #expect(throws: (any Error).self) { try Release.newer(than: "0.1", in: Data("<html>".utf8)) }
}

#if os(iOS)
@Test func installerLinks() throws {
    let ipa = try #require(URL(string: "https://a.com/v1/x.ipa?a=1&b=2"))
    #expect(Release.installers(of: ipa, inLiveContainer: true).map(\.scheme) == ["livecontainer"])
    let link = try #require(Release.installers(of: ipa, inLiveContainer: false).first)
    #expect(link.scheme == "sidestore" && link.host == "install")
    #expect(URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == ipa.absoluteString, "the link survives the packing")
}
#endif

/// The server's own test (server/plugins.test.mjs)
@Test func pluginsFromTheSite() async throws {
    final class Site: @unchecked Sendable {
        var answer: Plugins.Answer?
        var asks = 0, etag: String?, delay = Duration.zero
    }
    let end = "window.lx_ultra_done = true;\n}\n", site = Site()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let plugins = Plugins(folder: folder, wait: .milliseconds(300)) { request in
        site.asks += 1
        site.etag = request.value(forHTTPHeaderField: "If-None-Match")
        try await Task.sleep(for: site.delay)
        guard let answer = site.answer else { throw URLError(.timedOut) }
        return answer
    }
    var now = Date()
    func ask() async -> String? { await plugins.newest(now: now).map { String(decoding: $0, as: UTF8.self) } }
    func later() { now += 660 }

    #expect(await ask() == nil, "blocked: the bundled copy")
    _ = await ask()
    #expect(site.asks == 1, "not asked again at once")
    later(); site.answer = (200, "", Data("<html>a provider's page</html>".utf8))
    #expect(await ask() == nil, "not our file")
    later(); site.answer = (200, "\"1\"", Data(("A;\n" + end).utf8)); site.delay = .seconds(1)
    #expect(await ask() == nil, "slow: the page is not kept waiting")
    try await Task.sleep(for: .seconds(2))
    #expect(await ask() == "A;\n" + end, "and it is there for the next one")
    later(); site.answer = (304, "", Data()); site.delay = .zero
    #expect(await ask() == "A;\n" + end)
    #expect(site.etag == "\"1\"")
    later(); site.answer = (200, "\"2\"", Data("B;".utf8))
    #expect(await ask() == "A;\n" + end, "cut short: the last whole one")
    #expect(await Plugins(folder: folder, get: { _ in throw URLError(.timedOut) }).newest() != nil, "kept between the starts")
}

@Test func bundledPluginsAreWhole() throws {
    let file = try #require(LocalServer.webRoot).appendingPathComponent("ultra.js")
    #expect(try String(contentsOf: file, encoding: .utf8).hasSuffix("window.lx_ultra_done = true;\n}\n"))
}
