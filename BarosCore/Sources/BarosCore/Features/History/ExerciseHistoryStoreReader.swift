import CoreData
import Foundation
import SwiftData

/// Reads Exercise History straight from the store as plain values.
///
/// Walking `session.loggedExercises` and their `sets` runs one query per
/// relationship and builds a model for every set. Here SQLite counts the
/// completed sets, in two queries. The store is opened read-only, so this can't
/// change or migrate it. Whenever the store might not match the models, or can't
/// be read, this returns nil and the caller walks the models instead.
enum ExerciseHistoryStoreReader {
    static func entries(for sessions: [WorkoutSession]) -> [ExerciseHistoryAggregationEntry]? {
        guard let context = sessions.first?.modelContext,
              sessions.allSatisfy({ $0.modelContext === context }),
              !hasUnsavedHistory(in: context),
              context.container.configurations.count == 1,
              let configuration = context.container.configurations.first,
              !configuration.isStoredInMemoryOnly
        else { return nil }
        return try? entries(for: sessions, storeURL: configuration.url)
    }

    static func entries(for sessions: [WorkoutSession], storeURL: URL) throws -> [ExerciseHistoryAggregationEntry] {
        let rowsBySessionID = try readRows(storeURL: storeURL)
        return sessions.flatMap { session in
            let sessionID = session.id, startedAt = session.startedAt
            return (rowsBySessionID[sessionID] ?? []).sorted { $0.orderIndex < $1.orderIndex }.map { row in
                ExerciseHistoryAggregationEntry(
                    sessionID: sessionID,
                    startedAt: startedAt,
                    linkedExerciseID: row.exerciseID,
                    name: row.name,
                    equipmentRaw: row.equipmentRaw,
                    primaryMuscleGroupRaw: row.primaryMuscleGroupRaw,
                    completedSetCount: row.completedSetCount
                )
            }
        }
    }

    /// The store only has saved values, so unsaved ones need the walk. An active
    /// workout's own rows never count towards history, and it often has edits waiting.
    private static func hasUnsavedHistory(in context: ModelContext) -> Bool {
        guard context.hasChanges else { return false }
        let unsaved = context.insertedModelsArray + context.changedModelsArray + context.deletedModelsArray
        return unsaved.contains { model in
            switch model {
            case let session as WorkoutSession: session.status != .active
            case let loggedExercise as LoggedExercise: loggedExercise.session?.status != .active
            case let set as LoggedSet: set.loggedExercise?.session?.status != .active
            case is Exercise: true
            default: false
            }
        }
    }

    private struct Row: Sendable {
        let orderIndex: Int
        let exerciseID: UUID?
        let name: String
        let equipmentRaw: String?
        let primaryMuscleGroupRaw: String?
        let completedSetCount: Int
    }

    private struct UnreadableStore: Error {}

    private static func readRows(storeURL: URL) throws -> [UUID: [Row]] {
        guard let model = NSManagedObjectModel.makeManagedObjectModel(for: BarosSchema.models) else {
            throw UnreadableStore()
        }
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        // With no migration option, a store saved with another schema throws here.
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: storeURL,
            options: [NSReadOnlyPersistentStoreOption: true, NSPersistentHistoryTrackingKey: true]
        )
        defer { try? coordinator.remove(store) }
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        return try context.performAndWait {
            // Workouts are only saved on the main actor, which waits here, so nothing changes between the
            // queries. Pinning a query generation would write to the store.
            let setCounts = try completedSetCounts(in: context)
            return try rows(withCompletedSetCounts: setCounts, in: context)
        }
    }

    private static func completedSetCounts(in context: NSManagedObjectContext) throws -> [UUID: Int] {
        let count = NSExpressionDescription()
        count.name = "completedSetCount"
        count.expression = NSExpression(forFunction: "count:", arguments: [NSExpression(forKeyPath: "id")])
        count.expressionResultType = .integer64AttributeType

        let request = try fetchRequest(for: "LoggedSet", reading: ["loggedExercise.id"], in: context)
        request.predicate = NSPredicate(format: "isCompleted == YES AND deletedAt == nil AND loggedExercise != nil")
        request.propertiesToGroupBy = request.propertiesToFetch
        request.propertiesToFetch?.append(count)

        var counts: [UUID: Int] = [:]
        for row in try context.fetch(request) {
            guard let id = row["loggedExercise.id"] as? UUID, let count = row[count.name] as? Int else {
                throw UnreadableStore()
            }
            counts[id] = count
        }
        return counts
    }

    private static func rows(
        withCompletedSetCounts setCounts: [UUID: Int],
        in context: NSManagedObjectContext
    ) throws -> [UUID: [Row]] {
        let request = try fetchRequest(for: "LoggedExercise", reading: [
            "id", "orderIndex", "session.id", "hasSnapshotMetadata",
            "exerciseSnapshotName", "exerciseSnapshotEquipmentRaw", "exerciseSnapshotPrimaryMuscleGroupRaw",
            "exercise.id", "exercise.equipmentRaw", "exercise.primaryMuscleGroupRaw", "exercise.primaryMuscleRaw",
        ], in: context)
        request.predicate = NSPredicate(format: "deletedAt == nil AND session != nil")

        var rows: [UUID: [Row]] = [:]
        for row in try context.fetch(request) {
            guard let id = row["id"] as? UUID,
                  let sessionID = row["session.id"] as? UUID,
                  let orderIndex = row["orderIndex"] as? Int,
                  let hasSnapshotMetadata = row["hasSnapshotMetadata"] as? Bool,
                  let name = row["exerciseSnapshotName"] as? String,
                  let snapshotEquipmentRaw = row["exerciseSnapshotEquipmentRaw"] as? String,
                  let snapshotMuscleGroupRaw = row["exerciseSnapshotPrimaryMuscleGroupRaw"] as? String
            else { throw UnreadableStore() }
            guard let completedSetCount = setCounts[id] else { continue }

            // As `LoggedExercise.resolvedSnapshotEquipmentRaw` and its muscle group twin.
            var equipmentRaw: String? = snapshotEquipmentRaw
            var primaryMuscleGroupRaw: String? = snapshotMuscleGroupRaw
            if !hasSnapshotMetadata, snapshotEquipmentRaw == ExerciseEquipment.other.rawValue {
                equipmentRaw = row["exercise.equipmentRaw"] as? String
            }
            if !hasSnapshotMetadata, snapshotMuscleGroupRaw == ExerciseMuscleGroup.other.rawValue {
                primaryMuscleGroupRaw = (row["exercise.primaryMuscleGroupRaw"] as? String).map {
                    ExerciseMuscleGroup.stored(
                        groupRaw: $0, muscleRaw: row["exercise.primaryMuscleRaw"] as? String ?? ""
                    ).rawValue
                }
            }
            rows[sessionID, default: []].append(Row(
                orderIndex: orderIndex, exerciseID: row["exercise.id"] as? UUID, name: name,
                equipmentRaw: equipmentRaw, primaryMuscleGroupRaw: primaryMuscleGroupRaw,
                completedSetCount: completedSetCount
            ))
        }
        return rows
    }

    /// Core Data raises an exception, which Swift can't catch, for a name the
    /// model doesn't have. This throws instead.
    private static func fetchRequest(
        for entityName: String,
        reading keyPaths: [String],
        in context: NSManagedObjectContext
    ) throws -> NSFetchRequest<NSDictionary> {
        let entities = context.persistentStoreCoordinator?.managedObjectModel.entitiesByName ?? [:]
        for keyPath in keyPaths {
            var entity = entities[entityName]
            for name in keyPath.split(separator: ".") {
                guard let property = entity?.propertiesByName[String(name)] else { throw UnreadableStore() }
                entity = (property as? NSRelationshipDescription)?.destinationEntity
            }
        }
        let request = NSFetchRequest<NSDictionary>(entityName: entityName)
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = keyPaths
        return request
    }
}
