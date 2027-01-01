import Foundation

/// A DLNA media server: name and description address; controlURL is the ContentDirectory service.
struct DlnaServer: Hashable, Codable, Identifiable, Sendable {
    var name: String
    var location: String
    var controlUrl: String
    var id: String { controlUrl }
}

/// A folder (container) or video (item) from the server catalogue.
struct DlnaEntry: Hashable, Sendable {
    var id: String
    var title: String
    var isContainer: Bool
    var url: String?
    var mimeType: String?
    var size: Int64 = 0
    var subtitleUrls: [String] = []
}

/// DLNA/UPnP protocol without third-party libraries: SSDP search, device description, Browse and DIDL-Lite parsing.
enum DlnaLogic {
    static let ssdpAddress = "239.255.255.250"
    static let ssdpPort: UInt16 = 1900
    static let mediaServer = "urn:schemas-upnp-org:device:MediaServer:1"
    static let searchTargets = [
        mediaServer,
        "urn:schemas-upnp-org:service:ContentDirectory:1",
        "upnp:rootdevice",
    ]
    private static let contentDirectory = "urn:schemas-upnp-org:service:ContentDirectory"
    static let browseAction = "\"urn:schemas-upnp-org:service:ContentDirectory:1#Browse\""
    static let rootId = "0"

    static func searchRequest(target: String = mediaServer, mx: Int = 2) -> String {
        "M-SEARCH * HTTP/1.1\r\n" +
            "HOST: \(ssdpAddress):\(ssdpPort)\r\n" +
            "MAN: \"ssdp:discover\"\r\n" +
            "MX: \(mx)\r\n" +
            "ST: \(target)\r\n\r\n"
    }

    static func parseLocation(_ response: String) -> String? {
        for raw in response.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.lowercased().hasPrefix("location:") {
                let value = line.dropFirst("location:".count).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    static func parseDeviceDescription(_ xml: String, location: String) -> DlnaServer? {
        guard let root = parseXML(xml) else { return nil }
        let name = root.descendants("friendlyName").first?.text.trimmingCharacters(in: .whitespaces) ?? ""
        let urlBase = root.descendants("URLBase").first?.text.trimmingCharacters(in: .whitespaces)
        let base = (urlBase?.isEmpty == false ? urlBase! : location)
        guard let service = root.descendants("service").first(where: {
            ($0.child("serviceType")?.text.trimmingCharacters(in: .whitespaces) ?? "").hasPrefix(contentDirectory)
        }) else { return nil }
        guard let control = service.child("controlURL")?.text.trimmingCharacters(in: .whitespaces), !control.isEmpty else { return nil }
        let fallback = URLComponents(string: location)?.host ?? location
        return DlnaServer(
            name: name.isEmpty ? fallback : name,
            location: location,
            controlUrl: resolve(base: base, path: control)
        )
    }

    static func browseRequest(objectId: String, start: Int = 0, count: Int = 0) -> String {
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
            "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" " +
            "s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body>" +
            "<u:Browse xmlns:u=\"urn:schemas-upnp-org:service:ContentDirectory:1\">" +
            "<ObjectID>\(escape(objectId))</ObjectID>" +
            "<BrowseFlag>BrowseDirectChildren</BrowseFlag>" +
            "<Filter>*</Filter>" +
            "<StartingIndex>\(start)</StartingIndex>" +
            "<RequestedCount>\(count)</RequestedCount>" +
            "<SortCriteria></SortCriteria>" +
            "</u:Browse></s:Body></s:Envelope>"
    }

    struct BrowseResult: Sendable {
        var entries: [DlnaEntry]
        var numberReturned: Int
        var totalMatches: Int
    }

    static func parseBrowseResponse(_ soap: String) -> BrowseResult? {
        guard let envelope = parseXML(soap),
              let didl = envelope.descendants("Result").first?.text else { return nil }
        let total = Int(envelope.descendants("TotalMatches").first?.text.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
        let returned = Int(envelope.descendants("NumberReturned").first?.text.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
        guard let doc = parseXML(didl) else { return BrowseResult(entries: [], numberReturned: returned, totalMatches: total) }
        var entries: [DlnaEntry] = []
        for container in doc.descendants("container") {
            let id = container.attributes["id"] ?? ""
            if !id.isEmpty {
                let title = container.child("title")?.text.trimmingCharacters(in: .whitespaces) ?? ""
                entries.append(DlnaEntry(id: id, title: title, isContainer: true))
            }
        }
        for item in doc.descendants("item") {
            let resources = item.children(named: "res")
            let video = resources.first { mime(of: $0)?.hasPrefix("video/") == true }
            guard let video, let url = video.text.trimmingCharacters(in: .whitespaces).nilIfEmpty else { continue }
            let subtitles = resources.filter { res in
                let m = mime(of: res) ?? ""
                return ["srt", "subrip", "vtt", "ssa", "ass"].contains { m.contains($0) }
            }.compactMap { $0.text.trimmingCharacters(in: .whitespaces).nilIfEmpty }
            entries.append(DlnaEntry(
                id: item.attributes["id"] ?? "",
                title: item.child("title")?.text.trimmingCharacters(in: .whitespaces) ?? "",
                isContainer: false,
                url: url,
                mimeType: mime(of: video),
                size: Int64(video.attributes["size"] ?? "") ?? 0,
                subtitleUrls: subtitles
            ))
        }
        return BrowseResult(entries: entries, numberReturned: returned, totalMatches: total)
    }

    private static func mime(of res: XMLNode) -> String? {
        let parts = (res.attributes["protocolInfo"] ?? "").split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count > 2 else { return nil }
        let value = parts[2].lowercased()
        return value.isEmpty || value == "*" ? nil : value
    }

    private static func resolve(base: String, path: String) -> String {
        URL(string: path, relativeTo: URL(string: base))?.absoluteURL.absoluteString ?? path
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func parseXML(_ xml: String) -> XMLNode? {
        let delegate = TreeBuilder()
        let parser = XMLParser(data: Data(xml.trimmingCharacters(in: .whitespacesAndNewlines).utf8))
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        guard parser.parse(), let root = delegate.root else { return nil }
        return root
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

private final class XMLNode {
    var name: String
    var attributes: [String: String]
    var children: [XMLNode] = []
    var text: String = ""

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    func descendants(_ name: String) -> [XMLNode] {
        var result: [XMLNode] = []
        for child in children {
            if child.name == name { result.append(child) }
            result.append(contentsOf: child.descendants(name))
        }
        return result
    }

    func children(named name: String) -> [XMLNode] { children.filter { $0.name == name } }
    func child(_ name: String) -> XMLNode? { children.first { $0.name == name } }
}

private final class TreeBuilder: NSObject, XMLParserDelegate {
    var root: XMLNode?
    private var stack: [XMLNode] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
        let node = XMLNode(name: name, attributes: attributeDict)
        if let parent = stack.last {
            parent.children.append(node)
        } else {
            root = node
        }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        _ = stack.popLast()
    }
}

/// Network part of DLNA: SSDP discovery and ContentDirectory Browse.
enum DlnaClient {
    private static let pageSize = 200
    private static let maxEntries = 5000

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Media servers that answered within the timeout.
    static func discover(timeout: Duration = .seconds(3)) async -> [DlnaServer] {
        let locations = await search(timeout: timeout)
        let quick = URLSession(configuration: sessionConfiguration(timeout: 4))
        var servers: [DlnaServer] = []
        await withTaskGroup(of: DlnaServer?.self) { group in
            for location in locations {
                group.addTask { await describe(location, session: quick) }
            }
            for await server in group {
                if let server { servers.append(server) }
            }
        }
        var seen = Set<String>()
        return servers.filter { seen.insert($0.controlUrl).inserted }.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Server by its device description address.
    static func describe(_ location: String, session: URLSession? = nil) async -> DlnaServer? {
        guard let url = URL(string: location) else { return nil }
        let client = session ?? URLSession(configuration: sessionConfiguration(timeout: 5))
        do {
            let (data, response) = try await client.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { return nil }
            return DlnaLogic.parseDeviceDescription(String(decoding: data, as: UTF8.self), location: location)
        } catch {
            return nil
        }
    }

    /// Contents of a folder (all pages), nil on error.
    static func browse(_ server: DlnaServer, objectId: String) async -> [DlnaEntry]? {
        guard let url = URL(string: server.controlUrl) else { return nil }
        let session = URLSession(configuration: sessionConfiguration(timeout: 15))
        var result: [DlnaEntry] = []
        var start = 0
        do {
            while true {
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue(DlnaLogic.browseAction, forHTTPHeaderField: "SOAPACTION")
                request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
                request.httpBody = Data(DlnaLogic.browseRequest(objectId: objectId, start: start, count: pageSize).utf8)
                let (data, response) = try await session.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                      let page = DlnaLogic.parseBrowseResponse(String(decoding: data, as: UTF8.self)) else { return nil }
                result.append(contentsOf: page.entries)
                start += page.numberReturned
                if page.numberReturned == 0 || start >= page.totalMatches || result.count >= maxEntries { break }
            }
            return result
        } catch {
            return nil
        }
    }

    private static func sessionConfiguration(timeout: TimeInterval) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 2
        return config
    }

    /// SSDP over a plain socket: a server answers from its own address, which a connection to the multicast address would drop.
    /// iOS lets only apps with a special entitlement send to the multicast address, and an app signed by the user has none:
    /// so the same question also goes to every address of the local network.
    /// shortcut: the network is taken as a /24; go by the netmask if servers in larger networks are not found
    private static func search(timeout: Duration) async -> [String] {
        await Task.detached { () -> [String] in
            let handle = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard handle >= 0 else { return [] }
            defer { close(handle) }
            var wait = timeval(tv_sec: 0, tv_usec: 200_000)
            setsockopt(handle, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
            let targets = [DlnaLogic.ssdpAddress] + localAddresses().flatMap { own -> [String] in
                let prefix = own.split(separator: ".").prefix(3).joined(separator: ".")
                return (1...254).map { "\(prefix).\($0)" }
            }
            let requests = DlnaLogic.searchTargets.map { Data(DlnaLogic.searchRequest(target: $0).utf8) }
            func ask() { for target in targets {
                var address = sockaddr_in()
                address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                address.sin_family = sa_family_t(AF_INET)
                address.sin_port = DlnaLogic.ssdpPort.bigEndian
                guard inet_pton(AF_INET, target, &address.sin_addr) == 1 else { continue }
                for request in requests {
                    _ = request.withUnsafeBytes { bytes in
                        withUnsafePointer(to: &address) { pointer in
                            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                                sendto(handle, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                            }
                        }
                    }
                }
            } }
            ask()
            var found = Set<String>()
            var buffer = [UInt8](repeating: 0, count: 8192)
            let end = ContinuousClock.now + timeout, second = ContinuousClock.now + timeout / 3
            var askedAgain = false
            while ContinuousClock.now < end {
                // UDP gets lost, and the first round goes nowhere while iOS asks the user about the local network
                if !askedAgain, ContinuousClock.now > second { askedAgain = true; ask() }
                let count = recv(handle, &buffer, buffer.count, 0)
                if count > 0, let location = DlnaLogic.parseLocation(String(decoding: buffer.prefix(count), as: UTF8.self)) { found.insert(location) }
            }
            return Array(found)
        }.value
    }

    /// Own IPv4 addresses in Wi-Fi and Ethernet, not those of the mobile network and VPN.
    private static func localAddresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        return sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap { item -> String? in
            guard let item = item?.pointee, let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  String(cString: item.ifa_name).hasPrefix("en") else { return nil }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            return String(cString: host)
        }
    }
}
