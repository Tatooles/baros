import XCTest
@testable import BarosCore

final class WorkoutExportFileWriterTests: XCTestCase {
    func testPublishedDraftIsADatedCSVFileWithUTF8Contents() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        let writer = WorkoutExportFileWriter(directory: directory)
        _ = try writer.publish(writer.writeDraft(csv: "earlier export"), now: Date(timeIntervalSince1970: 0))
        let url = try writer.publish(writer.writeDraft(csv: "header\nvalue\n"), now: Date(timeIntervalSince1970: 0))

        XCTAssertEqual(url.lastPathComponent, "baros-workout-history-1970-01-01.csv")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "header\nvalue\n")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [url.lastPathComponent])
    }
}
