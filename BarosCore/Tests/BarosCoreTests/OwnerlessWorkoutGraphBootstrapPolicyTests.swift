import SwiftData
import XCTest
@testable import BarosCore

@MainActor
final class OwnerlessWorkoutGraphBootstrapPolicyTests: XCTestCase {
    func testAnotherOwnersTemplateBlocksClaimingOwnerlessWorkouts() throws {
        let signer = "issuer|owner_a"
        let cases: [(name: String, templateOwner: String?, deletedAt: Date?, canBootstrap: Bool)] = [
            ("another owner's template", "issuer|owner_b", nil, false),
            ("another owner's deleted template", "issuer|owner_b", .now, false),
            ("the signer's own template", signer, nil, true),
            ("an unclaimed template", nil, nil, true),
        ]
        for testCase in cases {
            let container = try SwiftDataTestSupport.makeInMemoryContainer()
            let context = container.mainContext
            context.insert(WorkoutTemplate(
                name: "Push",
                syncOwnerTokenIdentifier: testCase.templateOwner,
                deletedAt: testCase.deletedAt
            ))
            try context.save()

            XCTAssertEqual(
                try OwnerlessWorkoutGraphBootstrapPolicy.canBootstrap(ownerTokenIdentifier: signer, context: context),
                testCase.canBootstrap,
                testCase.name
            )
        }
    }
}
