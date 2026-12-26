import Security
import XCTest

@testable import Waypost

final class KeychainTests: XCTestCase {
    private let store = KeychainTokenStore(
        service: "waypost.test", revocationService: "waypost.test.revoke")
    private let server = UUID()

    override func tearDown() {
        store.remove(for: server)
        for left in store.revocations() { store.forget(left.id) }
    }

    func testRevocationsAreKeptApartFromTheTokens() throws {
        XCTAssertEqual(store.revocations().count, 0)
        try store.set("in use", for: server)
        let since = Date(timeIntervalSince1970: 1_800_000_000)
        let two = ["one", "two"].map {
            Revocation(
                id: UUID(), server: server, token: $0,
                address: URL(string: "https://a.example/mc")!, since: since)
        }
        for revocation in two { try store.keep(revocation) }
        let kept = store.revocations().sorted { $0.token < $1.token }
        XCTAssertEqual(kept.map(\.id), two.map(\.id))
        XCTAssertEqual(kept.map(\.token), ["one", "two"])
        XCTAssertEqual(kept.map(\.address.absoluteString), Array(repeating: "https://a.example/mc", count: 2))
        XCTAssertEqual(kept.map(\.since), [since, since])
        store.forget(two[0].id)
        XCTAssertEqual(store.revocations().map(\.token), ["two"])
        XCTAssertEqual(store.token(for: server), "in use")
        store.remove(for: server)
        XCTAssertEqual(store.revocations().map(\.token), ["two"])
    }

    func testARevocationDoesNotPrintItsToken() {
        let revocation = Revocation(
            id: UUID(), server: server, token: "secret-one", address: Fixtures.base, since: Date())
        var dumped = ""
        dump(revocation, to: &dumped)
        for text in ["\(revocation)", String(reflecting: revocation), dumped] {
            XCTAssertFalse(text.contains("secret-one"))
        }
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
        try store.set("again", for: server)
        try store.keep(
            Revocation(id: server, server: server, token: "two", address: Fixtures.base, since: Date()))
        for service in ["waypost.test", "waypost.test.revoke"] {
            let query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword, kSecAttrService: service,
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
}
