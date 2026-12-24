import WaypostKit
import XCTest

@testable import Waypost

final class PairInputTests: XCTestCase {
    func testAnAddressWithoutASchemeGetsHTTPS() {
        let link = PairInput.parse(address: " a.example/mc ", code: "abcd-2345")
        XCTAssertEqual(link?.base.absoluteString, "https://a.example/mc")
        XCTAssertEqual(link?.code, "ABCD2345")
    }

    func testPlainHTTPAndOddCodesAreRefused() {
        XCTAssertNil(PairInput.parse(address: "http://a.example", code: "ABCD2345"))
        XCTAssertNil(PairInput.parse(address: "a.example", code: "ABCD&u=x"))
        XCTAssertNil(PairInput.parse(address: "", code: "ABCD2345"))
    }

    func testFailuresAreToldApart() {
        XCTAssertEqual(PairFailure(APIError.codeExpired), .codeExpired)
        XCTAssertEqual(PairFailure(APIError.rateLimited(retryAfter: 9)), .paused)
        XCTAssertEqual(PairFailure(APIError.rateLimited(retryAfter: nil)), .tooManyTries)
        XCTAssertEqual(PairFailure(APIError.notAllowed), .notAllowed)
        XCTAssertEqual(PairFailure(APIError.network(.timedOut)), .unreachable)
    }
}
