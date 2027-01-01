import CryptoKit
import Foundation

struct AllohaMeta {
    var manifestUrl: String?
    var bitrate: Double?
    var fps: Double?
    var width: Double?
    var height: Double?
    var duration: Double?
}

final class AllohaEpisode {
    let src: String
    let origin: String
    let id: String
    let pnr: String
    let pnk: String
    var guardToken: String
    let sources: [AllohaSource]
    let subtitles: [AllohaSubtitle]
    let audio: String?
    let skips: AllohaSkips
    var meta: [String: AllohaMeta] = [:]

    init(src: String, origin: String, id: String, pnr: String, pnk: String, guardToken: String, sources: [AllohaSource],
         subtitles: [AllohaSubtitle], audio: String?, skips: AllohaSkips) {
        self.src = src
        self.origin = origin
        self.id = id
        self.pnr = pnr
        self.pnk = pnk
        self.guardToken = guardToken
        self.sources = sources
        self.subtitles = subtitles
        self.audio = audio
        self.skips = skips
    }
}

final class AllohaSession {
    let key: String
    var src: String
    let info: AllohaEpisode
    var q: String
    var track: String
    var edge: String?
    var ws: URLSessionWebSocketTask?
    var wsSession: URLSession?
    var wsOpen = false
    var edgeWait: EdgeWait?
    var edgeTimer: Task<Void, Never>?
    var place = AllohaSign.Place()
    var pos: Double = 0
    var reportedPos: Double?
    var bytes: Double = 0
    var bytesReported: Double = 0
    var paused = false
    var playerInitAt: Double
    var clientSessionId: String
    var viewStarted = false
    var lastFlush: Double = 0
    var lost = false

    init(key: String, src: String, info: AllohaEpisode, q: String, track: String) {
        self.key = key
        self.src = src
        self.info = info
        self.q = q
        self.track = track
        playerInitAt = Alloha.nowMs()
        clientSessionId = Alloha.randomHex(bytes: 16)
    }
}

/// The first edge hash of a socket: connect waits on it (or on a close or the 10 s timeout).
final class EdgeWait: @unchecked Sendable {
    var cont: CheckedContinuation<Void, Error>?
    var settled = false

    func succeed() {
        guard !settled else { return }
        settled = true
        cont?.resume()
        cont = nil
    }

    func fail(_ error: Error) {
        guard !settled else { return }
        settled = true
        cont?.resume(throwing: error)
        cont = nil
    }
}

final class AllohaWebSocketHandler: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    var onOpen: (() -> Void)?
    var onClose: (() -> Void)?

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        onOpen?()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        onClose?()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error != nil { onClose?() }
    }
}

struct AllohaAnswer {
    let status: Int
    let headers: [String: String]
    let body: Data

    var text: String { String(decoding: body, as: UTF8.self) }
    var ok: Bool { (200..<300).contains(status) }
}

/// The Alloha helper of the Lampa server (server/alloha.mjs), ported to Swift so the app carries it itself.
actor Alloha {
    static let shared = Alloha()

    static let parent = "https://on.kinohub.vip"
    static let searchAPI = "https://api.alloha.tv/"
    static let mirrorAPI = "https://api.apbugall.org/"
    static let lang = "ru-RU,ru;q=0.9,en-US;q=0.8,en;q=0.7"
    /// The User-Agent curl-impersonate's chrome150 profile sends, so the websocket matches the HTTP calls.
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/150.0.0.0 Safari/537.36"
    static let html = "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8"
    static let form = "application/x-www-form-urlencoded; charset=UTF-8"
    static let xhr = "application/json, text/javascript, */*; q=0.01"
    static let timeout: Double = 20
    static let infoTTL: Double = 30 * 60 * 1000
    static let sessionTTL: Double = 10 * 60 * 1000
    static let failAlloha: Double = 30 * 1000
    static let failNetwork: Double = 2 * 1000
    static let sessionBlock: Double = 60 * 1000
    static let refreshEvery: Double = 2 * 60 * 1000
    static let recoverQuiet: Double = 15 * 1000
    /// How long one segment waits out a block. Refused at once, a player uses up its tries in twenty seconds and gives up.
    static let hold: Double = 45 * 1000
    static let tickInterval: Double = 30

    static let tokenKey = "allohaToken"
    private var infos: [String: (t: Double, info: AllohaEpisode)] = [:]
    private var pending: [String: Task<AllohaEpisode, Error>] = [:]
    private var failures: [String: Double] = [:]
    private var sessionBlocks: [String: Double] = [:]
    private var sessions: [String: (t: Double, s: AllohaSession)] = [:]
    private var pendingSessions: [String: Task<AllohaSession, Error>] = [:]
    private var recoveries: [String: (at: Double, task: Task<Void, Error>?)] = [:]
    private var origins: [String: String] = [:]
    private var moves: [String: String] = [:]
    private var refreshes: [String: (at: Double, task: Task<Bool, Never>?)] = [:]
    /// Blocked with no new session to be had then: the viewer's place waits here for one (revive).
    private var parked: [String: (at: Double, s: AllohaSession)] = [:]
    private var cdnHosts = Set<String>()
    private var kpKnown: [String: (kp: Int, at: Double, byId: Bool)] = [:]
    private var kpNone: [String: Double] = [:]
    private var kpPending: [String: Task<Int, Error>] = [:]
    private var ticker: Task<Void, Never>?
    private var keptToken: String = UserDefaults.standard.string(forKey: Alloha.tokenKey) ?? ""

    // MARK: - Small helpers

    static func nowMs() -> Double { Date().timeIntervalSince1970 * 1000 }

    static func randomHex(bytes: Int) -> String {
        var data = [UInt8](repeating: 0, count: bytes)
        for i in 0..<bytes { data[i] = UInt8.random(in: 0...255) }
        return data.map { String(format: "%02x", $0) }.joined()
    }

    private static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func stringValue(_ value: Any?) -> String {
        guard let value else { return "" }
        if value is NSNull { return "" }
        if let s = value as? String { return s }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            if n.doubleValue == n.doubleValue.rounded() { return String(n.int64Value) }
            return String(n.doubleValue)
        }
        return "\(value)"
    }

    private static func jsTruthy(_ value: Any?) -> Bool {
        guard let value else { return false }
        if value is NSNull { return false }
        if let s = value as? String { return !s.isEmpty }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
            return n.doubleValue != 0
        }
        return true
    }

    static func browser(_ site: String, _ dest: String = "empty", _ mode: String = "cors") -> [String: String] {
        var h: [String: String] = [
            "Accept-Language": lang,
            "Sec-Fetch-Site": site,
            "Sec-Fetch-Mode": mode,
            "Sec-Fetch-Dest": dest,
        ]
        if mode == "navigate" {
            h["Upgrade-Insecure-Requests"] = "1"
            h["Sec-Fetch-User"] = "?1"
            h["Priority"] = "u=0, i"
        } else {
            // empty values remove curl-impersonate's top-level navigation defaults, as the server's browser() does
            h["Upgrade-Insecure-Requests"] = ""
            h["Sec-Fetch-User"] = ""
            h["Cache-Control"] = ""
            h["Priority"] = "u=1, i"
        }
        return h
    }

    // MARK: - HTTP

    private func fetch(_ method: String, _ url: String, headers: [String: String] = [:], body: Data? = nil,
                       timeout: Double = Alloha.timeout) async throws -> AllohaAnswer {
        let response = await CurlHTTP.fetch(url: url, method: method, headers: headers, body: body, timeout: timeout,
                                            followRedirects: false, sharedCookies: false,
                                            impersonate: CurlHTTP.impersonate, defaultHeaders: true)
        if let error = response.error { throw AllohaError(error) }
        return AllohaAnswer(status: response.status, headers: response.headers, body: response.body)
    }

    private func get(_ url: String, _ headers: [String: String], timeout: Double = Alloha.timeout) async throws -> AllohaAnswer {
        try await fetch("GET", url, headers: headers, timeout: timeout)
    }

    private func post(_ url: String, _ headers: [String: String], _ body: Data, timeout: Double = Alloha.timeout) async throws -> AllohaAnswer {
        try await fetch("POST", url, headers: headers, body: body, timeout: timeout)
    }

    private static func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func jsonBody(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed])) ?? Data()
    }

    // MARK: - Search

    private func tokenFor(sent: String?) -> (token: String, keep: String?) {
        let s = sent ?? ""
        let valid = s.range(of: #"^[0-9a-fA-F]{8,128}$"#, options: .regularExpression) != nil
        if valid { return (s, s == keptToken ? nil : s) }
        return (keptToken, nil)
    }

    private func keepToken(_ token: String) {
        keptToken = token
        UserDefaults.standard.set(token, forKey: Alloha.tokenKey)
    }

    private static func searchQuery(_ params: [String: String]) -> String {
        let kp = params["kinopoisk"] ?? ""
        if kp.range(of: #"^\d+$"#, options: .regularExpression) != nil { return "kp=" + kp }
        let imdb = params["imdb"] ?? ""
        if imdb.range(of: #"^tt\d+$"#, options: .regularExpression) != nil { return "imdb=" + imdb }
        return ""
    }

    private func isApiAnswer(_ answer: AllohaAnswer) -> Bool {
        answer.status == 200 && answer.text.hasPrefix("{")
    }

    private func apiGet(_ token: String, _ query: String) async throws -> String {
        let request = { (host: String) in
            var headers = Alloha.browser("cross-site")
            headers["Accept"] = "*/*"
            return try await self.get(host + "?token=" + AllohaSign.encode(token) + "&" + query, headers)
        }
        do {
            let first = try await request(Alloha.searchAPI)
            if isApiAnswer(first) { return first.text }
        } catch {
            // the mirror is asked when the main API is unreachable
        }
        return try await request(Alloha.mirrorAPI).text
    }

    private static func searchAnswer(_ body: String) -> [[String: String]] {
        guard let data = body.data(using: .utf8), let json = jsonObject(data),
              (json["status"] as? String) == "success",
              let info = json["data"] as? [String: Any],
              let iframe = info["iframe"] as? String, iframe.hasPrefix("https://") else {
            return []
        }
        return [["type": "Alloha", "iframeUrl": iframe]]
    }

    // MARK: - Player page and resolve

    private static func parseFileList(_ body: String) -> String? {
        let flat = body.replacingOccurrences(of: "\n", with: "")
        guard let regex = try? NSRegularExpression(pattern: #"fileList = JSON\.parse\('(\{.*\})'\);"#) else { return nil }
        let ns = flat as NSString
        guard let m = regex.firstMatch(in: flat, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "\\'", with: "'")
    }

    private static func parseViewport(_ body: String) -> String? {
        let flat = body.replacingOccurrences(of: "\n", with: "")
        guard let regex = try? NSRegularExpression(pattern: #"name="viewporti" content="([^"]+)""#) else { return nil }
        let ns = flat as NSString
        guard let m = regex.firstMatch(in: flat, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private struct PlayerPageResult {
        let status: Int
        let fileList: [String: Any]?
        let fileListJSON: String
        let viewport: String?
    }

    private func playerPage(_ src: String) async throws -> PlayerPageResult {
        var headers = Alloha.browser("cross-site", "iframe", "navigate")
        headers["Accept"] = Alloha.html
        headers["Referer"] = Alloha.parent + "/"
        let page = try await get(src, headers)
        let body = page.text
        let list = Alloha.parseFileList(body)
        let parsed = list.flatMap { Alloha.jsonObject(Data($0.utf8)) }
        return PlayerPageResult(status: page.status, fileList: parsed, fileListJSON: list ?? "{}", viewport: Alloha.parseViewport(body))
    }

    private func signGuard(_ src: String, _ origin: String, _ id: String) async throws -> String {
        var headers = Alloha.browser("same-origin")
        headers["Accept"] = "*/*"
        headers["Referer"] = src
        headers["acceptis"] = AllohaSign.yb + "." + id
        let sarn = try await get(origin + "/sarn", headers)
        guard let challenge = Alloha.jsonObject(sarn.body) else { throw AllohaError("guard: refused \(sarn.status)") }
        let nonce = Alloha.stringValue(challenge["nonce"])
        let uap = Alloha.stringValue(challenge["uap"])
        let proof = Alloha.sha256Hex("\(nonce)|\(AllohaSign.yb)|\(uap)|\(origin)|\(origin)")
        var request: [String: Any] = [
            "proof": proof,
            "parentOrigin": origin,
            "referrer": Alloha.parent + "/",
        ]
        if let value = challenge["challenge"] { request["challenge"] = value }
        var v = Alloha.browser("same-origin")
        v["Accept"] = "*/*"
        v["Referer"] = src
        v["Origin"] = origin
        v["Content-Type"] = "application/json"
        v["accepts-block"] = AllohaSign.yb
        let vorf = try await post(origin + "/vorf", v, Alloha.jsonBody(request))
        let token = Alloha.jsonObject(vorf.body).map { Alloha.stringValue($0["token"]) } ?? ""
        if token.isEmpty { throw AllohaError("guard: refused \(vorf.status)") }
        return token
    }

    private static func parseSources(_ hlsSource: [Any]) -> [AllohaSource] {
        var sources: [AllohaSource] = []
        for case let entry as [String: Any] in hlsSource {
            let quality = entry["quality"] as? [String: Any] ?? [:]
            var qualities: [String: String] = [:]
            for (label, links) in quality {
                let text = stringValue(links)
                let first = text.components(separatedBy: " or ").first(where: { !$0.isEmpty }) ?? ""
                if !first.isEmpty { qualities[label] = first }
            }
            if qualities.isEmpty { continue }
            let label = stringValue(entry["label"])
            let rawAudioId = entry["audioId"]
            let audioId: String? = (rawAudioId == nil || rawAudioId is NSNull) ? nil : stringValue(rawAudioId)
            sources.append(AllohaSource(label: label.isEmpty ? nil : label, audioId: audioId,
                                        isDefault: jsTruthy(entry["default"]), qualities: qualities))
        }
        return AllohaSign.numberSame(sources)
    }

    private static func parseSubtitles(_ tracks: [Any]) -> [AllohaSubtitle] {
        var out: [AllohaSubtitle] = []
        for case let track as [String: Any] in tracks {
            let src = stringValue(track["src"])
            let label = stringValue(track["label"])
            guard !src.isEmpty, !label.isEmpty else { continue }
            out.append(AllohaSubtitle(label: label, isDefault: jsTruthy(track["default"]), src: src))
        }
        return out
    }

    private func resolveInfo(_ src: String) async throws -> AllohaEpisode {
        let origin = AllohaSign.originOf(src)
        let page = try await playerPage(src)
        guard let fileList = page.fileList, let viewport = page.viewport else {
            throw AllohaError("player page: \(page.status)")
        }
        let active = fileList["active"] as? [String: Any] ?? [:]
        var id = Alloha.stringValue(active["id"])
        if id.isEmpty || id == "0" { id = Alloha.stringValue(active["id_file"]) }
        if id.isEmpty { throw AllohaError("player page: no id") }
        let kind = (fileList["type"] as? String) == "trailer" ? "trailers" : "movies"
        let token = AllohaSign.queryParam(src, "token") ?? ""
        var headers = Alloha.browser("same-origin")
        headers["Content-Type"] = Alloha.form
        headers["X-Requested-With"] = "XMLHttpRequest"
        headers["Accept"] = Alloha.xhr
        headers["Referer"] = src
        headers["Origin"] = origin
        headers["Borth"] = AllohaSign.borthFor(viewport)
        let body = Data("token=\(AllohaSign.encode(token))&av1=true&autoplay=0&audio=&subtitle=".utf8)
        let answer = try await post(origin + "/bnsi/\(kind)/\(id)", headers, body)
        guard let bnsi = Alloha.jsonObject(answer.body) else {
            throw AllohaError("bnsi HTTP \(answer.status)")
        }
        let sources = Alloha.parseSources(bnsi["hlsSource"] as? [Any] ?? [])
        guard let own = sources.first(where: { $0.isDefault }) ?? sources.first else {
            throw AllohaError("bnsi: \(answer.status) without hlsSource")
        }
        let pnr = Alloha.stringValue(bnsi["pnr"])
        let pnk = Alloha.stringValue(bnsi["pnk"])
        if pnr.isEmpty || pnk.isEmpty { throw AllohaError("bnsi: no websocket session") }
        let subtitles = Alloha.parseSubtitles(bnsi["tracks"] as? [Any] ?? [])
        let skipTime = Alloha.stringValue(bnsi["skipTime"])
        let skips = AllohaSign.skipsOf(skipTime)
        let guardToken = try await signGuard(src, origin, id)
        return AllohaEpisode(src: src, origin: origin, id: id, pnr: pnr, pnk: pnk, guardToken: guardToken,
                             sources: sources, subtitles: subtitles, audio: own.label, skips: skips)
    }

    private func iframeInfo(_ src: String) async throws -> AllohaEpisode {
        let key = AllohaSign.episodeKey(src)
        let now = Alloha.nowMs()
        if var hit = infos[key] {
            hit.t = now
            infos[key] = hit
            return hit.info
        }
        if let until = sessionBlocks[key], now < until {
            throw AllohaError("cdn session blocked", until: until)
        }
        if let until = failures[key], now < until {
            throw AllohaError("resolve cooling down", until: until)
        }
        if let task = pending[key] { return try await task.value }
        let task = Task { () throws -> AllohaEpisode in
            do {
                let info = try await self.resolveInfo(src)
                self.infos[key] = (t: Alloha.nowMs(), info: info)
                self.failures.removeValue(forKey: key)
                self.pending.removeValue(forKey: key)
                return info
            } catch {
                let message = (error as? AllohaError)?.message ?? error.localizedDescription
                let refusal = message.range(of: #"no websocket session|guard:|bnsi: 404 without hlsSource"#, options: .regularExpression) != nil
                self.failures[key] = Alloha.nowMs() + (refusal ? Alloha.failAlloha : Alloha.failNetwork)
                self.pending.removeValue(forKey: key)
                throw error
            }
        }
        pending[key] = task
        return try await task.value
    }

    // MARK: - Websocket session

    private static func reportJSON(_ s: AllohaSession, _ type: String) -> String {
        let object: [String: Any] = [
            "type": type,
            "current_time": Int(floor(s.pos)),
            "resolution": s.q,
            "track_id": s.track,
            "speed": 1,
            "subtitle": -1,
            "ts": Int(Alloha.nowMs()),
        ]
        return String(decoding: jsonBody(object), as: UTF8.self)
    }

    @discardableResult
    private func sendReport(_ s: AllohaSession, _ type: String) -> Bool {
        guard let ws = s.ws, s.wsOpen else { return false }
        let text = Alloha.reportJSON(s, type)
        ws.send(.string(text)) { _ in }
        return true
    }

    private func connect(_ s: AllohaSession) async throws {
        s.lost = false
        // One edge socket at a time, as the native app keeps it: a second episode's socket is what gets the CDN blocked.
        for (_, hit) in sessions where hit.s !== s { dropSession(hit.s) }
        let millis = Int(Alloha.nowMs())
        let link = s.info.pnr + "?sid=" + AllohaSign.encode(s.info.pnk) + "&v=2.1&t=\(millis)"
        guard let url = URL(string: link) else { throw AllohaError("edge socket failed") }
        var request = URLRequest(url: url)
        request.setValue(s.info.origin, forHTTPHeaderField: "Origin")
        request.setValue(Alloha.lang, forHTTPHeaderField: "Accept-Language")
        request.setValue(Alloha.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        let wait = EdgeWait()
        s.edgeWait = wait
        let handler = AllohaWebSocketHandler()
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: .ephemeral, delegate: handler, delegateQueue: delegateQueue)
        let task = session.webSocketTask(with: request)
        s.wsSession = session
        s.ws = task
        s.wsOpen = false
        handler.onOpen = { [weak self] in
            Task { await self?.wsOpened(s, task: task) }
        }
        handler.onClose = { [weak self] in
            Task { await self?.wsClosed(s, task: task, wait: wait, reason: "edge socket closed") }
        }
        task.resume()
        Task { [weak self] in
            while true {
                do {
                    let message = try await task.receive()
                    await self?.wsMessage(message, s: s, task: task, wait: wait)
                } catch {
                    break
                }
            }
            await self?.wsClosed(s, task: task, wait: wait, reason: "edge socket closed")
        }
        s.edgeTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.wsTimedOut(s, task: task, wait: wait)
        }
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                if wait.settled { cont.resume() } else { wait.cont = cont }
            }
        } catch {
            s.edgeTimer?.cancel()
            if s.ws === task { s.ws = nil }
            s.wsOpen = false
            task.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
            if s.wsSession === session { s.wsSession = nil }
            throw error
        }
        s.edgeTimer?.cancel()
        if !s.paused { _ = sendReport(s, "resumed") }
        startTicker()
    }

    private func wsOpened(_ s: AllohaSession, task: URLSessionWebSocketTask) {
        guard s.ws === task else { return }
        s.wsOpen = true
        _ = sendReport(s, "playback_start")
    }

    private func wsMessage(_ message: URLSessionWebSocketTask.Message, s: AllohaSession, task: URLSessionWebSocketTask, wait: EdgeWait) {
        guard s.ws === task else { return }
        let text: String
        switch message {
        case .string(let value): text = value
        case .data(let data): text = String(decoding: data, as: UTF8.self)
        @unknown default: return
        }
        guard let data = text.data(using: .utf8), let json = Alloha.jsonObject(data),
              let edge = json["edge_hash"] as? String, !edge.isEmpty else { return }
        s.edge = edge
        let first = !wait.settled
        wait.succeed()
        if first && !s.paused { _ = sendReport(s, "resumed") }
    }

    private func wsClosed(_ s: AllohaSession, task: URLSessionWebSocketTask, wait: EdgeWait, reason: String) {
        if s.ws === task {
            s.ws = nil
            s.wsOpen = false
            s.lost = true
            s.wsSession?.invalidateAndCancel()
            s.wsSession = nil
        }
        if s.edgeWait === wait { s.edgeWait = nil }
        wait.fail(AllohaError(reason))
    }

    private func wsTimedOut(_ s: AllohaSession, task: URLSessionWebSocketTask, wait: EdgeWait) {
        guard !wait.settled else { return }
        if s.ws === task {
            s.ws = nil
            s.wsOpen = false
            task.cancel(with: .goingAway, reason: nil)
            s.wsSession?.invalidateAndCancel()
            s.wsSession = nil
        }
        wait.fail(AllohaError("edge hash timeout"))
    }

    private func dropSession(_ s: AllohaSession) {
        if let hit = sessions[s.key], hit.s === s { sessions.removeValue(forKey: s.key) }
        s.edgeTimer?.cancel()
        s.edgeTimer = nil
        if let ws = s.ws {
            s.ws = nil
            s.wsOpen = false
            ws.cancel(with: .normalClosure, reason: nil)
        }
        s.wsSession?.invalidateAndCancel()
        s.wsSession = nil
        s.edgeWait?.fail(AllohaError("closed"))
        s.edgeWait = nil
    }

    private func dropEpisode(_ s: AllohaSession) {
        dropSession(s)
        infos.removeValue(forKey: AllohaSign.episodeKey(s.src))
    }

    /// from: the session this one goes on for: the viewer's place and the bytes, before the socket's first report names them.
    private func sessionFor(src: String, want: String, from: AllohaSession? = nil) async throws -> AllohaSession {
        let info = try await iframeInfo(src)
        guard let source = AllohaSign.sourceFor(info, src) else { throw AllohaError("no qualities") }
        let q = try AllohaSign.pickQuality(source.qualities, want)
        let key = AllohaSign.episodeKey(src)
        let track = Alloha.trackOf(info, src)
        if var hit = sessions[key], let edge = hit.s.edge, !edge.isEmpty {
            hit.t = Alloha.nowMs()
            sessions[key] = hit
            return hit.s
        }
        if let task = pendingSessions[key] { return try await task.value }
        let s = AllohaSession(key: key, src: src, info: info, q: q, track: track)
        if let from {
            s.place = from.place
            s.pos = from.pos
            s.reportedPos = from.reportedPos
            s.bytes = from.bytes
        }
        let task = Task { () throws -> AllohaSession in
            do {
                try await self.connect(s)
                self.sessions[key] = (t: Alloha.nowMs(), s: s)
                self.pendingSessions.removeValue(forKey: key)
                return s
            } catch {
                self.pendingSessions.removeValue(forKey: key)
                throw error
            }
        }
        pendingSessions[key] = task
        return try await task.value
    }

    private static func trackOf(_ info: AllohaEpisode, _ src: String) -> String {
        guard let id = AllohaSign.sourceFor(info, src)?.audioId, !id.isEmpty else { return "1" }
        return id
    }

    // MARK: - Events and ticking

    private func postEvents(_ s: AllohaSession, played: Double) async {
        let now = Alloha.nowMs()
        let meta = s.info.meta[s.q] ?? AllohaMeta()
        let token = AllohaSign.queryParam(s.info.src, "token") ?? ""
        func event(_ type: String, _ at: Double, _ extra: [String: Any]) -> [String: Any] {
            var e: [String: Any] = [
                "url": NSNull(),
                "manifestUrl": meta.manifestUrl ?? NSNull(),
                "currentTime": s.pos,
                "duration": meta.duration ?? NSNull(),
                "bufferLength": 30,
                "paused": false,
                "audioTrack": s.info.audio ?? NSNull(),
                "quality": Double(s.q) ?? NSNull(),
                "subtitle": NSNull(),
                "event_type": type,
                "at": at,
                "since": at - (s.lastFlush != 0 ? s.lastFlush : s.playerInitAt),
            ]
            for (k, v) in extra { e[k] = v }
            return e
        }
        var events: [[String: Any]] = []
        if !s.viewStarted {
            s.viewStarted = true
            events.append(event("view_start", now, [
                "fileChangeType": NSNull(), "autoplay": false, "resumeFrom": s.pos,
                "startupQuality": Double(s.q) ?? NSNull(), "startupAudio": s.info.audio ?? NSNull(),
            ]))
            events.append(event("playback_ready", now, ["timeToPlaybackReadyMs": 1500, "bandwidthEstimate": 5e7]))
        }
        let bytes = s.bytes
        let dBytes = bytes - s.bytesReported
        s.bytesReported = bytes
        for i in stride(from: 2, through: 0, by: -1) {
            events.append(event("heartbeat", now - Double(i) * 10000, [
                "currentTime": max(0, s.pos - Double(i) * played / 3),
                "bandwidthEstimate": 5e7,
                "droppedFrames": 0,
                "droppedFramesDelta": 0,
                "playedSecondsDelta": (played / 3 * 1000).rounded() / 1000,
                "isBuffering": false,
                "isSeeking": false,
                "playbackRate": 1,
                "currentBitrate": meta.bitrate ?? NSNull(),
                "currentFrameRate": meta.fps ?? NSNull(),
                "videoWidth": meta.width ?? NSNull(),
                "videoHeight": meta.height ?? NSNull(),
                "isUpscaling": false,
                "rebufferCountSession": 0,
                "rebufferTotalMsSession": 0,
                "bytesLoadedTotal": bytes,
                "bytesLoadedDelta": (dBytes / 3).rounded(),
            ]))
        }
        s.lastFlush = now
        let payload: [String: Any] = [
            "token": token,
            "domain": AllohaSign.encode(Alloha.parent + "/"),
            "isTrailer": false,
            "dropped": 0,
            "playerInitAt": s.playerInitAt,
            "clientSessionId": s.clientSessionId,
            "clientRequestId": Alloha.randomHex(bytes: 16),
            "env": ["connectionType": "4g", "downlink": 10, "pixelRatio": 1, "screenW": 1920, "screenH": 1080],
            "events": events,
        ]
        let payloadJSON = String(decoding: Alloha.jsonBody(payload), as: UTF8.self)
        var headers = Alloha.browser("same-origin")
        headers["Accept"] = "*/*"
        headers["Content-Type"] = "application/x-www-form-urlencoded;charset=UTF-8"
        headers["Referer"] = s.info.src
        headers["Origin"] = s.info.origin
        let body = Data(("token=" + AllohaSign.formEncode(token) + "&payload=" + AllohaSign.formEncode(payloadJSON)).utf8)
        if let answer = try? await post(s.info.origin + "/events", headers, body) {
            #if DEBUG
            print("alloha: events \(answer.status)")
            #endif
        }
    }

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Alloha.tickInterval * 1_000_000_000))
                if Task.isCancelled { return }
                guard let self else { return }
                let more = await self.tick()
                if !more {
                    await self.tickerStopped()
                    return
                }
            }
        }
    }

    private func tickerStopped() {
        ticker = nil
        if !sessions.isEmpty || !infos.isEmpty { startTicker() }
    }

    private func tick() -> Bool {
        let now = Alloha.nowMs()
        for (key, hit) in infos where now - hit.t > Alloha.infoTTL { infos.removeValue(forKey: key) }
        for (key, until) in failures where now >= until { failures.removeValue(forKey: key) }
        for (key, until) in sessionBlocks where now >= until { sessionBlocks.removeValue(forKey: key) }
        for (key, hit) in parked where now - hit.at > Alloha.sessionTTL { parked.removeValue(forKey: key) }
        for (key, hit) in recoveries where hit.task == nil && now - hit.at > 5 * 60 * 1000 { recoveries.removeValue(forKey: key) }
        for (key, hit) in refreshes where hit.task == nil && now - hit.at > Alloha.refreshEvery { refreshes.removeValue(forKey: key) }
        for key in origins.keys {
            let ep = String(key.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            if infos[ep] == nil && pending[ep] == nil && refreshes[ep] == nil && parked[ep] == nil {
                origins.removeValue(forKey: key)
                moves.removeValue(forKey: key)
            }
        }
        for (key, hit) in sessions {
            let s = hit.s
            if s.reportedPos == nil || s.pos != s.reportedPos! {
                if !s.paused || sendReport(s, "resumed") {
                    s.paused = false
                    if sendReport(s, "playing") {
                        let played = max(0, min(45, s.pos - (s.reportedPos ?? s.pos)))
                        s.reportedPos = s.pos
                        Task { await self.postEvents(s, played: played) }
                    }
                }
            } else if !s.paused, s.reportedPos != nil {
                if sendReport(s, "paused") { s.paused = true }
            }
            if now - hit.t > Alloha.sessionTTL {
                sessions.removeValue(forKey: key)
                dropSession(s)
            } else if s.ws == nil {
                Task { [weak self] in
                    guard let self else { return }
                    guard await self.isCurrent(s) else { return }
                    do {
                        try await self.connect(s)
                    } catch {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        // replaced meanwhile: connecting this one would close the socket of its successor
                        guard await self.isCurrent(s) else { return }
                        do {
                            try await self.connect(s)
                        } catch {
                            await self.dropEpisodeAndCleanup(s)
                        }
                    }
                }
            }
        }
        return !sessions.isEmpty || !infos.isEmpty
    }

    private func isCurrent(_ s: AllohaSession) -> Bool { sessions[s.key]?.s === s }

    private func dropEpisodeAndCleanup(_ s: AllohaSession) {
        dropEpisode(s)
    }

    // MARK: - Recovery and CDN fetch

    private func headersFor(_ s: AllohaSession) -> [String: String] {
        var h = Alloha.browser("cross-site")
        h["Accept"] = "*/*"
        h["Origin"] = s.info.origin
        h["Referer"] = s.info.origin + "/"
        h["Accepts-Controls"] = s.edge ?? ""
        h["Authorizations"] = "Bearer " + s.info.guardToken
        return h
    }

    private func recoverOnce(_ key: String, _ s: AllohaSession) async throws {
        let now = Alloha.nowMs()
        if let hit = recoveries[key] {
            if let task = hit.task {
                try await task.value
                return
            }
            if now - hit.at < Alloha.recoverQuiet { return }
        }
        let task = Task { () throws -> Void in
            do {
                s.info.guardToken = try await self.signGuard(s.info.src, s.info.origin, s.info.id)
                self.dropSession(s)
                do {
                    _ = try await self.sessionFor(src: s.src, want: s.q, from: s)
                } catch {
                    self.infos.removeValue(forKey: key)
                    _ = try await self.sessionFor(src: s.src, want: s.q, from: s)
                }
                self.recoveries[key] = (at: Alloha.nowMs(), task: nil)
            } catch {
                self.recoveries.removeValue(forKey: key)
                throw error
            }
        }
        recoveries[key] = (at: now, task: task)
        try await task.value
    }

    private func audioOf(_ src: String) -> String {
        AllohaSign.queryParam(src, "audio") ?? ""
    }

    private func relocate(_ src: String, _ q: String, _ url: String) -> String {
        let k = AllohaSign.episodeKey(src) + "|" + audioOf(src) + "|" + q
        guard let from = origins[k], let to = moves[k], from != to, url.hasPrefix(from) else { return url }
        return to + url.dropFirst(from.count)
    }

    private func refreshEpisode(_ src: String, _ want: String) async -> Bool {
        let key = AllohaSign.episodeKey(src)
        if let hit = refreshes[key], let task = hit.task { return await task.value }
        if let hit = refreshes[key], Alloha.nowMs() - hit.at < Alloha.refreshEvery { return false }
        let task = Task { () -> Bool in
            var ok = false
            do {
                let live = self.sessions[key]?.s
                let old = live ?? self.parked[key]?.s
                if let live { self.dropSession(live) }
                self.infos.removeValue(forKey: key)
                let info = try await self.iframeInfo(src)
                guard let source = AllohaSign.sourceFor(info, src) else { throw AllohaError("no qualities") }
                let q = try AllohaSign.pickQuality(source.qualities, want)
                let s = try await self.sessionFor(src: src, want: q, from: old)
                self.parked.removeValue(forKey: key)
                guard let masterUrl = source.qualities[q] else { throw AllohaError("no qualities") }
                // not cdnFetch: blocked again, it would wait for this very refresh
                let r = try await self.fetch("GET", masterUrl, headers: self.headersFor(s))
                let master = r.text
                let line = master.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first(where: { !$0.isEmpty && !$0.hasPrefix("#") })
                guard r.ok, let line else { throw AllohaError("master \(r.status)") }
                let base = AllohaSign.dirOf(AllohaSign.resolve(line, masterUrl))
                if let host = URL(string: base)?.host()?.lowercased() { self.cdnHosts.insert(host) }
                self.moves[key + "|" + self.audioOf(src) + "|" + q] = base
                ok = true
            } catch {
                ok = false
            }
            self.refreshes[key] = (at: Alloha.nowMs(), task: nil)
            return ok
        }
        refreshes[key] = (at: Alloha.nowMs(), task: task)
        return await task.value
    }

    /// A segment of a parked episode: it waits until the block's quiet minute is over, and one more session is asked for.
    private func revive(_ src: String, _ want: String) async throws {
        let key = AllohaSign.episodeKey(src)
        let end = Alloha.nowMs() + Alloha.hold
        while parked[key] != nil && sessions[key] == nil {
            if Alloha.nowMs() >= (sessionBlocks[key] ?? 0) {
                if refreshes[key]?.task == nil { refreshes.removeValue(forKey: key) } // the quiet minute was the wait
                if await refreshEpisode(src, want) { return }
                if parked[key] != nil { sessionBlocks[key] = Alloha.nowMs() + Alloha.sessionBlock }
                throw AllohaError("cdn session blocked")
            }
            if Alloha.nowMs() >= end { throw AllohaError("cdn session blocked") }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// A refused segment of another voice or quality than its session is opened for: the player plays that one, so the session goes
    /// over to it. Two playlists asked at once (a voice picked in the player) left the session with the one asked last while the
    /// player played the first, and every segment was refused (stream_token_invalid).
    /// False: the session is this segment's own, so something else is wrong.
    private func follow(_ src: String, _ want: String, _ s: AllohaSession) async throws -> Bool {
        let key = AllohaSign.episodeKey(src)
        // another segment refused beside this one has replaced it, or is doing it: only ask again
        if sessions[key]?.s !== s { return sessions[key] != nil || pendingSessions[key] != nil }
        guard let source = AllohaSign.sourceFor(s.info, src) else { throw AllohaError("no qualities") }
        let q = try AllohaSign.pickQuality(source.qualities, want)
        if s.q == q && s.track == Alloha.trackOf(s.info, src) { return false }
        print("alloha: session goes over to the voice being played")
        dropSession(s)
        do {
            _ = try await sessionFor(src: src, want: q, from: s)
        } catch {
            s.src = src // its id died with the socket: the ladder, with this voice
            s.q = q
            try await recoverOnce(key, s)
        }
        return true
    }

    private func cdnFetch(_ src: String, _ want: String, _ url0: String, extra: [String: String] = [:],
                          timeout: Double = Alloha.timeout) async throws -> AllohaAnswer {
        if let host = URL(string: url0)?.host()?.lowercased() { cdnHosts.insert(host) }
        var url = url0
        // A closed range is a picture for seeking (DDD), maybe of the voice just left: refused, it opens no new session, or the
        // video would lose its own. The video's segments are asked whole, or from a byte on.
        let picture = extra["Range"]?.range(of: #"^bytes=\d+-\d+$"#, options: .regularExpression) != nil
        let delays: [Double] = [300, 1200, 2500]
        for attempt in 0..<3 {
            url = relocate(src, want, url)
            let s: AllohaSession
            do {
                s = try await sessionFor(src: src, want: want)
            } catch {
                let message = (error as? AllohaError)?.message ?? error.localizedDescription
                if message.contains("session blocked") { throw error }
                if attempt == 2 { throw error }
                let until = (error as? AllohaError)?.until
                let wait = until.map { min($0 - Alloha.nowMs(), 3000) } ?? delays[attempt]
                try? await Task.sleep(nanoseconds: UInt64(max(wait, 0) * 1_000_000))
                continue
            }
            var headers = headersFor(s)
            for (k, v) in extra { headers[k] = v }
            let r: AllohaAnswer
            do {
                r = try await fetch("GET", url, headers: headers, timeout: timeout)
            } catch {
                if attempt == 2 { throw error }
                try? await Task.sleep(nanoseconds: UInt64([300.0, 1200.0][attempt] * 1_000_000))
                continue
            }
            if !(r.status == 401 || r.status == 403 || r.status == 410) {
                if !r.ok && r.status < 400 {
                    throw AllohaError("cdn redirect \(r.status) to \(r.headers["location"] ?? "?")")
                }
                return r
            }
            if picture { return r }
            let vd = r.headers["x-vd"] ?? ""
            if vd == "session_blocked" || vd == "client_blocked" {
                // a late answer to the session before: the new one is not to be blamed
                if let live = sessions[AllohaSign.episodeKey(src)]?.s, live !== s { continue }
                if await refreshEpisode(src, want) { continue }
                dropSession(s)
                // the one the refresh opened, refused too
                if let live = sessions[AllohaSign.episodeKey(src)]?.s { dropSession(live) }
                infos.removeValue(forKey: AllohaSign.episodeKey(src))
                parked[AllohaSign.episodeKey(src)] = (at: Alloha.nowMs(), s: s)
                sessionBlocks[AllohaSign.episodeKey(src)] = Alloha.nowMs() + Alloha.sessionBlock
                throw AllohaError("cdn blocked the session")
            }
            if attempt == 0 { print("alloha: cdn \(r.status) \(vd)") }
            do {
                if !(try await follow(src, want, s)) { try await recoverOnce(AllohaSign.episodeKey(src), s) }
            } catch {
                if attempt == 2 { throw error }
                try? await Task.sleep(nanoseconds: UInt64([300.0, 1200.0][attempt] * 1_000_000))
            }
        }
        throw AllohaError("cdn refused every attempt")
    }

    // MARK: - Playlist

    private func proxied(_ base: String, _ src: String, _ q: String, _ url: String, _ t: Double?, _ n: Int) -> String {
        if let host = URL(string: url)?.host()?.lowercased() { cdnHosts.insert(host) }
        var out = base + "/s?url=" + AllohaSign.encode(src) + "&q=" + AllohaSign.encode(q) + "&u=" + AllohaSign.encode(url)
        if let t { out += "&t=" + String(format: "%.1f", t) + "&n=\(n)" }
        return out
    }

    private func rewritePlaylist(_ text: String, _ playlistUrl: String, _ base: String, _ src: String, _ q: String) -> String {
        AllohaSign.mapPlaylist(text, playlistUrl) { url, t, n in
            proxied(base, src, q, url, t, n)
        }
    }

    private func playlist(_ base: String, _ src: String, _ want: String) async throws -> String {
        let key = AllohaSign.episodeKey(src)
        // Another episode is opened: a waiting segment of the one before must not take the socket back
        for other in parked.keys where other != key { parked.removeValue(forKey: other) }
        let info = try await iframeInfo(src)
        guard let source = AllohaSign.sourceFor(info, src) else { throw AllohaError("no qualities") }
        let q = try AllohaSign.pickQuality(source.qualities, want)
        guard let masterUrl = source.qualities[q] else { throw AllohaError("no qualities") }
        let track = Alloha.trackOf(info, src)
        if let old = sessions[key]?.s, old.q != q || old.track != track {
            dropSession(old)
            _ = try await sessionFor(src: src, want: q, from: old)
        }
        let masterRes = try await cdnFetch(src, q, masterUrl)
        let master = masterRes.text
        if !masterRes.ok { throw AllohaError("master: \(masterRes.status)") }
        let line = master.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty && !$0.hasPrefix("#") })
        guard let line else { throw AllohaError("master: no variant") }
        let variantUrl = AllohaSign.resolve(line, masterUrl)
        let r = try await cdnFetch(src, q, variantUrl)
        let text = r.text
        if !text.contains("#EXTM3U") { throw AllohaError("variant: \(r.status)") }
        parked.removeValue(forKey: key) // opened anew
        origins[key + "|" + audioOf(src) + "|" + q] = AllohaSign.dirOf(variantUrl)
        moves.removeValue(forKey: key + "|" + audioOf(src) + "|" + q)
        let inf = master.split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init).first(where: { $0.hasPrefix("#EXT-X-STREAM-INF") }) ?? ""
        func number(_ pattern: String) -> Double? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let m = regex.firstMatch(in: inf, range: NSRange(location: 0, length: (inf as NSString).length)),
                  m.range(at: 1).location != NSNotFound else { return nil }
            return Double((inf as NSString).substring(with: m.range(at: 1)))
        }
        var duration = 0.0
        for l in text.split(separator: "\n", omittingEmptySubsequences: false) where l.hasPrefix("#EXTINF:") {
            let head = l.dropFirst(8).split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            duration += Double(head) ?? 0
        }
        var meta = AllohaMeta()
        meta.manifestUrl = masterUrl
        meta.bitrate = number(#"BANDWIDTH=(\d+)"#)
        meta.fps = number(#"FRAME-RATE=([\d.]+)"#)
        meta.width = number(#"RESOLUTION=(\d+)x"#)
        meta.height = number(#"RESOLUTION=\d+x(\d+)"#)
        meta.duration = duration
        info.meta[q] = meta
        return rewritePlaylist(text, variantUrl, base, src, q)
    }

    // MARK: - Kinopoisk id (server/kp.mjs)

    private static func kpNorm(_ s: String) -> String {
        let lower = s.lowercased().replacingOccurrences(of: "ё", with: "е")
        guard let regex = try? NSRegularExpression(pattern: #"[^\p{L}\p{N}]+"#) else { return lower }
        let out = regex.stringByReplacingMatches(in: lower, range: NSRange(location: 0, length: (lower as NSString).length), withTemplate: " ")
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static func nameCards(_ body: String) -> [[String: Any]] {
        guard let data = body.data(using: .utf8), let json = jsonObject(data), let list = json["data"] as? [Any] else { return [] }
        var out: [[String: Any]] = []
        for case let card as [String: Any] in list {
            guard let kp = Int(stringValue(card["id_kp"])), kp > 0 else { continue }
            let category = stringValue(card["category"])
            let serial = category.range(of: #"сериал|шоу"#, options: [.regularExpression, .caseInsensitive]) != nil
            out.append([
                "kp_id": kp,
                "imdb_id": stringValue(card["id_imdb"]),
                "title": stringValue(card["name"]),
                "orig_title": stringValue(card["original_name"]),
                "year": stringValue(card["year"]),
                "serial": serial,
            ])
        }
        return out
    }

    /// The id in Alloha's answer to one IMDb or TMDB id. TMDB numbers films and series apart: a film for a series is another title,
    /// and so is a card with another IMDb id.
    static func idCard(_ body: String, serial: Bool, imdb: String) -> Int {
        guard let data = body.data(using: .utf8), let json = jsonObject(data), let dataObject = json["data"] as? [String: Any],
              let kp = Int(stringValue(dataObject["id_kp"])), kp > 0 else { return 0 }
        let other = stringValue(dataObject["id_imdb"])
        return jsTruthy(dataObject["seasons"]) == serial && !(!imdb.isEmpty && !other.isEmpty && other != imdb) ? kp : 0
    }

    private static func sureCard(_ cards: [[String: Any]], serial: Bool, name: String, year: Int, imdb: String) -> Int {
        let wanted = kpNorm(name)
        let hits = cards.filter { card in
            guard (card["serial"] as? Bool) == serial, year > 0 else { return false }
            let titles = [card["title"] as? String ?? "", card["orig_title"] as? String ?? ""]
            guard titles.contains(where: { !$0.isEmpty && kpNorm($0) == wanted }) else { return false }
            let cardImdb = card["imdb_id"] as? String ?? ""
            let cardYear = Int(card["year"] as? String ?? "") ?? 0
            let slack = !imdb.isEmpty && cardImdb.isEmpty ? 0 : 1
            guard abs(cardYear - year) <= slack else { return false }
            if !cardImdb.isEmpty && !imdb.isEmpty && cardImdb != imdb { return false }
            return true
        }
        let ids = Set(hits.compactMap { $0["kp_id"] as? Int })
        return ids.count == 1 ? ids.first! : 0
    }

    private func answered(_ body: String) -> String {
        if let data = body.data(using: .utf8), let json = Alloha.jsonObject(data) {
            let status = json["status"] as? String
            let error = json["error_info"] as? String ?? ""
            if status == "success" || error.range(of: #"^not movies?$"#, options: .regularExpression) != nil { return body }
        }
        return ""
    }

    private func findKP(serial: Bool, imdb: String, tmdb: String, name: String, year: Int, token: String) async throws -> Int {
        let key = Alloha.jsonBody([serial, imdb, tmdb, Alloha.kpNorm(name), year])
        let keyString = String(decoding: key, as: UTF8.self)
        let now = Alloha.nowMs()
        if let had = kpKnown[keyString], had.byId || now - had.at < 24 * 3600 * 1000 { return had.kp }
        if let at = kpNone[keyString], now - at < 24 * 3600 * 1000 { return 0 }
        if let task = kpPending[keyString] { return try await task.value }
        let task = Task { () throws -> Int in
            do {
                var kp = 0
                var byId = false
                if !imdb.isEmpty {
                    let body = self.answered(try await self.apiGet(token, "imdb=" + imdb))
                    if body.isEmpty { throw AllohaError("alloha api: no answer") }
                    kp = Alloha.idCard(body, serial: serial, imdb: imdb)
                    if kp > 0 { byId = true }
                }
                if kp == 0 && !tmdb.isEmpty {
                    let body = self.answered(try await self.apiGet(token, "tmdb=" + tmdb))
                    if body.isEmpty { throw AllohaError("alloha api: no answer") }
                    kp = Alloha.idCard(body, serial: serial, imdb: imdb)
                    if kp > 0 { byId = true }
                }
                if kp == 0 && !name.isEmpty {
                    let body = self.answered(try await self.apiGet(token, "list=1&name=" + AllohaSign.encode(name)))
                    if body.isEmpty { throw AllohaError("alloha api: no answer") }
                    kp = Alloha.sureCard(Alloha.nameCards(body), serial: serial, name: name, year: year, imdb: imdb)
                }
                if kp > 0 { self.kpKnown[keyString] = (kp: kp, at: Alloha.nowMs(), byId: byId) }
                else { self.kpNone[keyString] = Alloha.nowMs() }
                self.kpPending.removeValue(forKey: keyString)
                return kp
            } catch {
                self.kpPending.removeValue(forKey: keyString)
                if let had = self.kpKnown[keyString] { return had.kp }
                throw error
            }
        }
        kpPending[keyString] = task
        return try await task.value
    }

    private static func kpQuery(_ params: [String: String]) -> (serial: Bool, imdb: String, tmdb: String, name: String, year: Int)? {
        let rawImdb = params["imdb"] ?? ""
        let imdb = rawImdb.range(of: #"^tt\d{1,10}$"#, options: .regularExpression) != nil ? rawImdb : ""
        let rawTmdb = params["tmdb"] ?? ""
        let tmdb = rawTmdb.range(of: #"^\d{1,10}$"#, options: .regularExpression) != nil ? rawTmdb : ""
        let name = String((params["name"] ?? "").trimmingCharacters(in: .whitespaces).prefix(200))
        guard !imdb.isEmpty || !tmdb.isEmpty || !name.isEmpty else { return nil }
        let year = Int(Double(params["year"] ?? "") ?? 0)
        return (params["type"] == "tv", imdb, tmdb, name, year)
    }

    // MARK: - Routes

    /// Alloha's own domains, or a page with its tokens on a public name: Alloha moves (standoffyc.com in December 2026), and
    /// kinobox names the new one before any list here does. Never a port, an address or a name of the local network.
    static func isAllowedIframe(_ src: String?) -> Bool {
        guard let src, let u = URLComponents(string: src),
              u.scheme?.lowercased() == "https", let host = u.host?.lowercased(), !host.isEmpty else { return false }
        if isOwnDomain(host) { return true }
        let local = [".local", ".lan", ".home", ".internal", ".arpa"]
        guard u.port == nil, !local.contains(where: host.hasSuffix), host.range(of: #"^([a-z0-9-]+\.)+[a-z]{2,}$"#, options: .regularExpression) != nil else { return false }
        let names = Set((u.queryItems ?? []).map { $0.name })
        return names.contains("token_movie") && names.contains("token")
    }

    private static func isOwnDomain(_ host: String) -> Bool {
        ["stravers.live", "standoffyc.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private func isSubtitleHost(_ target: URLComponents) -> Bool {
        guard target.scheme?.lowercased() == "https", target.port == nil,
              let host = target.host?.lowercased() else { return false }
        return host == "userplay.live" || host.hasSuffix(".userplay.live")
    }

    private static func text(_ status: Int, _ body: String, type: String = "text/plain; charset=utf-8") -> HTTPReply {
        HTTPReply(status: status, headers: ["Content-Type": type], body: Data(body.utf8))
    }

    /// 360p..2160p in that order, as the server lists them: a dictionary would give a random one.
    static func qualitiesJSON(_ labels: [String], base: String, src: String) -> String {
        let pairs = labels.map { label in
            let url = base + "/play.m3u8?q=" + label + "&url=" + AllohaSign.encode(src)
            return "\"\(label)p\":" + String(decoding: jsonBody(url), as: UTF8.self)
        }
        return "{" + pairs.joined(separator: ",") + "}"
    }

    private static func json(_ status: Int, _ object: Any) -> HTTPReply {
        text(status, String(decoding: jsonBody(object), as: UTF8.self), type: "application/json; charset=utf-8")
    }

    private static let emptyVTT = "WEBVTT\n\n"

    /// Handles the helper paths of alloha.mjs; nil when the path is not one of them.
    func route(path: String, params: [String: String], headers: [String: String], base: String) async -> HTTPReply? {
        switch path {
        case "/search", "/kp", "/names", "/page", "/tracks", "/play.m3u8", "/stream.m3u8", "/s", "/qualities", "/audios",
             "/voiceovers", "/subs", "/skips", "/sub.vtt":
            break
        default:
            return nil
        }
        // Any site open in a browser can ask this address: only our own page may name a domain which is not known here
        if let src = params["url"], let host = URLComponents(string: src)?.host?.lowercased(), !Alloha.isOwnDomain(host),
           headers["origin"] ?? base != base { return Alloha.text(403, "unknown host") }
        do {
            return try await dispatch(path: path, params: params, headers: headers, base: base)
        } catch {
            let message = (error as? AllohaError)?.message ?? error.localizedDescription
            print("alloha: \(path) \(message)")
            return Alloha.text(502, message)
        }
    }

    private func dispatch(path: String, params: [String: String], headers: [String: String], base: String) async throws -> HTTPReply {
        let src = params["url"]
        if path == "/search" {
            let t = tokenFor(sent: params["token"])
            if let keep = t.keep { keepToken(keep) }
            let query = Alloha.searchQuery(params)
            if query.isEmpty { return Alloha.text(400, "bad query") }
            let turbo = Turbo.ownEmbed(domain: params["domain"], id: params["id"], kinopoisk: params["kinopoisk"], imdb: params["imdb"])
            guard let turbo else {
                if t.token.isEmpty { return Alloha.text(503, "no ALLOHA_TOKEN") }
                return Alloha.json(200, ["data": Alloha.searchAnswer(try await apiGet(t.token, query))])
            }
            // Alloha failing must not take Turbo's answer with it
            let found = t.token.isEmpty ? [] : (try? await apiGet(t.token, query)).map(Alloha.searchAnswer) ?? []
            return Alloha.json(200, ["data": found + [["type": "Turbo", "iframeUrl": turbo]]])
        }
        if path == "/kp" {
            let token = tokenFor(sent: params["token"]).token
            guard let query = Alloha.kpQuery(params) else { return Alloha.text(400, "bad query") }
            if token.isEmpty { return Alloha.text(503, "no ALLOHA_TOKEN") }
            let kp = try await findKP(serial: query.serial, imdb: query.imdb, tmdb: query.tmdb, name: query.name, year: query.year, token: token)
            return Alloha.json(200, ["kp": kp])
        }
        if path == "/names" {
            let token = tokenFor(sent: params["token"]).token
            let name = String((params["name"] ?? "").trimmingCharacters(in: .whitespaces).prefix(200))
            if name.isEmpty { return Alloha.text(400, "bad query") }
            if token.isEmpty { return Alloha.text(503, "no ALLOHA_TOKEN") }
            let body = try await apiGet(token, "list=1&name=" + AllohaSign.encode(name))
            return Alloha.json(200, ["films": Alloha.nameCards(body)])
        }
        if path == "/page" || path == "/tracks" {
            guard Alloha.isAllowedIframe(src), let src else { return Alloha.text(400, "bad url") }
            let page = try await playerPage(src)
            return Alloha.text(page.status, page.fileListJSON, type: "application/json; charset=utf-8")
        }
        if path == "/play.m3u8" || path == "/stream.m3u8" {
            guard Alloha.isAllowedIframe(src), let src else { return Alloha.text(400, "bad url") }
            let want = params["q"].flatMap { $0.isEmpty ? nil : $0 } ?? AllohaSign.qualities.last!
            return Alloha.text(200, try await playlist(base, src, want), type: "application/vnd.apple.mpegurl")
        }
        if path == "/s" {
            guard Alloha.isAllowedIframe(src), let src else { return Alloha.text(400, "bad url") }
            let rawTarget = params["u"] ?? ""
            guard let target = URLComponents(string: rawTarget),
                  target.scheme?.lowercased() == "https", target.port == nil,
                  let host = target.host?.lowercased(), cdnHosts.contains(host),
                  let targetURL = URL(string: rawTarget) else {
                return Alloha.text(403, "unknown cdn host")
            }
            let targetString = targetURL.absoluteString
            let extra = headers["range"].map { ["Range": $0] } ?? [:]
            let want = params["q"] ?? ""
            try await revive(src, want)
            let up = try await cdnFetch(src, want, targetString, extra: extra, timeout: 45)
            let live = sessions[AllohaSign.episodeKey(src)]
            if let live, up.ok {
                // The newest segment of those that follow one another is the position the heartbeat reports.
                if let t = params["t"], let value = Double(t), value.isFinite, let n = params["n"].flatMap({ Int($0) }),
                   live.s.place.served(n) { live.s.pos = value }
                if let length = Double(up.headers["content-length"] ?? "") { live.s.bytes += length }
            }
            let type = up.headers["content-type"] ?? ""
            let pathname = URLComponents(string: targetString)?.path ?? ""
            let isPlaylist = type.range(of: "mpegurl", options: .caseInsensitive) != nil
                || pathname.range(of: #"\.m3u8$"#, options: .regularExpression) != nil
            if up.ok && isPlaylist {
                let text = up.text
                if text.contains("#EXTM3U") {
                    return Alloha.text(200, rewritePlaylist(text, targetString, base, src, want), type: "application/vnd.apple.mpegurl")
                }
                return Alloha.text(up.status, text, type: type.isEmpty ? "text/plain; charset=utf-8" : type)
            }
            var out: [String: String] = ["Content-Type": type.isEmpty ? "video/mp4" : type]
            for h in ["content-length", "content-range", "accept-ranges"] {
                if let value = up.headers[h] { out[h.capitalized] = value }
            }
            return HTTPReply(status: up.status, headers: out, body: up.body)
        }
        if path == "/qualities" {
            guard Alloha.isAllowedIframe(src), let src else { return Alloha.text(400, "bad url") }
            var labels = AllohaSign.qualities
            if params["real"] == "1" {
                let info = try await iframeInfo(src)
                let chosen = AllohaSign.sourceFor(info, src)
                labels = AllohaSign.qualities.filter { (chosen?.qualities[$0] ?? "").isEmpty == false }
            }
            return Alloha.text(200, Alloha.qualitiesJSON(labels, base: base, src: src), type: "application/json; charset=utf-8")
        }
        if path == "/audios" {
            guard Alloha.isAllowedIframe(src), let src else { return Alloha.text(400, "bad url") }
            let info = try await iframeInfo(src)
            let list: [[String: Any]] = info.sources.map { [
                "label": $0.label ?? NSNull(),
                "audioId": $0.audioId ?? NSNull(),
                "default": $0.isDefault,
            ] }
            return Alloha.json(200, list)
        }
        if path == "/voiceovers" {
            guard Alloha.isAllowedIframe(src), let src else { return Alloha.text(400, "bad url") }
            let info = try await iframeInfo(src)
            let chosen = AllohaSign.sourceFor(info, src)
            let bare = src.replacingOccurrences(of: "&audio=[^&]*", with: "", options: .regularExpression)
            let voices: [[String: Any]] = info.sources.compactMap { source in
                guard let label = source.label else { return nil }
                let s = AllohaSign.encode(bare + "&audio=" + AllohaSign.encode(label))
                let qualities: [[String: String]] = AllohaSign.qualities.filter { source.qualities[$0] != nil }.reversed().map { q in
                    ["name": q + "p", "url": base + "/play.m3u8?q=" + q + "&url=" + s]
                }
                return [
                    "id": AllohaSign.bareLabel(label),
                    "name": label,
                    "selected": source === chosen,
                    "url": base + "/stream.m3u8?url=" + s,
                    "qualities": qualities,
                ]
            }
            return Alloha.json(200, ["voiceovers": voices])
        }
        if path == "/subs" {
            guard Alloha.isAllowedIframe(src), let src else { return Alloha.text(400, "bad url") }
            let info = try await iframeInfo(src)
            let list = info.subtitles.map { ["label": $0.label, "default": $0.isDefault] as [String: Any] }
            return Alloha.json(200, list)
        }
        if path == "/skips" {
            guard Alloha.isAllowedIframe(src), let src else { return Alloha.text(400, "bad url") }
            let info = try await iframeInfo(src)
            func marks(_ list: [AllohaSkipMark]) -> [[String: Int]] {
                list.map { ["start_ms": $0.start_ms, "end_ms": $0.end_ms] }
            }
            return Alloha.json(200, ["intro": marks(info.skips.intro), "credits": marks(info.skips.credits)])
        }
        if path == "/sub.vtt" {
            guard Alloha.isAllowedIframe(src), let src else { return Alloha.text(400, "bad url") }
            let info = try await iframeInfo(src)
            let empty = Alloha.text(200, Alloha.emptyVTT, type: "text/vtt; charset=utf-8")
            guard let sub = info.subtitles.first(where: { $0.label == params["label"] }) else { return empty }
            guard let target = URLComponents(string: sub.src), isSubtitleHost(target) else { return empty }
            var h = Alloha.browser("cross-site")
            h["Accept"] = "*/*"
            h["Origin"] = info.origin
            h["Referer"] = info.src
            let up = try await get(sub.src, h)
            return up.ok ? Alloha.text(200, up.text, type: "text/vtt; charset=utf-8") : empty
        }
        return Alloha.text(404, "not found")
    }
}
