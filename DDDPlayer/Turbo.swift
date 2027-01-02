import Foundation

/// Turbo (obrut.show) for online_mod, a port of server/turbo.mjs. The embed page carries the whole playlist, but obrut gives
/// it only after a "confirm you are human" checkbox and to the client that holds its cookie. So the page of the checkbox
/// goes through this server: the user ticks it in Lampa (on Apple TV on the phone), and the cookie stays here.
actor Turbo {
    static let shared = Turbo()

    struct Cookie: Codable, Equatable {
        var value: String
        var expires: Date?
        var isAlive: Bool { expires.map { $0 > Date() } ?? true }
    }

    private struct State: Codable {
        var host = ""
        var cookies: [String: Cookie] = [:]
        /// Of the browser that ticked the box: obrut wants it back.
        var agent = "Mozilla/5.0"
        var approved = false
    }

    private static let key = "turboState"
    private static let parent = "https://on.kinohub.vip/" // the site kinobox's links are issued to
    private static let approval = "wd_approval"

    private var state: State {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(state), forKey: Turbo.key) }
    }
    private var checkEnds: Date?
    private var closing: Task<Void, Never>?
    private var kept: (embed: String, file: [[String: Any]], time: Date)?

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }()

    private init() {
        state = UserDefaults.standard.data(forKey: Turbo.key).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    private var isApproved: Bool { state.approved && state.cookies[Turbo.approval]?.isAlive != false }
    private var checkIsOpen: Bool { checkEnds.map { $0 > Date() } ?? false }

    /// The page of the checkbox has addresses of its own, which are closed when it is not needed.
    private func openCheck(for time: TimeInterval) {
        checkEnds = Date().addingTimeInterval(time)
        closing = closing ?? Task {
            while let left = checkEnds?.timeIntervalSinceNow, left > 0 { try? await Task.sleep(for: .seconds(left)) }
            LocalServer.shared.closeCheck()
            closing = nil
        }
    }

    /// After the log of the player, which shares the addresses.
    func closeCheckWhenIdle() {
        if !checkIsOpen { LocalServer.shared.closeCheck() }
    }

    // MARK: - Routes

    /// The page of the checkbox and its scripts, on the addresses of `LocalServer.openCheck`.
    func check(method: String, path: String, target: String, headers: [String: String], body: Data) async -> HTTPReply {
        guard checkIsOpen, ["/embed/", "/include/", "/build/"].contains(where: path.hasPrefix) else { return HTTPReply(status: 404) }
        do {
            return try await check(method, target, headers, body)
        } catch {
            print("turbo: \(path) \(error.localizedDescription)")
            return HTTPReply(status: 502)
        }
    }

    /// nil when the path is not one of Turbo's. `target` is the path as it was sent.
    func route(path: String, target: String, params: [String: String], headers: [String: String],
               base: String) async -> HTTPReply? {
        guard path.hasPrefix("/turbo/") else { return nil }
        // Any site open in a browser can ask this address, also by a picture, a frame or a name of its own
        guard headers["origin"] ?? base == base, headers["sec-fetch-site"] != "cross-site",
              "http://" + (headers["host"] ?? "") == base else { return Turbo.json(403, ["error": "unknown site"]) }
        do {
            switch path {
            case "/turbo/playlist":
                guard let embed = Turbo.embed(params["url"]) else { return Turbo.json(400, ["error": "not a turbo url"]) }
                guard let file = try await playlist(embed) else { return Turbo.json(200, ["verify": true]) }
                return Turbo.json(200, ["file": file])
            case "/turbo/verify":
                guard let embed = Turbo.embed(params["url"]), let host = embed.host() else {
                    return Turbo.json(400, ["error": "not a turbo url"])
                }
                state.host = host
                // Not on the address of Lampa: the scripts of the page would get at its keys and at the app
                guard let address = LocalServer.shared.openCheck(at: "127.0.0.1") else { throw AllohaError("no port") }
                openCheck(for: 10 * 60)
                return HTTPReply(status: 302, headers: ["Location": address + Turbo.local(embed.absoluteString)])
            case "/turbo/lan":
                // Apple TV: a remote cannot tick a box, so the code on the screen opens the same page on the phone
                guard checkIsOpen, let embed = Turbo.embed(params["url"]),
                      let host = DlnaClient.localAddresses().first(where: { !$0.hasPrefix("169.254.") }),
                      let address = LocalServer.shared.openCheck(at: host) else { return Turbo.json(404, ["error": "no network"]) }
                return Turbo.json(200, ["url": address + Turbo.local(embed.absoluteString)])
            case "/turbo/status":
                // Lampa asks while its window is open
                if checkIsOpen, !isApproved { openCheck(for: 10 * 60) }
                return Turbo.json(200, ["approved": isApproved])
            case "/turbo/stream":
                return Turbo.json(200, ["url": Turbo.proxied(try await cdnLink(params["u"]), base: base)])
            case "/turbo/stream.m3u8":
                return try await cdn(try await cdnLink(params["u"]), headers, base, isPlaylist: true)
            case "/turbo/voiceovers":
                guard let embed = Turbo.embed(params["e"]), let season = params["s"].flatMap({ Int($0) }),
                      let episode = params["ep"].flatMap({ Int($0) }) else { return Turbo.json(400, ["error": "bad episode"]) }
                // A page per episode would make obrut ask for its check sooner
                var file = kept.flatMap { $0.embed == embed.absoluteString && Date().timeIntervalSince($0.time) < 5 * 60 ? $0.file : nil }
                if file == nil {
                    file = try await playlist(embed)
                    kept = file.map { (embed.absoluteString, $0, Date()) }
                }
                guard let file else { return Turbo.json(503, ["error": "verify"]) }
                guard let episodes = Turbo.at(file, season)?["folder"] as? [[String: Any]],
                      let voices = Turbo.at(episodes, episode)?["folder"] as? [[String: Any]] else {
                    return Turbo.json(404, ["error": "no episode"])
                }
                let tail = "&e=" + AllohaSign.encode(embed.absoluteString) + "&s=\(season)&ep=\(episode)"
                return Turbo.json(200, ["voiceovers": Turbo.voiceovers(voices, playing: params["u"] ?? "", base: base, tail: tail)])
            default:
                guard let link = Turbo.unproxied(target) else { return Turbo.json(404, ["error": "not found"]) }
                return try await cdn(link, headers, base, isPlaylist: link.path().hasSuffix(".m3u8"))
            }
        } catch {
            print("turbo: \(path) \(error.localizedDescription)")
            return Turbo.json(502, ["error": error.localizedDescription])
        }
    }

    // MARK: - obrut

    /// nil: obrut asks for its check.
    private func playlist(_ embed: URL) async throws -> [[String: Any]]? {
        state.host = embed.host() ?? ""
        let (data, answer) = try await load(embed, ["Referer": Turbo.parent, "Cookie": cookies(), "User-Agent": state.agent])
        // An own link is made for any film, and an unknown one answers 404: nothing found, no check
        if answer.statusCode == 404 { return [] }
        // Busy or down is no reason to forget the approval
        if answer.statusCode == 429 || answer.statusCode >= 500 { throw AllohaError("obrut \(answer.statusCode)") }
        if answer.statusCode == 200, let file = Turbo.decodePlaylist(String(decoding: data, as: UTF8.self)) {
            state.approved = true
            return Turbo.slim(file)
        }
        state.cookies[Turbo.approval] = nil
        state.approved = false
        return nil
    }

    private func check(_ method: String, _ target: String, _ headers: [String: String], _ body: Data) async throws -> HTTPReply {
        guard let url = URL(string: "https://" + state.host + target), Turbo.isTurbo(url) else { return HTTPReply(status: 400) }
        let isPage = url.path().hasPrefix("/embed/")
        // Of this request: another client must not change the one that earns the approval
        let agent = headers["user-agent"] ?? state.agent
        let origin = "https://" + state.host
        var fields = [
            "User-Agent": agent, "Accept": headers["accept"] ?? "*/*", "Accept-Language": headers["accept-language"] ?? "ru",
            "Cookie": cookies(and: headers["cookie"]), "Referer": isPage ? Turbo.parent : origin + "/",
        ]
        if method == "POST" {
            fields["Origin"] = origin
            fields["Content-Type"] = headers["content-type"]
        }
        let (data, answer) = try await load(url, fields, method: method, body: method == "POST" ? body : nil, follow: false)
        // The player itself came back, or a 404: obrut let us in (403 before that) and has no such film
        if isPage, answer.statusCode == 200 && Turbo.decodePlaylist(String(decoding: data, as: UTF8.self)) != nil
            || answer.statusCode == 404 {
            // The script of the check sets cookies too, and only the browser knows them. What obrut has just set is newer
            let fresh = Set(Turbo.setCookies(answer).map(\.name))
            for (name, value) in Turbo.pairs(headers["cookie"]) where !fresh.contains(name) {
                state.cookies[name] = Cookie(value: value)
            }
            state.agent = agent
            state.approved = true
            openCheck(for: 20) // the page may load itself again
            return HTTPReply(status: 200, headers: ["Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store"],
                             body: Data(Turbo.donePage.utf8))
        }
        var out = ["Content-Type": answer.value(forHTTPHeaderField: "Content-Type") ?? "text/html; charset=utf-8", "Cache-Control": "no-store"]
        if let location = answer.value(forHTTPHeaderField: "Location") { out["Location"] = Turbo.local(location) }
        // For the script of the check. This address has no https, so nothing but the name and the value would be accepted
        let cookies = Turbo.setCookies(answer).map { cookie in
            "\(cookie.name)=\(cookie.value); Path=/" + (cookie.expiresDate.map { "; Max-Age=\(max(0, Int($0.timeIntervalSinceNow)))" } ?? "")
        }
        return HTTPReply(status: answer.statusCode, headers: out, body: data, cookies: cookies)
    }

    private func load(_ url: URL, _ headers: [String: String], method: String = "GET", body: Data? = nil,
                      follow: Bool = true) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        let (data, response) = try await session.data(for: request, delegate: follow ? nil : NoRedirects())
        guard let answer = response as? HTTPURLResponse else { throw AllohaError("no answer") }
        if Turbo.isTurbo(url) {
            for cookie in Turbo.setCookies(answer) {
                let new = Cookie(value: cookie.value, expires: cookie.expiresDate)
                state.cookies[cookie.name] = new.isAlive ? new : nil
            }
        }
        return (data, answer)
    }

    private func cookies(and sent: String? = nil) -> String {
        var all = state.cookies.filter(\.value.isAlive).mapValues(\.value)
        all.merge(Turbo.pairs(sent)) { $1 }
        return all.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }

    // MARK: - Streams

    /// The link of obrut leads to the link of the CDN.
    private func cdnLink(_ link: String?) async throws -> URL {
        guard let url = Turbo.embed(link), let host = url.host() else { throw AllohaError("not a turbo stream") }
        let referer = "https://" + (state.host.isEmpty ? host.replacing(/^cdn-/, with: "") : state.host) + "/"
        let (_, answer) = try await load(url, ["Referer": referer, "User-Agent": state.agent], follow: false)
        guard (300..<400).contains(answer.statusCode), let location = answer.value(forHTTPHeaderField: "Location"),
              var next = URLComponents(string: URL(string: location, relativeTo: url)?.absoluteString ?? "") else {
            throw AllohaError("stream: \(answer.statusCode)")
        }
        // The common name often waits 20 s before it sends to its edge, which has the same path.
        // shortcut: the name of the edge is fixed (always lucky.z so far), look it up if the CDN renames it
        if next.host == "z.superdupercdn.com" { next.host = "lucky.z.superdupercdn.com" }
        guard let cdn = next.url, Turbo.isCDN(cdn) else { throw AllohaError("unexpected stream host") }
        return cdn
    }

    private func cdn(_ link: URL, _ headers: [String: String], _ base: String, isPlaylist: Bool) async throws -> HTTPReply {
        var fields = ["User-Agent": state.agent]
        if !isPlaylist { fields["Range"] = headers["range"] }
        let (data, answer) = try await load(link, fields)
        guard let final = answer.url, Turbo.isCDN(final) else { throw AllohaError("unexpected cdn host") }
        if isPlaylist {
            let text = String(decoding: data, as: UTF8.self)
            guard text.contains("#EXTM3U") else { throw AllohaError("playlist: \(answer.statusCode)") }
            return HTTPReply(status: 200, headers: ["Content-Type": "application/vnd.apple.mpegurl", "Cache-Control": "no-store"],
                             body: Data(Turbo.proxyPlaylist(text, of: final, base: base).utf8))
        }
        var out: [String: String] = [:]
        for name in ["Content-Type", "Content-Range", "Accept-Ranges"] { out[name] = answer.value(forHTTPHeaderField: name) }
        return HTTPReply(status: answer.statusCode, headers: out, body: data)
    }

    // MARK: - Logic

    static func isTurbo(_ url: URL) -> Bool { isHost(url, "obrut.show") }
    static func isCDN(_ url: URL) -> Bool { isHost(url, "superdupercdn.com") }

    private static func isHost(_ url: URL, _ domain: String) -> Bool {
        guard url.scheme == "https", url.port == nil, let host = url.host()?.lowercased() else { return false }
        return host == domain || host.hasSuffix("." + domain)
    }

    private static func embed(_ link: String?) -> URL? {
        link.flatMap { URL(string: $0) }.flatMap { isTurbo($0) ? $0 : nil }
    }

    /// The path of obrut's link, which this server answers.
    private static func local(_ link: String) -> String {
        link.replacing(/^https:\/\/[^\/]*obrut\.show/.ignoresCase(), with: "")
    }

    /// The user's own link of a film by the domain and the id from the settings of Turbo in Lampa.
    static func ownEmbed(domain: String?, id: String?, kinopoisk: String?, imdb: String?) -> String? {
        var domain = (domain ?? "").trimmingCharacters(in: .whitespaces).replacing(/^https?:\/\//, with: "").replacing(/\/.*/, with: "")
        guard !domain.isEmpty, let id, id.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil else { return nil }
        if !domain.contains(".") { domain += ".obrut.show" }
        guard let site = embed("https://" + domain)?.absoluteString else { return nil }
        if let kinopoisk, kinopoisk.wholeMatch(of: /\d{1,9}/) != nil { return site + "/embed/\(id)/kinopoisk/" + kinopoisk }
        if let imdb, imdb.wholeMatch(of: /tt\d+/) != nil { return site + "/embed/\(id)/imdb/" + imdb }
        return nil
    }

    /// PlayerJS hides its settings as junk + base64 of JSON with "//" + base64("c/c/c") put in between.
    static func decodePlaylist(_ page: String) -> [[String: Any]]? {
        guard let start = page.range(of: "new Player(\""), let end = page[start.upperBound...].firstIndex(of: "\""),
              let json = page[start.upperBound..<end].range(of: "eyJ") else { return nil }
        var text = String(page[json.lowerBound..<end])
        for c in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789" {
            text = text.replacingOccurrences(of: "//" + Data("\(c)/\(c)/\(c)".utf8).base64EncodedString(), with: "")
        }
        text = text.replacing(/=+$/, with: "")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        guard let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters),
              let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return settings["file"] as? [[String: Any]]
    }

    private static func slim(_ list: [[String: Any]]) -> [[String: Any]] {
        list.map { node in
            var out = node.filter { ["title", "t1", "file"].contains($0.key) }
            if let folder = node["folder"] as? [[String: Any]] { out["folder"] = slim(folder) }
            return out
        }
    }

    private static func at(_ list: [[String: Any]], _ index: Int) -> [String: Any]? {
        list.indices.contains(index) ? list[index] : nil
    }

    /// The player's list of voices. Two of one name stay two, as the plugin numbers them.
    static func voiceovers(_ voices: [[String: Any]], playing: String, base: String, tail: String) -> [[String: Any]] {
        var seen: [String: Int] = [:]
        var out: [[String: Any]] = []
        let link = { (url: String) in base + "/turbo/stream.m3u8?u=" + AllohaSign.encode(url) + tail }
        for voice in voices {
            guard let file = voice["file"] as? String, !file.isEmpty else { continue }
            let name = voice["title"] as? String ?? ""
            seen[name, default: 0] += 1
            let title = seen[name]! > 1 ? "\(name) \(seen[name]!)" : name
            let parts = file.split(separator: ",").compactMap { $0.firstMatch(of: /^\s*\[([^\]]+)\]\s*(\S+)/) }.map { (label: String($0.1), url: String($0.2)) }
            let qualities = parts.compactMap { part in
                part.label.prefixMatch(of: /\d+/).flatMap { Int($0.output) }.map { (height: $0, url: part.url) }
            }.sorted { $0.height > $1.height }
            guard let auto = parts.first(where: { $0.label.lowercased().contains("auto") })?.url ?? qualities.first?.url else { continue }
            out.append([
                "id": title, "name": title, "selected": parts.contains { $0.url == playing }, "url": link(auto),
                "qualities": qualities.map { ["name": "\($0.height)p", "url": link($0.url)] },
            ])
        }
        if !out.isEmpty, !out.contains(where: { $0["selected"] as? Bool == true }) { out[0]["selected"] = true }
        return out
    }

    static func proxied(_ link: URL, base: String) -> String {
        base + "/turbo/cdn/" + link.absoluteString.dropFirst("https://".count)
    }

    static func unproxied(_ target: String) -> URL? {
        guard target.hasPrefix("/turbo/cdn/") else { return nil }
        return URL(string: "https://" + target.dropFirst("/turbo/cdn/".count)).flatMap { isCDN($0) ? $0 : nil }
    }

    static func proxyPlaylist(_ text: String, of playlist: URL, base: String) -> String {
        // "1080.mp4:hls:…" would be read as a scheme
        let absolute = { (link: String) -> String in
            let isPath = link.firstMatch(of: /^[a-z][a-z0-9+-]*:\/\//.ignoresCase()) == nil && !link.hasPrefix("/")
            guard let url = URL(string: isPath ? "./" + link : link, relativeTo: playlist)?.absoluteURL.standardized else { return link }
            return isCDN(url) ? proxied(url, base: base) : url.absoluteString
        }
        return text.components(separatedBy: "\n").map { line in
            if line.hasPrefix("#") { return line.replacing(/URI="([^"]*)"/) { "URI=\"" + absolute(String($0.1)) + "\"" } }
            let link = line.trimmingCharacters(in: .whitespaces)
            return link.isEmpty ? line : absolute(link)
        }.joined(separator: "\n")
    }

    private static func setCookies(_ answer: HTTPURLResponse) -> [HTTPCookie] {
        guard let url = answer.url, let line = answer.value(forHTTPHeaderField: "Set-Cookie") else { return [] }
        return HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": line], for: url)
    }

    private static func pairs(_ header: String?) -> [String: String] {
        var out: [String: String] = [:]
        for part in (header ?? "").split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2 { out[pair[0].trimmingCharacters(in: .whitespaces)] = pair[1].trimmingCharacters(in: .whitespaces) }
        }
        return out
    }

    private static func json(_ status: Int, _ object: Any) -> HTTPReply {
        HTTPReply(status: status, headers: ["Content-Type": "application/json; charset=utf-8"],
                  body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }

    private static let donePage = """
        <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Turbo</title>\
        <body style="margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#111;color:#4caf50;font:4em system-ui">✓
        """
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
