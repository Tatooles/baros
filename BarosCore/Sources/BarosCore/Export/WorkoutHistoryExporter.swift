import Foundation
import SwiftData

/// Writes the workout history file off the main actor, so a long history doesn't freeze the app.
public actor WorkoutHistoryExporter {
    /// Exports share one file name a day, so they run one at a time.
    public static let shared = WorkoutHistoryExporter()

    /// Returns nil when there is no completed workout to export. Throws `CancellationError` if the
    /// caller's task is cancelled, or if the Current Owner is no longer the one it started with.
    @MainActor
    public func export(
        from context: ModelContext,
        unit: MeasurementUnit,
        directory: URL = FileManager.default.temporaryDirectory,
        currentOwner: () -> String?
    ) async throws -> URL? {
        let owner = currentOwner()
        let url = if context.hasChanges {
            // Only this context can see its unsaved edits, and the file has to include them.
            try Self.writeFile(from: context, unit: unit, ownerTokenIdentifier: owner, directory: directory)
        } else {
            try await writeFile(
                from: context.container, unit: unit, ownerTokenIdentifier: owner, directory: directory
            )
        }
        try Task.checkCancellation()
        guard currentOwner() == owner else { throw CancellationError() }
        return url
    }

    private func writeFile(
        from container: ModelContainer,
        unit: MeasurementUnit,
        ownerTokenIdentifier: String?,
        directory: URL
    ) throws -> URL? {
        try Self.writeFile(
            from: ModelContext(container), unit: unit, ownerTokenIdentifier: ownerTokenIdentifier, directory: directory
        )
    }

    /// Reads each table once and joins the rows by ID. Following a relationship instead costs a query
    /// per workout and per exercise, and traps if another context deletes the row first, as Delete
    /// Local Data can while an export runs. Workouts come first so that one saved partway through is
    /// left out rather than exported without its sets.
    private static func writeFile(
        from context: ModelContext,
        unit: MeasurementUnit,
        ownerTokenIdentifier: String?,
        directory: URL
    ) throws -> URL? {
        try Task.checkCancellation()
        let sessions = WorkoutSession.visibleCompletedSessions(
            from: try context.fetch(FetchDescriptor<WorkoutSession>()),
            ownerTokenIdentifier: ownerTokenIdentifier
        )
        guard !sessions.isEmpty else { return nil }

        try Task.checkCancellation()
        let exercises = Dictionary(grouping: try context.fetch(FetchDescriptor<LoggedExercise>())) {
            $0.session?.persistentModelID
        }
        try Task.checkCancellation()
        let sets = Dictionary(grouping: try context.fetch(FetchDescriptor<LoggedSet>())) {
            $0.loggedExercise?.persistentModelID
        }

        let csv = WorkoutDataExportService().csv(
            for: sessions,
            unit: unit,
            ownerTokenIdentifier: ownerTokenIdentifier,
            exercises: { exercises[$0.persistentModelID] ?? [] },
            sets: { sets[$0.persistentModelID] ?? [] }
        )
        try Task.checkCancellation()
        return try WorkoutExportFileWriter(directory: directory).write(csv: csv)
    }
}
