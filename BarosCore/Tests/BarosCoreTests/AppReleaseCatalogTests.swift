import XCTest
@testable import BarosCore

final class AppReleaseCatalogTests: XCTestCase {
    func testCatalogedVersionUsesItsDedicatedReleaseSheet() throws {
        let release = try XCTUnwrap(AppReleaseCatalog.release(for: "1.6")?.whatsNew)

        XCTAssertEqual(release.version, "1.6")
        XCTAssertEqual(release.sheetID, .version1_6)
        XCTAssertEqual(AppReleaseCatalog.latestWhatsNew(upTo: "1.6"), release)
    }

    func testVersionWithoutHighlightsOpensThePreviousReleaseHighlightsFromSettings() throws {
        XCTAssertNil(try XCTUnwrap(AppReleaseCatalog.release(for: "1.7")).whatsNew)
        XCTAssertEqual(AppReleaseCatalog.latestWhatsNew(upTo: "1.7")?.version, "1.6")
    }

    func testUncatalogedFutureVersionCanOpenLatestReleaseHighlightsFromSettings() throws {
        let release = try XCTUnwrap(AppReleaseCatalog.latestWhatsNew(upTo: "999.0"))

        XCTAssertEqual(release.version, "1.6")
    }

    func testUncatalogedOlderVersionCannotOpenNewerReleaseHighlightsFromSettings() {
        XCTAssertNil(AppReleaseCatalog.latestWhatsNew(upTo: "0.9"))
    }

    func testMalformedVersionCannotOpenReleaseHighlightsFromSettings() {
        XCTAssertNil(AppReleaseCatalog.latestWhatsNew(upTo: "not-a-version"))
    }

    func testNumericVersionsAndMalformedInput() {
        XCTAssertGreaterThan(AppVersion("1.10")!, AppVersion("1.9")!)
        XCTAssertEqual(AppVersion("1.5"), AppVersion("1.5.0"))
        XCTAssertEqual(AppVersion("0"), AppVersion("0.0"))
        XCTAssertLessThan(AppVersion("1.9.99")!, AppVersion("1.10")!)
        for value in ["", ".", "1.", ".1", "1..2", "1.5b1", "-1", " 1.5", "１.５", String(repeating: "9", count: 40)] {
            XCTAssertNil(AppVersion(value), value)
        }
    }
}
