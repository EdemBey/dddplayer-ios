import Foundation

/// The newest Lampa plugins from their site, as the server gives them (server/plugins.mjs of lampa-torbox): a fix of
/// a plugin needs no new version of the app. The site is silent or blocked: the last ones it gave, else the bundled copy.
actor Plugins {
    static let shared = Plugins()

    private static let site = URL(string: "https://edembey.github.io/lampa-torbox/ultra.js")!
    private static let every = 600.0 // seconds, the site's own cache time
    /// The bundle's last lines (tools/build-ultra.mjs there): it came whole.
    private static let end = Data("window.lx_ultra_done = true;\n}\n".utf8)

    typealias Answer = (status: Int, etag: String, body: Data)
    private let file: URL
    private let get: @Sendable (URLRequest) async throws -> Answer
    private let wait: Duration
    private var asked = Date.distantPast
    private var running: Task<Void, Never>?

    init(folder: URL = .cachesDirectory, wait: Duration = .seconds(3), get: @escaping @Sendable (URLRequest) async throws -> Answer = Plugins.load) {
        file = folder.appendingPathComponent("ultra.js")
        self.wait = wait
        self.get = get
    }

    private static func load(_ request: URLRequest) async throws -> Answer {
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        return (http?.statusCode ?? 0, http?.value(forHTTPHeaderField: "ETag") ?? "", data)
    }

    /// Nil: the bundled copy is to be served. A page is not kept longer than `wait`; a later answer is for the next one.
    func newest(now: Date = Date()) async -> Data? {
        if running == nil, now.timeIntervalSince(asked) >= Plugins.every {
            asked = now
            running = Task { await look(); running = nil }
        }
        if let running {
            await withCheckedContinuation { done in
                let once = Once(done)
                Task { await running.value; once.resume() }
                Task { try? await Task.sleep(for: wait); once.resume() }
            }
        }
        return saved?.body
    }

    /// The file keeps the version of the app too: a newer app brings newer plugins than an old download.
    private var saved: (etag: String, body: Data)? {
        guard let data = try? Data(contentsOf: file), let line = data.firstIndex(of: 10) else { return nil }
        let head = String(decoding: data[..<line], as: UTF8.self).split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        guard head.count == 2, head[0] == Release.current else { return nil }
        return (String(head[1]), Data(data[(line + 1)...]))
    }

    private func look() async {
        var request = URLRequest(url: Plugins.site, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        if let etag = saved?.etag, !etag.isEmpty { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        guard let answer = try? await get(request), answer.status == 200,
              answer.body.suffix(Plugins.end.count) == Plugins.end, !answer.etag.contains("\n") else { return }
        try? (Data("\(Release.current) \(answer.etag)\n".utf8) + answer.body).write(to: file, options: .atomic)
    }
}

/// Resumes a continuation by the first of several callers.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }
    func resume() {
        lock.lock()
        defer { lock.unlock() }
        continuation?.resume()
        continuation = nil
    }
}
