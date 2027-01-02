import Foundation
import Network

struct HTTPReply {
    var status: Int
    var headers: [String: String] = [:]
    var body: Data = Data()
    /// name=value; attributes
    var cookies: [String] = []
}

/// The app's own Lampa helper: serves the bundled Lampa and plugins and the Alloha helper routes on loopback.
final class LocalServer: @unchecked Sendable {
    static let shared = LocalServer()
    static let preferredPort: UInt16 = 8790

    private let queue = DispatchQueue(label: "ddd.lampa.server", attributes: .concurrent)
    private var listener: NWListener?
    private var checkListeners: [String: NWListener] = [:]
    /// Turbo and the log of the player share the listeners
    private let checkLock = NSLock()
    /// Answers on the addresses of `openCheck` instead of Turbo's page: the log of the player (`LogShare`).
    var checkPage: (@Sendable (String) -> HTTPReply?)? {
        get { checkLock.withLock { logPage } }
        set { checkLock.withLock { logPage = newValue } }
    }
    private var logPage: (@Sendable (String) -> HTTPReply?)?
    private(set) var baseURL: URL?

    private init() {}

    static var webRoot: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("LampaWeb.bundle", isDirectory: true)
    }

    /// Starts once and returns the address Lampa is served at (port 8790 when free).
    @discardableResult
    func start() -> URL? {
        if let baseURL { return baseURL }
        for port in [LocalServer.preferredPort, 0] {
            guard let nwPort = NWEndpoint.Port(rawValue: port),
                  let loopback = IPv4Address("127.0.0.1") else { continue }
            do {
                let parameters = NWParameters.tcp
                parameters.allowLocalEndpointReuse = true
                parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(loopback), port: nwPort)
                if let (l, actual) = try listen(parameters, isCheck: false) {
                    listener = l
                    let url = URL(string: "http://127.0.0.1:\(actual)")!
                    baseURL = url
                    return url
                }
            } catch {
                continue
            }
        }
        return nil
    }

    private func listen(_ parameters: NWParameters, isCheck: Bool) throws -> (NWListener, UInt16)? {
        let l = try NWListener(using: parameters)
        let semaphore = DispatchSemaphore(value: 0)
        let state = StateBox()
        l.stateUpdateHandler = { value in
            switch value {
            case .ready:
                state.ready = true
                semaphore.signal()
            case .failed, .cancelled:
                semaphore.signal()
            default:
                break
            }
        }
        l.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.receive(connection, buffer: Data(), isCheck: isCheck)
        }
        l.start(queue: queue)
        _ = semaphore.wait(timeout: .now() + 2)
        if state.ready, let port = l.port?.rawValue, port != 0 { return (l, port) }
        l.cancel()
        return nil
    }

    /// Another address, where only the page of Turbo's checkbox answers. `host` is this device or its address in the home network.
    func openCheck(at host: String) -> String? {
        checkLock.lock()
        defer { checkLock.unlock() }
        if checkListeners[host]?.state != .ready {
            checkListeners[host]?.cancel()
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: .any)
            checkListeners[host] = try? listen(parameters, isCheck: true)?.0
        }
        return checkListeners[host]?.port.map { "http://\(host):\($0.rawValue)" }
    }

    /// Stays open while the log is on the screen.
    func closeCheck() {
        checkLock.lock()
        defer { checkLock.unlock() }
        guard logPage == nil else { return }
        checkListeners.values.forEach { $0.cancel() }
        checkListeners = [:]
    }

    private func receive(_ connection: NWConnection, buffer: Data, isCheck: Bool) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if buf.count > 64 * 1024 {
                self.send(HTTPReply(status: 413, headers: ["Content-Type": "text/plain; charset=utf-8"], body: Data("request too long".utf8)), on: connection)
                return
            }
            if let end = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buf[..<end.lowerBound], as: UTF8.self)
                var body = Data(buf[end.upperBound...])
                let length = LocalServer.requestLength(head)
                if isCheck, length > 256 * 1024 { connection.cancel(); return }
                if body.count < length {
                    self.receiveBody(connection, head: head, body: body, length: length, isCheck: isCheck)
                    return
                }
                if body.count > length { body = body.prefix(length) }
                self.handle(head, body: body, on: connection, isCheck: isCheck)
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                self.receive(connection, buffer: buf, isCheck: isCheck)
            }
        }
    }

    private func receiveBody(_ connection: NWConnection, head: String, body: Data, length: Int, isCheck: Bool) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buf = body
            if let data { buf.append(data) }
            if buf.count >= length {
                self.handle(head, body: buf.prefix(length), on: connection, isCheck: isCheck)
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                self.receiveBody(connection, head: head, body: buf, length: length, isCheck: isCheck)
            }
        }
    }

    private static func requestLength(_ head: String) -> Int {
        for line in head.split(separator: "\r\n").dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" else { continue }
            return max(0, Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0)
        }
        return 0
    }

    private func handle(_ head: String, body: Data, on connection: NWConnection, isCheck: Bool) {
        let lines = head.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { connection.cancel(); return }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { connection.cancel(); return }
        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if headers[name] == nil { headers[name] = value }
        }
        let (path, params) = LocalServer.parseTarget(target)
        let base = baseURL?.absoluteString ?? "http://127.0.0.1:\(listener?.port?.rawValue ?? 0)"
        Task { [weak self] in
            guard let self else { return }
            let reply = if isCheck, let page = self.checkPage?(path) {
                page
            } else if isCheck {
                await Turbo.shared.check(method: method, path: path, target: target, headers: headers, body: body)
            } else if let turbo = await Turbo.shared.route(path: path, target: target, params: params, headers: headers, base: base) {
                turbo
            } else {
                await self.route(method: method, path: path, params: params, headers: headers, body: body, base: base)
            }
            self.send(reply, on: connection, headOnly: method == "HEAD")
        }
    }

    private static func parseTarget(_ target: String) -> (String, [String: String]) {
        let pieces = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = String(pieces.first ?? "/")
        let path = rawPath.removingPercentEncoding ?? rawPath
        var params: [String: String] = [:]
        guard pieces.count == 2 else { return (path, params) }
        for pair in pieces[1].split(separator: "&", omittingEmptySubsequences: true) {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(kv.first ?? "").replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? ""
            let value = kv.count > 1 ? String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "" : ""
            if !key.isEmpty && params[key] == nil { params[key] = value }
        }
        return (path, params)
    }

    private func route(method: String, path: String, params: [String: String], headers: [String: String],
                       body: Data, base: String) async -> HTTPReply {
        if method == "OPTIONS" {
            return HTTPReply(status: 204, headers: [
                "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
                "Access-Control-Allow-Headers": headers["access-control-request-headers"] ?? "*",
            ])
        }
        if path == "/ultra.js", method == "GET" || method == "HEAD", let plugins = await Plugins.shared.newest() {
            return HTTPReply(status: 200, headers: [
                "Content-Type": LocalServer.mimeType("js"),
                "Cache-Control": "no-cache",
                "Content-Length": "\(plugins.count)",
            ], body: method == "HEAD" ? Data() : plugins)
        }
        if method == "GET" || method == "HEAD", let file = staticFile(path) {
            if let data = try? Data(contentsOf: file) {
                return HTTPReply(status: 200, headers: [
                    "Content-Type": LocalServer.mimeType(file.pathExtension),
                    "Cache-Control": "no-cache",
                    "Content-Length": "\(data.count)",
                ], body: method == "HEAD" ? Data() : data)
            }
        }
        if path == "/ts/torrents" {
            // Any site in a browser can send a POST to this address
            guard method == "POST", headers["origin"] ?? base == base else { return HTTPReply(status: 403) }
            return await TorrentServer.shared.answer(body)
        }
        if let reply = await Alloha.shared.route(path: path, params: params, headers: headers, base: base) {
            return reply
        }
        return HTTPReply(status: 404, headers: ["Content-Type": "text/plain; charset=utf-8"], body: Data("not found".utf8))
    }

    private func staticFile(_ path: String) -> URL? {
        guard let root = LocalServer.webRoot?.standardizedFileURL else { return nil }
        var rel = path
        if rel.hasSuffix("/") { rel += "index.html" }
        if rel == "/" { rel = "/index.html" }
        let file = root.appendingPathComponent(String(rel.drop(while: { $0 == "/" }))).standardizedFileURL
        guard file.path.hasPrefix(root.path + "/") else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDir), !isDir.boolValue else { return nil }
        return file
    }

    private static func mimeType(_ ext: String) -> String {
        switch ext.lowercased() {
        case "html": return "text/html; charset=utf-8"
        case "js": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "ico": return "image/x-icon"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "mp3": return "audio/mpeg"
        case "ogg": return "audio/ogg"
        case "wav": return "audio/wav"
        default: return "application/octet-stream"
        }
    }

    private func send(_ reply: HTTPReply, on connection: NWConnection, headOnly: Bool = false) {
        var headers = reply.headers
        headers["Access-Control-Allow-Origin"] = "*"
        headers["Access-Control-Allow-Private-Network"] = "true"
        headers["Connection"] = "close"
        if headers["Content-Length"] == nil { headers["Content-Length"] = "\(reply.body.count)" }
        if headers["Content-Type"] == nil && reply.status != 204 {
            headers["Content-Type"] = "text/plain; charset=utf-8"
        }
        var text = "HTTP/1.1 \(reply.status) \(LocalServer.reason(reply.status))\r\n"
        for (name, value) in headers { text += "\(name): \(value)\r\n" }
        for cookie in reply.cookies { text += "Set-Cookie: \(cookie)\r\n" }
        text += "\r\n"
        var data = Data(text.utf8)
        if !headOnly && reply.status != 204 { data.append(reply.body) }
        connection.send(content: data, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 204: return "No Content"
        case 206: return "Partial Content"
        case 302: return "Found"
        case 400: return "Bad Request"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 413: return "Payload Too Large"
        case 503: return "Service Unavailable"
        default: return status >= 500 ? "Bad Gateway" : "Status"
        }
    }
}

private final class StateBox: @unchecked Sendable {
    var ready = false
}
