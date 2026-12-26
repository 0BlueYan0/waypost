import Foundation
import Security

/// Where device tokens live. Nothing else may hold one.
protocol TokenStore: Sendable {
    func token(for server: UUID) -> String?
    func set(_ token: String, for server: UUID) throws
    func remove(for server: UUID)

    /// The tokens of servers that have left the list and still have to forget them.
    func revocations() -> [Revocation]
    func keep(_ revocation: Revocation) throws
    func forget(_ revocation: UUID)
}

/// A token this phone no longer uses, and the server that has to forget it. The printed and
/// reflected forms leave out the token.
struct Revocation: Codable, Identifiable, Sendable, CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable
{
    let id: UUID
    /// `server.id`, as the address may change.
    let server: UUID
    let token: String
    let address: URL
    let since: Date

    var description: String { "Revocation(\(id))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["id": id]) }
}

struct KeychainTokenStore: TokenStore {
    var service = "io.github.0blueyan0.waypost.token"
    var revocationService = "io.github.0blueyan0.waypost.revoke"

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
        let data = Data(token.utf8)
        // Not removed first: if the new one is refused, the old one has to stay.
        let status = SecItemUpdate(
            item(server) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound { return try add(data, as: item(server)) }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    private func add(_ data: Data, as item: [CFString: Any]) throws {
        var attributes = item
        attributes[kSecValueData] = data
        // Readable in the background later, and never copied to another device.
        attributes[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func remove(for server: UUID) {
        SecItemDelete(item(server) as CFDictionary)
    }

    // One item for each, so that adding one cannot lose the others.

    func revocations() -> [Revocation] {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: revocationService,
            kSecMatchLimit: kSecMatchLimitAll, kSecReturnData: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return [] }
        return (result as? [Data] ?? []).compactMap {
            try? JSONDecoder().decode(Revocation.self, from: $0)
        }
    }

    func keep(_ revocation: Revocation) throws {
        try add(
            JSONEncoder().encode(revocation), as: item(revocation.id, in: revocationService))
    }

    func forget(_ revocation: UUID) {
        SecItemDelete(item(revocation, in: revocationService) as CFDictionary)
    }

    private func item(_ id: UUID, in service: String? = nil) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service ?? self.service,
            kSecAttrAccount: id.uuidString,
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
    private var kept: [UUID: Revocation] = [:]

    func token(for server: UUID) -> String? { lock.withLock { tokens[server] } }
    func set(_ token: String, for server: UUID) { lock.withLock { tokens[server] = token } }
    func remove(for server: UUID) { lock.withLock { tokens[server] = nil } }
    func revocations() -> [Revocation] { lock.withLock { Array(kept.values) } }
    func keep(_ revocation: Revocation) { lock.withLock { kept[revocation.id] = revocation } }
    func forget(_ revocation: UUID) { lock.withLock { kept[revocation] = nil } }
}
