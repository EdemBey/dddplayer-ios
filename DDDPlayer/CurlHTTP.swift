import Foundation

struct CurlResponse {
    let status: Int
    let headers: [String: String]
    let setCookies: [String]
    let body: Data
    let finalURL: String
    let error: String?
}

/// HTTP through libcurl-impersonate: the TLS and HTTP/2 handshakes are Chrome's, and requests that only answer
/// browsers (kinobox) work without any token kept in the app.
enum CurlHTTP {
    static let impersonate = "chrome150"

    static var caBundle: String? {
        let root = Bundle.main.resourceURL
        for candidate in [root?.appendingPathComponent("cacert.pem"), LocalServer.webRoot?.appendingPathComponent("cacert.pem")] {
            if let path = candidate?.path, FileManager.default.fileExists(atPath: path) { return path }
        }
        return nil
    }

    private final class Context {
        var body = Data()
        var headers: [String: String] = [:]
        var setCookies: [String] = []
        var status = 0
    }

    private static let writeCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafeRawPointer?, Int) -> Int32 = { userdata, data, len in
        guard let userdata, let data else { return 0 }
        let ctx = Unmanaged<Context>.fromOpaque(userdata).takeUnretainedValue()
        ctx.body.append(data.assumingMemoryBound(to: UInt8.self), count: len)
        return 1
    }

    private static let headerCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, Int) -> Void = { userdata, line, len in
        guard let userdata, let line else { return }
        let ctx = Unmanaged<Context>.fromOpaque(userdata).takeUnretainedValue()
        let text = String(decoding: UnsafeBufferPointer(start: UnsafeRawPointer(line).assumingMemoryBound(to: UInt8.self), count: len), as: UTF8.self)
        let trimmed = text.trimmingCharacters(in: .newlines)
        if trimmed.hasPrefix("HTTP/") {
            ctx.headers = [:]
            ctx.setCookies = []
            let parts = trimmed.split(separator: " ", maxSplits: 2)
            if parts.count >= 2 { ctx.status = Int(parts[1]) ?? 0 }
            return
        }
        guard let colon = trimmed.firstIndex(of: ":") else { return }
        let name = trimmed[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if name == "set-cookie" {
            ctx.setCookies.append(value)
        } else if let old = ctx.headers[name] {
            ctx.headers[name] = old + ", " + value
        } else {
            ctx.headers[name] = value
        }
    }

    /// Blocking; call it off the main thread.
    static func perform(url: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil,
                        timeout: TimeInterval = 15, followRedirects: Bool = true, sharedCookies: Bool = true,
                        impersonate: String = CurlHTTP.impersonate, defaultHeaders: Bool = true) -> CurlResponse {
        let ctx = Context()
        let headerBlob = headers.map { $0.value.isEmpty ? "\($0.key):" : "\($0.key): \($0.value)" }.joined(separator: "\n")
        var errorBuffer = [CChar](repeating: 0, count: 512)
        var urlBuffer = [CChar](repeating: 0, count: 4096)

        var request = CurlShimRequest()
        let urlC = strdup(url)
        let methodC = strdup(method)
        let headersC = strdup(headerBlob)
        let caC: UnsafeMutablePointer<CChar>? = caBundle.flatMap { strdup($0) }
        let impersonateC = strdup(impersonate)
        defer {
            free(urlC); free(methodC); free(headersC); free(caC); free(impersonateC)
        }
        request.url = UnsafePointer(urlC)
        request.method = UnsafePointer(methodC)
        request.headers = UnsafePointer(headersC)
        request.ca_bundle = caC.map { UnsafePointer($0) }
        request.impersonate = UnsafePointer(impersonateC)
        request.default_headers = defaultHeaders ? 1 : 0
        request.follow_redirects = followRedirects ? 1 : 0
        request.shared_cookies = sharedCookies ? 1 : 0
        request.timeout = timeout
        request.write_cb = writeCallback
        request.header_cb = headerCallback
        request.userdata = Unmanaged.passUnretained(ctx).toOpaque()

        let result: Int32 = withExtendedLifetime((ctx, urlC, methodC, headersC, caC, impersonateC)) {
            if let body, !body.isEmpty {
                return body.withUnsafeBytes { raw in
                    request.body = raw.baseAddress
                    request.body_len = raw.count
                    return errorBuffer.withUnsafeMutableBufferPointer { err in
                        urlBuffer.withUnsafeMutableBufferPointer { final in
                            curl_shim_perform(&request, err.baseAddress, err.count, final.baseAddress, final.count)
                        }
                    }
                }
            }
            request.body = nil
            request.body_len = 0
            return errorBuffer.withUnsafeMutableBufferPointer { err in
                urlBuffer.withUnsafeMutableBufferPointer { final in
                    curl_shim_perform(&request, err.baseAddress, err.count, final.baseAddress, final.count)
                }
            }
        }
        if result != 0 {
            let message = String(cString: errorBuffer)
            return CurlResponse(status: Int(request.status), headers: [:], setCookies: [], body: ctx.body,
                                finalURL: "", error: message.isEmpty ? "curl error \(result)" : message)
        }
        let final = String(cString: urlBuffer)
        var headers = ctx.headers
        if headers["content-encoding"] != nil {
            // curl decoded the body, so the compressed length no longer applies
            headers.removeValue(forKey: "content-encoding")
            headers.removeValue(forKey: "content-length")
        }
        return CurlResponse(status: Int(request.status), headers: headers, setCookies: ctx.setCookies,
                            body: ctx.body, finalURL: final.isEmpty ? url : final, error: nil)
    }

    /// Async wrapper: the blocking transfer runs on a background task.
    static func fetch(url: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil,
                      timeout: TimeInterval = 15, followRedirects: Bool = true, sharedCookies: Bool = true,
                      impersonate: String = CurlHTTP.impersonate, defaultHeaders: Bool = true) async -> CurlResponse {
        await Task.detached(priority: .userInitiated) {
            perform(url: url, method: method, headers: headers, body: body, timeout: timeout,
                    followRedirects: followRedirects, sharedCookies: sharedCookies,
                    impersonate: impersonate, defaultHeaders: defaultHeaders)
        }.value
    }
}
