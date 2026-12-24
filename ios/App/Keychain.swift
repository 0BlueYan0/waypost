import Foundation
import Security

/// Where device tokens live. Nothing else may hold one.
protocol TokenStore: Sendable {
    func token(for server: UUID) -> String?
    func set(_ token: String, for server: UUID) throws
    func remove(for server: UUID)
}

struct KeychainTokenStore: TokenStore {
    var service = "io.github.0blueyan0.waypost.token"

    func token(for server: UUID) -> String? {
        var query = item(server)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func set(_ token: String, for server: UUID) throws {
        remove(for: server)
        var attributes = item(server)
        attributes[kSecValueData] = Data(token.utf8)
        // Readable in the background later, and never copied to another device.
        attributes[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func remove(for server: UUID) {
        SecItemDelete(item(server) as CFDictionary)
    }

    private func item(_ server: UUID) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service,
            kSecAttrAccount: server.uuidString,
        ]
    }
}

struct KeychainError: Error {
    let status: OSStatus
}

/// For tests and `-sample`.
final class MemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [UUID: String] = [:]

    func token(for server: UUID) -> String? { lock.withLock { tokens[server] } }
    func set(_ token: String, for server: UUID) { lock.withLock { tokens[server] = token } }
    func remove(for server: UUID) { lock.withLock { tokens[server] = nil } }
}
