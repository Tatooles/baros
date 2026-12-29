import UIKit
import XCTest
@testable import Baros
@testable import BarosCore

final class ExerciseEquipmentIconTests: XCTestCase {
    func testEveryEquipmentTypeHasAnIcon() {
        for equipment in ExerciseEquipment.allCases {
            XCTAssertNotNil(UIImage(named: equipment.iconName), equipment.iconName)
        }
    }
}
