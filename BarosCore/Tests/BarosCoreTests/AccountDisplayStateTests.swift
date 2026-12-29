import XCTest
@testable import BarosCore

final class AccountDisplayStateTests: XCTestCase {
    func testSignedOutStateOffersSignIn() {
        XCTAssertFalse(AccountDisplayState.signedOut.isSignedIn)
        XCTAssertEqual(AccountDisplayState.signedOut.actionTitle, "Sign in")
    }

    func testSignedInStatePrefersFullNameOverEmail() {
        let state = AccountDisplayState.signedIn(fullName: "Kevin Tatooles", email: "kevin@example.com")

        XCTAssertEqual(state.title, "Kevin Tatooles")
        XCTAssertEqual(state.subtitle, "kevin@example.com")
        XCTAssertEqual(state.actionTitle, "Manage account")
        XCTAssertTrue(state.isSignedIn)
        XCTAssertEqual(state.accessibilityLabel, "Kevin Tatooles, kevin@example.com")
    }

    func testSignedInStateFallsBackToEmail() {
        let state = AccountDisplayState.signedIn(fullName: "  ", email: "kevin@example.com")

        XCTAssertEqual(state.title, "kevin@example.com")
        XCTAssertEqual(state.subtitle, "Signed in")
        XCTAssertEqual(state.actionTitle, "Manage account")
        XCTAssertTrue(state.isSignedIn)
    }

    func testSignedInStateFallsBackToGenericAccountName() {
        let state = AccountDisplayState.signedIn(fullName: nil, email: nil)

        XCTAssertEqual(state.title, "Signed in")
        XCTAssertEqual(state.subtitle, "Account connected")
        XCTAssertEqual(state.actionTitle, "Manage account")
        XCTAssertTrue(state.isSignedIn)
    }
}
