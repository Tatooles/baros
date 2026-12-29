import Foundation

struct WorkoutExportFileWriter {
    private let directory: URL
    private let calendar: Calendar

    init(
        directory: URL = FileManager.default.temporaryDirectory,
        calendar: Calendar = WorkoutExportFileWriter.makeCalendar()
    ) {
        self.directory = directory
        self.calendar = calendar
    }

    /// Writes a file only this export knows about, to be published or deleted once it is known
    /// whether the person still wants it.
    func writeDraft(csv: String) throws -> URL {
        let draft = directory.appendingPathComponent("\(UUID().uuidString).csv", isDirectory: false)
        try csv.write(to: draft, atomically: true, encoding: .utf8)
        return draft
    }

    /// Gives a draft the name the person sees, replacing an earlier export from the same day.
    func publish(_ draft: URL, now: Date = .now) throws -> URL {
        let url = directory.appendingPathComponent(filename(for: now), isDirectory: false)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        try FileManager.default.moveItem(at: draft, to: url)
        return url
    }

    private func filename(for date: Date) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        return String(format: "baros-workout-history-%04d-%02d-%02d.csv", year, month, day)
    }

    static func makeCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }
}
