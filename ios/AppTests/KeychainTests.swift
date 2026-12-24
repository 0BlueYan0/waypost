import Security
import XCTest

@testable import Waypost

final class KeychainTests: XCTestCase {
    private let store = KeychainTokenStore(service: "waypost.test")
    private let server = UUID()

    override func tearDown() {
        store.remove(for: server)
    }

    func testATokenIsStoredReplacedAndRemoved() throws {
        XCTAssertNil(store.token(for: server))
        try store.set("one", for: server)
        try store.set("two", for: server)
        XCTAssertEqual(store.token(for: server), "two")
        store.remove(for: server)
        XCTAssertNil(store.token(for: server))
    }

    func testATokenStaysOnThisDevice() throws {
        try store.set("one", for: server)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "waypost.test",
            kSecAttrAccount: server.uuidString, kSecReturnAttributes: true,
        ]
        var result: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &result), errSecSuccess)
        let attributes = try XCTUnwrap(result as? [String: Any])
        XCTAssertEqual(
            attributes[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }
}
