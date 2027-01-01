import AetherEngine
import AetherEngineSMB
import Foundation
import SMBClient
import Security

/// A saved SMB network folder. The password lives in the Keychain, never in UserDefaults.
struct SmbServer: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var address: String
    var user: String = ""
    var domain: String = ""
}

/// Saved SMB servers and their passwords.
enum SmbServers {
    private static let key = "smb_servers"
    private static let service = "io.github.edembey.dddplayer.smb"

    static var list: [SmbServer] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([SmbServer].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    static func put(_ server: SmbServer, password: String) {
        var servers = list
        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            servers[index] = server
        } else {
            servers.append(server)
        }
        list = servers
        setPassword(password, for: server.id)
    }

    static func remove(_ id: String) {
        list = list.filter { $0.id != id }
        setPassword(nil, for: id)
    }

    static func password(for id: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func setPassword(_ password: String?, for id: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
        ]
        guard let password, !password.isEmpty else {
            SecItemDelete(query as CFDictionary)
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
    }

    /// The saved folder of the same server and share, if any.
    static func matching(_ address: SmbAddress) -> SmbServer? {
        list.first { server in
            guard let saved = SmbLogic.parseAddress(server.address) else { return false }
            return saved.host.caseInsensitiveCompare(address.host) == .orderedSame
                && saved.share.caseInsensitiveCompare(address.share) == .orderedSame
        }
    }
}

struct SmbEntry: Equatable, Sendable {
    let name: String
    let isDirectory: Bool
    let size: Int64
}

/// Folder listing and file access over SMB.
enum SmbBrowser {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Contents of a folder without "." and "..".
    static func list(_ address: SmbAddress, server: SmbServer? = nil) async throws -> [SmbEntry] {
        let server = server ?? SmbServers.matching(address)
        let client = if let port = address.port {
            SMBClient(host: address.host, port: port)
        } else {
            SMBClient(host: address.host)
        }
        let user = server?.user ?? ""
        let password = server.map { SmbServers.password(for: $0.id) } ?? ""
        let domain = server?.domain.trimmingCharacters(in: .whitespaces) ?? ""
        do {
            if !user.isEmpty {
                try await client.login(username: user, password: password, domain: domain.isEmpty ? nil : domain)
            } else {
                do {
                    try await client.login(username: "guest", password: nil)
                } catch {
                    try await client.login(username: nil, password: nil)
                }
            }
            try await client.connectShare(address.share)
            let files = try await client.listDirectory(path: address.path)
            let entries = files
                .filter { $0.name != "." && $0.name != ".." }
                .map { SmbEntry(name: $0.name, isDirectory: $0.isDirectory, size: Int64($0.size)) }
            try? await client.logoff()
            client.session.disconnect()
            return entries
        } catch {
            client.session.disconnect()
            throw Failure(message: error.localizedDescription)
        }
    }
}

/// Media sources for the player: the engine reads an SMB file through `SMBIOReader`.
enum SMBFiles {
    /// Call from Player before `engine.load`:
    /// `try await engine.load(source: SMBFiles.source(for: address), startPosition: position, options: options)`.
    static func source(for address: SmbAddress, server: SmbServer? = nil) async throws -> MediaSource {
        let saved = server ?? SmbServers.matching(address)
        let user = saved?.user ?? ""
        let password = saved.map { SmbServers.password(for: $0.id) } ?? ""
        let domain = saved?.domain ?? ""
        guard let url = address.url else { throw SmbBrowser.Failure(message: "Invalid SMB address") }
        let connection = try await SMBConnection.connect(
            server: url, share: address.share, path: address.path,
            user: user, password: password, domain: domain
        )
        // Ordinary media file, not an ISO/UDF disc image.
        return .custom(SMBIOReader(source: connection, discImageProbeEnabled: false))
    }
}

extension Player {
    /// Opens a file from an SMB folder through `SMBFiles.source(for:)`.
    /// Returns an error message when the server or file cannot be opened.
    func openSmb(address: SmbAddress, title: String) async -> String? {
        close()
        session = Session(source: .link(SmbLogic.format(address)), title: title)
        do {
            let source = try await SMBFiles.source(for: address)
            try await engine.load(source: source)
            return nil
        } catch {
            close()
            return error.localizedDescription
        }
    }
}
