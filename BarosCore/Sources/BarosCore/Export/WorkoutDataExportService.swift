import Foundation

public struct WorkoutDataExportService {
    private let dateFormatter: ISO8601DateFormatter

    public init(dateFormatter: ISO8601DateFormatter = WorkoutDataExportService.makeDateFormatter()) {
        self.dateFormatter = dateFormatter
    }

    public static func makeDateFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }

    /// Reads a session's exercises and an exercise's sets from their relationships unless told
    /// otherwise. `WorkoutHistoryExporter` passes rows it has already fetched.
    func csv(
        for sessions: [WorkoutSession],
        unit: MeasurementUnit,
        ownerTokenIdentifier: String? = nil,
        exercises: (WorkoutSession) -> [LoggedExercise] = { $0.loggedExercises },
        sets: (LoggedExercise) -> [LoggedSet] = { $0.sets }
    ) -> String {
        var rows = [Self.header.joined(separator: ",")]

        for session in sortedCompletedSessions(from: sessions, ownerTokenIdentifier: ownerTokenIdentifier) {
            let loggedExercises = sorted(exercises(session))
            let supersets = Self.supersetNumbers(for: loggedExercises)
            let sessionID = session.id.uuidString
            let sessionFields = [
                formatDate(session.startedAt),
                Self.textField(session.title),
                Self.textField(session.notes)
            ].joined(separator: ",")

            for loggedExercise in loggedExercises {
                let ids = "\(sessionID),\(loggedExercise.id.uuidString)"
                let superset = supersets[loggedExercise.id].map(String.init) ?? ""
                let leadingFields = [
                    sessionFields,
                    String(loggedExercise.orderIndex + 1),
                    Self.textField(loggedExercise.exerciseSnapshotName),
                    Self.textField(loggedExercise.notes)
                ].joined(separator: ",")

                for set in sorted(sets(loggedExercise)) {
                    rows.append(row(for: set, leadingFields: leadingFields, ids: ids, superset: superset, unit: unit))
                }
            }
        }

        return rows.joined(separator: "\n") + "\n"
    }

    private static let header = [
        "workout_date",
        "workout_title",
        "workout_notes",
        "exercise_order",
        "exercise_name",
        "exercise_notes",
        "set_order",
        "set_kind",
        "is_completed",
        "weight",
        "reps",
        "unit",
        "rpe",
        "set_notes",
        "completed_at",
        "workout_id",
        "logged_exercise_id",
        "set_id",
        "superset",
        "duration_seconds"
    ]

    private static func supersetNumbers(for loggedExercises: [LoggedExercise]) -> [UUID: Int] {
        var numbers: [UUID: Int] = [:]
        let supersets = SupersetGrouping.blocks(loggedExercises, groupID: \.supersetGroupID).filter(\.isSuperset)
        for (index, block) in supersets.enumerated() {
            for member in block.members { numbers[member.id] = index + 1 }
        }
        return numbers
    }

    private func sortedCompletedSessions(
        from sessions: [WorkoutSession],
        ownerTokenIdentifier: String?
    ) -> [WorkoutSession] {
        WorkoutSession.visibleCompletedSessions(from: sessions, ownerTokenIdentifier: ownerTokenIdentifier)
            .sorted { lhs, rhs in
                if lhs.startedAt != rhs.startedAt {
                    return lhs.startedAt < rhs.startedAt
                }

                if lhs.title != rhs.title {
                    return lhs.title < rhs.title
                }

                return lhs.id.uuidString < rhs.id.uuidString
            }
    }

    private func sorted(_ loggedExercises: [LoggedExercise]) -> [LoggedExercise] {
        loggedExercises
            .filter { !$0.isDeleted }
            .sorted { lhs, rhs in
                if lhs.orderIndex != rhs.orderIndex {
                    return lhs.orderIndex < rhs.orderIndex
                }

                return lhs.id.uuidString < rhs.id.uuidString
            }
    }

    private func sorted(_ sets: [LoggedSet]) -> [LoggedSet] {
        sets
            .filter { !$0.isDeleted }
            .sorted { lhs, rhs in
                if lhs.orderIndex != rhs.orderIndex {
                    return lhs.orderIndex < rhs.orderIndex
                }

                return lhs.id.uuidString < rhs.id.uuidString
            }
    }

    /// Only the text columns can hold a character that needs quoting; the rest are numbers, dates,
    /// ids and fixed words.
    private func row(
        for set: LoggedSet,
        leadingFields: String,
        ids: String,
        superset: String,
        unit: MeasurementUnit
    ) -> String {
        let validWeight = WorkoutNumericInputPolicy.validatedWeight(set.weight)
        let validReps = WorkoutNumericInputPolicy.validatedReps(set.reps)
        let validRPE = WorkoutNumericInputPolicy.validatedRPE(set.rpe)

        return [
            leadingFields,
            String(set.orderIndex + 1),
            set.kind.rawValue,
            String(set.isCompleted),
            unit.displayWeight(fromCanonicalPounds: validWeight).map(Self.formatDouble) ?? "",
            validReps.map(String.init) ?? "",
            unit.rawValue,
            validRPE.map(Self.formatDouble) ?? "",
            Self.textField(set.notes),
            set.completedAt.map(formatDate) ?? "",
            ids,
            set.id.uuidString,
            superset,
            WorkoutNumericInputPolicy.validatedDuration(set.durationSeconds).map(String.init) ?? ""
        ].joined(separator: ",")
    }

    private func formatDate(_ date: Date) -> String {
        dateFormatter.string(from: date)
    }

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    private static func formatDouble(_ value: Double) -> String {
        let rounded = (value * 1_000).rounded() / 1_000
        var formatted = String(format: "%.3f", locale: posixLocale, rounded)

        while formatted.last == "0" {
            formatted.removeLast()
        }

        if formatted.last == "." {
            formatted.removeLast()
        }

        return formatted == "-0" ? "0" : formatted
    }

    private static func textField(_ value: String) -> String {
        value.isEmpty ? "" : escape(neutralizedText(value))
    }

    private static func escape(_ field: String) -> String {
        guard field.contains(",") || field.contains("\"") || field.contains("\n") || field.contains("\r") else {
            return field
        }

        return "\"\(field.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    private static func neutralizedText(_ value: String) -> String {
        let formulaCharacterIndex = value.firstIndex { character in
            !character.unicodeScalars.allSatisfy { CharacterSet.controlCharacters.contains($0) }
        }

        guard let formulaCharacterIndex,
              Self.formulaPrefixCharacters.contains(value[formulaCharacterIndex])
        else {
            return value
        }

        return "'\(value)"
    }

    private static let formulaPrefixCharacters: Set<Character> = ["=", "+", "-", "@", "＝", "＋", "－", "＠"]
}
