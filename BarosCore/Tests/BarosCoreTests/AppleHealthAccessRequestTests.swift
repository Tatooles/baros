import XCTest
@testable import BarosCore

final class AppleHealthAccessRequestTests: XCTestCase {
    func testAsksForAddedAccessOnlyWhenWorkoutsAreSavedAndNoneIsInProgress() {
        func asks(
            isSettingEnabled: Bool = true,
            authorization: AppleHealthAuthorization = .authorized,
            hasUnfinishedWorkout: Bool? = false,
            hasAskedThisLaunch: Bool = false
        ) -> Bool {
            AppleHealthAccessRequest.shouldAskForAddedAccess(
                isSettingEnabled: isSettingEnabled,
                authorization: authorization,
                hasUnfinishedWorkout: hasUnfinishedWorkout,
                hasAskedThisLaunch: hasAskedThisLaunch
            )
        }

        XCTAssertTrue(asks())
        XCTAssertFalse(asks(hasUnfinishedWorkout: true))
        XCTAssertFalse(asks(hasUnfinishedWorkout: nil), "An unknown workout state may be a workout")
        XCTAssertFalse(asks(isSettingEnabled: false))
        XCTAssertFalse(asks(authorization: .denied))
        XCTAssertFalse(asks(authorization: .notDetermined))
        XCTAssertFalse(asks(hasAskedThisLaunch: true))
    }

    func testTurningOnMidWorkoutAsksOnlyWhenWorkoutsCannotBeSavedYet() {
        XCTAssertTrue(AppleHealthAccessRequest.shouldAskWhenTurningOn(authorization: .notDetermined, hasUnfinishedWorkout: true))
        XCTAssertFalse(AppleHealthAccessRequest.shouldAskWhenTurningOn(authorization: .authorized, hasUnfinishedWorkout: true))
        XCTAssertFalse(AppleHealthAccessRequest.shouldAskWhenTurningOn(authorization: .authorized, hasUnfinishedWorkout: nil))
        XCTAssertTrue(AppleHealthAccessRequest.shouldAskWhenTurningOn(authorization: .authorized, hasUnfinishedWorkout: false))
    }
}
