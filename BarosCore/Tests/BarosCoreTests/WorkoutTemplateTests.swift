import SwiftData
import XCTest
@testable import BarosCore

private let owner = "issuer|owner_a"

@MainActor
final class WorkoutTemplateTests: XCTestCase {
    private var retainedContainers: [ModelContainer] = []

    func testCreateRecordsAnOwnedCreateAndNormalizesGrouping() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let bench = makeExercise("Bench Press", owner: owner)
        context.insert(bench)
        let lone = UUID()

        let template = try WorkoutTemplateMutationService().createTemplate(
            name: "Upper Day",
            entries: [WorkoutTemplateEntry(exercise: bench, supersetGroupID: lone)],
            ownerTokenIdentifier: owner,
            context: context,
            now: Date(timeIntervalSince1970: 100)
        )

        XCTAssertEqual(template.syncOwnerTokenIdentifier, owner)
        XCTAssertNil(template.entries[0].supersetGroupID, "a group of one is not a superset")
        let entries = try context.fetch(FetchDescriptor<SyncOutboxEntry>())
        XCTAssertEqual(entries.map(\.entityKind), [.workoutTemplate])
        XCTAssertEqual(entries.map(\.operation), [.create])
        XCTAssertEqual(entries.first?.ownerTokenIdentifier, owner)
    }

    func testUpdateWithoutChangesRecordsNothing() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let bench = makeExercise("Bench Press", owner: owner)
        context.insert(bench)
        let service = WorkoutTemplateMutationService()
        let template = try service.createTemplate(
            name: "Upper Day", entries: [WorkoutTemplateEntry(exercise: bench)],
            ownerTokenIdentifier: owner, context: context, now: Date(timeIntervalSince1970: 100)
        )
        try deleteOutbox(context)

        try service.updateTemplate(
            template, name: "Upper Day", entries: template.entries,
            ownerTokenIdentifier: owner, context: context, now: Date(timeIntervalSince1970: 200)
        )

        XCTAssertEqual(template.updatedAt, Date(timeIntervalSince1970: 100))
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testDeleteTombstonesAndRecordsADelete() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let service = WorkoutTemplateMutationService()
        let template = try service.createTemplate(
            name: "Upper Day", entries: [], ownerTokenIdentifier: owner,
            context: context, now: Date(timeIntervalSince1970: 100)
        )
        try deleteOutbox(context)

        try service.deleteTemplate(template, ownerTokenIdentifier: owner, context: context, now: Date(timeIntervalSince1970: 200))

        XCTAssertEqual(template.deletedAt, Date(timeIntervalSince1970: 200))
        XCTAssertEqual(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).map(\.operation), [.delete])
    }

    func testAnotherOwnersTemplateCannotBeEdited() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let template = WorkoutTemplate(name: "Theirs", syncOwnerTokenIdentifier: "issuer|owner_b")
        context.insert(template)

        XCTAssertThrowsError(try WorkoutTemplateMutationService().updateTemplate(
            template, name: "Mine", entries: [], ownerTokenIdentifier: owner, context: context
        ))
        XCTAssertEqual(template.name, "Theirs")
    }

    func testPushUploadsEntriesInOrderWithGrouping() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        context.insert(SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        ))
        let bench = makeExercise("Bench Press", owner: owner)
        let row = makeExercise("Row", owner: owner)
        context.insert(bench)
        context.insert(row)
        let group = UUID()
        let template = try WorkoutTemplateMutationService().createTemplate(
            name: "Upper Day",
            entries: [
                WorkoutTemplateEntry(exercise: bench, supersetGroupID: group),
                WorkoutTemplateEntry(exercise: row, supersetGroupID: group),
            ],
            ownerTokenIdentifier: owner,
            context: context
        )
        let client = FakeSyncClient()

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        let payload = try XCTUnwrap(client.upsertedWorkoutTemplates.first)
        XCTAssertEqual(payload.clientId, template.id.uuidString.lowercased())
        XCTAssertEqual(payload.name, "Upper Day")
        XCTAssertEqual(payload.entries.map(\.exerciseClientId), [bench.id, row.id].map { $0.uuidString.lowercased() })
        XCTAssertEqual(payload.entries.map(\.supersetGroupID), Array(repeating: group.uuidString.lowercased(), count: 2))
        XCTAssertEqual(client.fetchRequests.first?.cursors.workoutTemplates, 0)
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testPullInsertsUpdatesAndTombstonesTemplates() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let templateID = UUID()
        let exerciseID = UUID()
        let entryID = UUID()
        let client = FakeSyncClient()
        client.fetchResponses = [
            response(templates: [record(id: templateID, name: "Upper Day", updatedAt: 20, serverUpdatedAt: 40, entries: [
                entryPayload(id: entryID, exerciseID: exerciseID, name: "Bench Press"),
            ])]),
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        let template = try XCTUnwrap(context.fetch(FetchDescriptor<WorkoutTemplate>()).first)
        XCTAssertEqual(template.id, templateID)
        XCTAssertEqual(template.syncOwnerTokenIdentifier, owner)
        XCTAssertEqual(template.entries.map(\.id), [entryID])
        XCTAssertEqual(template.entries.first?.exerciseID, exerciseID, "kept even though the exercise hasn't arrived yet")
        let state = try SyncCursorState.state(for: owner, context: context)
        XCTAssertEqual(state.workoutTemplatesCursor, 40)

        client.fetchResponses = [
            response(templates: [record(id: templateID, name: "Upper Day", updatedAt: 30, deletedAt: 30, serverUpdatedAt: 50, entries: [])]),
        ]
        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(client.fetchRequests.last?.cursors.workoutTemplates, 40)
        XCTAssertEqual(template.deletedAt, Date(timeIntervalSince1970: 30))
        XCTAssertEqual(state.workoutTemplatesCursor, 50)
    }

    func testPullKeepsANewerLocalEdit() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let template = WorkoutTemplate(
            name: "Local Name", syncOwnerTokenIdentifier: owner,
            createdAt: Date(timeIntervalSince1970: 10), updatedAt: Date(timeIntervalSince1970: 100)
        )
        context.insert(template)
        let client = FakeSyncClient()
        client.fetchResponses = [
            response(templates: [record(id: template.id, name: "Remote Name", updatedAt: 50, serverUpdatedAt: 60, entries: [])]),
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(template.name, "Local Name")
    }

    func testSignInClaimsTemplatesMadeWhileSignedOut() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let template = try WorkoutTemplateMutationService().createTemplate(
            name: "Planned", entries: [], ownerTokenIdentifier: nil, context: context
        )
        let client = FakeSyncClient()

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(template.syncOwnerTokenIdentifier, owner)
        XCTAssertEqual(client.upsertedWorkoutTemplates.map(\.clientId), [template.id.uuidString.lowercased()])
    }

    func testMergingADuplicateSeedRepointsTemplateEntries() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        context.insert(SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        ))
        let canonical = makeExercise("Back Squat", owner: owner, seedIdentifier: "back-squat")
        let duplicate = makeExercise("Back Squat", owner: nil, seedIdentifier: "back-squat")
        context.insert(canonical)
        context.insert(duplicate)
        let template = try WorkoutTemplateMutationService().createTemplate(
            name: "Legs", entries: [WorkoutTemplateEntry(exercise: duplicate)],
            ownerTokenIdentifier: nil, context: context
        )
        let client = FakeSyncClient()

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(template.entries.map(\.exerciseID), [canonical.id])
        XCTAssertEqual(
            client.upsertedWorkoutTemplates.last?.entries.map(\.exerciseClientId),
            [canonical.id.uuidString.lowercased()]
        )
    }

    func testAdoptingARemoteSeedRepointsTemplateEntries() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let localBench = makeExercise("Bench Press", owner: nil, seedIdentifier: "bench-press")
        context.insert(localBench)
        let localID = localBench.id
        let template = try WorkoutTemplateMutationService().createTemplate(
            name: "Push", entries: [WorkoutTemplateEntry(exercise: localBench)],
            ownerTokenIdentifier: nil, context: context
        )
        let remoteID = UUID()
        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [ExerciseSyncRecord(
                    clientId: remoteID.uuidString.lowercased(),
                    createdAt: 10, updatedAt: 20, deletedAt: nil, serverUpdatedAt: 30,
                    seedIdentifier: "bench-press", name: "Bench Press", categoryRaw: "strength",
                    equipmentRaw: "barbell", primaryMuscleRaw: "Chest", primaryMuscleGroupRaw: "chest",
                    notes: "", isArchived: false, isSeeded: true
                )],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 30),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(localBench.id, remoteID)
        XCTAssertNotEqual(localID, remoteID)
        XCTAssertEqual(template.entries.map(\.exerciseID), [remoteID])
        XCTAssertEqual(
            client.upsertedWorkoutTemplates.last?.entries.map(\.exerciseClientId),
            [remoteID.uuidString.lowercased()]
        )
    }

    func testStartingFromATemplateCopiesExercisesWithFreshGroups() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let bench = makeExercise("Bench Press", owner: owner)
        let row = makeExercise("Row", owner: owner)
        let curl = makeExercise("Curl", owner: owner)
        [bench, row, curl].forEach(context.insert)
        let group = UUID()
        let template = WorkoutTemplate(
            name: "Upper Day",
            entries: [
                WorkoutTemplateEntry(exercise: bench),
                WorkoutTemplateEntry(exercise: row, supersetGroupID: group),
                WorkoutTemplateEntry(exercise: curl, supersetGroupID: group),
            ],
            syncOwnerTokenIdentifier: owner
        )
        context.insert(template)

        let session = try ActiveWorkoutEngine().startWorkout(fromTemplate: template, ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(session.title, "Upper Day")
        XCTAssertEqual(session.source, .template)
        XCTAssertNil(session.sourceSessionID)
        XCTAssertEqual(session.sourceTemplateID, template.id)
        XCTAssertEqual(session.status, .active)
        let exercises = session.sortedLoggedExercises
        XCTAssertEqual(exercises.map(\.exerciseSnapshotName), ["Bench Press", "Row", "Curl"])
        XCTAssertEqual(exercises.map { $0.exercise?.id }, [bench.id, row.id, curl.id])
        XCTAssertNil(exercises[0].supersetGroupID)
        XCTAssertNotNil(exercises[1].supersetGroupID)
        XCTAssertEqual(exercises[1].supersetGroupID, exercises[2].supersetGroupID)
        XCTAssertNotEqual(exercises[1].supersetGroupID, group, "the workout gets its own group id")
        XCTAssertEqual(exercises.map { $0.sortedSets.map(\.kind) }, Array(repeating: [.working], count: 3))
        XCTAssertEqual(template.entries[1].supersetGroupID, group, "starting never changes the template")
    }

    func testStartingFromATemplateUsesSetKindsFromHistory() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let bench = makeExercise("Bench Press", owner: owner)
        context.insert(bench)
        let past = WorkoutSession(
            title: "Old Push", startedAt: Date(timeIntervalSince1970: 100), endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100, status: .completed, source: .blank, syncOwnerTokenIdentifier: owner
        )
        let pastExercise = LoggedExercise(orderIndex: 0, exercise: bench)
        pastExercise.session = past
        past.loggedExercises.append(pastExercise)
        context.insert(past)
        context.insert(pastExercise)
        for (index, kind) in [SetKind.warmup, .working, .working].enumerated() {
            let set = LoggedSet(orderIndex: index, weight: 100, reps: 5, kind: kind, isCompleted: true)
            set.loggedExercise = pastExercise
            pastExercise.sets.append(set)
            context.insert(set)
        }
        let template = WorkoutTemplate(name: "Push", entries: [WorkoutTemplateEntry(exercise: bench)], syncOwnerTokenIdentifier: owner)
        context.insert(template)

        let session = try ActiveWorkoutEngine().startWorkout(fromTemplate: template, ownerTokenIdentifier: owner, context: context)

        let sets = try XCTUnwrap(session.sortedLoggedExercises.first?.sortedSets)
        XCTAssertEqual(sets.map(\.kind), [.warmup, .working, .working])
        XCTAssertTrue(sets.allSatisfy { $0.weight == nil && $0.reps == nil && !$0.isCompleted })
    }

    func testAnEntryWhoseExerciseIsGoneKeepsItsName() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let template = WorkoutTemplate(
            name: "Legs",
            entries: [WorkoutTemplateEntry(
                exerciseID: UUID(),
                exerciseSnapshotName: "Hack Squat",
                exerciseSnapshotEquipmentRaw: ExerciseEquipment.machine.rawValue,
                exerciseSnapshotPrimaryMuscleGroupRaw: ExerciseMuscleGroup.quads.rawValue
            )],
            syncOwnerTokenIdentifier: owner
        )
        context.insert(template)

        let session = try ActiveWorkoutEngine().startWorkout(fromTemplate: template, ownerTokenIdentifier: owner, context: context)

        let exercise = try XCTUnwrap(session.sortedLoggedExercises.first)
        XCTAssertNil(exercise.exercise)
        XCTAssertEqual(exercise.exerciseSnapshotName, "Hack Squat")
        XCTAssertEqual(exercise.exerciseSnapshotEquipmentRaw, ExerciseEquipment.machine.rawValue)
        XCTAssertEqual(exercise.sortedSets.map(\.kind), [.working])
    }

    func testADeletedExerciseIsNotLinkedWhenStarting() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let squat = makeExercise("Hack Squat", owner: owner)
        context.insert(squat)
        let template = WorkoutTemplate(
            name: "Legs", entries: [WorkoutTemplateEntry(exercise: squat)], syncOwnerTokenIdentifier: owner
        )
        context.insert(template)
        squat.deletedAt = .now

        let session = try ActiveWorkoutEngine().startWorkout(fromTemplate: template, ownerTokenIdentifier: owner, context: context)

        let exercise = try XCTUnwrap(session.sortedLoggedExercises.first)
        XCTAssertNil(exercise.exercise)
        XCTAssertEqual(exercise.exerciseSnapshotName, "Hack Squat")
    }

    func testDeletedOrOtherOwnersTemplatesCannotStart() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let deleted = WorkoutTemplate(name: "Old", syncOwnerTokenIdentifier: owner, deletedAt: .now)
        let theirs = WorkoutTemplate(name: "Theirs", syncOwnerTokenIdentifier: "issuer|owner_b")
        context.insert(deleted)
        context.insert(theirs)
        let engine = ActiveWorkoutEngine()

        for template in [deleted, theirs] {
            XCTAssertThrowsError(try engine.startWorkout(fromTemplate: template, ownerTokenIdentifier: owner, context: context)) {
                XCTAssertEqual($0 as? ActiveWorkoutEngineError, .templateUnavailable)
            }
        }
        XCTAssertTrue(try context.fetch(FetchDescriptor<WorkoutSession>()).isEmpty)
    }

    func testDraftNeedsANameAndAnExercise() {
        let bench = makeExercise("Bench Press", owner: owner)
        var draft = WorkoutTemplateDraft(template: nil)
        XCTAssertFalse(draft.canSave)

        draft.name = "   "
        draft.append([bench])
        XCTAssertFalse(draft.canSave)

        draft.name = "  Push Day "
        XCTAssertTrue(draft.canSave)
        XCTAssertEqual(draft.trimmedName, "Push Day")

        draft.list.remove([draft.entries[0].id])
        XCTAssertFalse(draft.canSave)
    }

    func testDraftReorderKeepsEntriesAndGrouping() {
        let group = UUID()
        let entries = ["A", "B", "C"].map {
            WorkoutTemplateEntry(
                exerciseID: UUID(), exerciseSnapshotName: $0, exerciseSnapshotEquipmentRaw: "barbell",
                exerciseSnapshotPrimaryMuscleGroupRaw: "chest", supersetGroupID: $0 == "C" ? nil : group
            )
        }
        var draft = WorkoutTemplateDraft(template: WorkoutTemplate(name: "T", entries: entries))

        draft.list.reorder([entries[2].id, entries[0].id, entries[1].id])

        XCTAssertEqual(draft.entries, [entries[2], entries[0], entries[1]])
    }

    func testDraftAddsAsASupersetAndRegroups() {
        let exercises = ["A", "B", "C"].map { makeExercise($0, owner: owner) }
        var draft = WorkoutTemplateDraft(template: nil)

        draft.append(Array(exercises[..<1]), asSuperset: true)
        XCTAssertNil(draft.entries[0].supersetGroupID, "One exercise is never a superset")
        draft.append(Array(exercises[1...]), asSuperset: true)
        XCTAssertNotNil(draft.entries[1].supersetGroupID)
        XCTAssertEqual(draft.entries[1].supersetGroupID, draft.entries[2].supersetGroupID)

        draft.list.regroup(SupersetGrouping.togglingLink(draft.entries.map(\.supersetGroupID), below: 0))
        XCTAssertEqual(Set(draft.entries.map(\.supersetGroupID)).count, 1, "A joins B and C")
        XCTAssertNotNil(draft.entries[0].supersetGroupID)
    }

    func testDraftDropsASupersetOfOneAndSkipsExercisesAlreadyListed() {
        let exercises = ["A", "B", "C"].map { makeExercise($0, owner: owner) }
        var draft = WorkoutTemplateDraft(template: nil)
        draft.append(Array(exercises[..<2]), asSuperset: true)

        draft.append([exercises[0], exercises[2], exercises[2]])
        XCTAssertEqual(draft.entries.map(\.exerciseID), exercises.map(\.id), "Each exercise is listed once")

        draft.list.remove([draft.entries[0].id])
        XCTAssertEqual(draft.entries.map(\.supersetGroupID), [nil, nil], "A pair cut to one is no superset")
    }

    func testDraftDiffersFromTheOpenedOneByItsNameOrItsList() {
        var opened = WorkoutTemplateDraft(template: nil)
        opened.append(["A", "B"].map { makeExercise($0, owner: owner) })
        var draft = opened

        draft.list.regroup(SupersetGrouping.togglingLink(draft.entries.map(\.supersetGroupID), below: 0))
        XCTAssertTrue(draft.differs(from: opened))
        draft.list = opened.list
        XCTAssertFalse(draft.differs(from: opened), "An undone edit leaves nothing to discard")

        draft.name = "Push"
        XCTAssertTrue(draft.differs(from: opened))
    }

    func testDraftRefreshesSnapshotsFromTheLibraryAndKeepsMissingExercises() {
        let bench = makeExercise("Bench Press", owner: owner)
        let group = UUID()
        let draft = WorkoutTemplateDraft(name: "Push", entries: [
            WorkoutTemplateEntry(exercise: bench, supersetGroupID: group),
            WorkoutTemplateEntry(
                exerciseID: UUID(), exerciseSnapshotName: "Deleted Lift",
                exerciseSnapshotEquipmentRaw: "cable", exerciseSnapshotPrimaryMuscleGroupRaw: "lats"
            )
        ])
        bench.name = "Paused Bench Press"

        let refreshed = draft.refreshedEntries(exercisesByID: [bench.id: bench])

        XCTAssertEqual(refreshed[0].id, draft.entries[0].id)
        XCTAssertEqual(refreshed[0].exerciseSnapshotName, "Paused Bench Press")
        XCTAssertEqual(refreshed[0].supersetGroupID, group)
        XCTAssertEqual(refreshed[1], draft.entries[1])
    }

    func testVisibleTemplatesHideOtherOwnersAndDeletedAndSortNaturally() {
        let templates = [
            WorkoutTemplate(name: "Week 10", syncOwnerTokenIdentifier: owner),
            WorkoutTemplate(name: "week 2", syncOwnerTokenIdentifier: owner),
            WorkoutTemplate(name: "Deleted", syncOwnerTokenIdentifier: owner, deletedAt: .now),
            WorkoutTemplate(name: "Theirs", syncOwnerTokenIdentifier: "issuer|other"),
        ]

        XCTAssertEqual(templates.visible(to: owner).map(\.name), ["week 2", "Week 10"])
    }

    func testTemplateLookupsSkipDeletedExercisesAndOtherOwners() {
        let bench = makeExercise("Bench Press", owner: owner)
        let deleted = makeExercise("Hack Squat", owner: owner)
        deleted.deletedAt = .now
        let otherOwners = makeExercise("Curl", owner: "issuer|owner_b")

        let visible = [bench, deleted, otherOwners].visibleByID(to: owner)

        XCTAssertEqual(Set(visible.keys), [bench.id])
    }

    func testTemplateRowUsesTheLibraryNameAndFallsBackToTheSnapshot() {
        let bench = makeExercise("Bench Press", owner: owner)
        let entry = WorkoutTemplateEntry(exercise: bench)
        bench.name = "Close-Grip Bench"
        let missing = WorkoutTemplateEntry(
            exerciseID: UUID(), exerciseSnapshotName: "Deleted Lift",
            exerciseSnapshotEquipmentRaw: "cable", exerciseSnapshotPrimaryMuscleGroupRaw: "lats"
        )

        let items = TemplateExerciseItem.items(for: [entry, missing], exercisesByID: [bench.id: bench])

        XCTAssertEqual(items.map(\.name), ["Close-Grip Bench", "Deleted Lift"])
        XCTAssertNil(items[0].trailingDetail)
        XCTAssertEqual(items[1].metadata, "Cable • Lats")
    }

    func testSavingAWorkoutCopiesItsExercisesInOrderWithFreshGroups() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let bench = makeExercise("Bench Press", owner: owner)
        let row = makeExercise("Row", owner: owner)
        let curl = makeExercise("Curl", owner: owner)
        let fly = makeExercise("Fly", owner: owner)
        [bench, row, curl, fly].forEach(context.insert)
        let group = UUID()
        let session = WorkoutSession(title: "Upper Day", startedAt: .now, status: .completed, source: .blank, syncOwnerTokenIdentifier: owner)
        context.insert(session)
        for loggedExercise in [
            LoggedExercise(orderIndex: 3, exercise: curl, supersetGroupID: group),
            LoggedExercise(orderIndex: 0, exercise: bench),
            LoggedExercise(orderIndex: 1, exercise: fly, deletedAt: .now),
            LoggedExercise(orderIndex: 2, exercise: row, supersetGroupID: group),
        ] {
            loggedExercise.session = session
            session.loggedExercises.append(loggedExercise)
            context.insert(loggedExercise)
        }

        let entries = WorkoutTemplateEntry.entries(copying: session)

        XCTAssertEqual(entries.map(\.exerciseSnapshotName), ["Bench Press", "Row", "Curl"])
        XCTAssertEqual(entries.map(\.exerciseID), [bench.id, row.id, curl.id])
        XCTAssertNil(entries[0].supersetGroupID)
        XCTAssertNotNil(entries[1].supersetGroupID)
        XCTAssertEqual(entries[1].supersetGroupID, entries[2].supersetGroupID)
        XCTAssertNotEqual(entries[1].supersetGroupID, group, "the template gets its own group id")
        XCTAssertEqual(Set(entries.map(\.id)).count, 3)
    }

    func testSavingAWorkoutUsesCurrentLibraryNamesAndKeepsDeletedExercisesByName() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let renamed = makeExercise("Incline Press", owner: owner)
        let deleted = makeExercise("Hack Squat", owner: owner)
        deleted.deletedAt = .now
        [renamed, deleted].forEach(context.insert)
        let session = WorkoutSession(title: "Mixed", startedAt: .now, status: .completed, source: .blank, syncOwnerTokenIdentifier: owner)
        context.insert(session)
        for loggedExercise in [
            LoggedExercise(orderIndex: 0, exercise: renamed, exerciseSnapshotName: "Incline Bench"),
            LoggedExercise(
                orderIndex: 1, exercise: deleted, exerciseSnapshotName: "Hack Squat",
                exerciseSnapshotEquipmentRaw: ExerciseEquipment.machine.rawValue,
                exerciseSnapshotPrimaryMuscleGroupRaw: ExerciseMuscleGroup.quads.rawValue
            ),
        ] {
            loggedExercise.session = session
            session.loggedExercises.append(loggedExercise)
            context.insert(loggedExercise)
        }

        let entries = WorkoutTemplateEntry.entries(copying: session)

        XCTAssertEqual(entries[0].exerciseID, renamed.id)
        XCTAssertEqual(entries[0].exerciseSnapshotName, "Incline Press")
        XCTAssertNil(entries[1].exerciseID)
        XCTAssertEqual(entries[1].exerciseSnapshotName, "Hack Squat")
        XCTAssertEqual(entries[1].exerciseSnapshotEquipmentRaw, ExerciseEquipment.machine.rawValue)
        XCTAssertEqual(entries[1].exerciseSnapshotPrimaryMuscleGroupRaw, ExerciseMuscleGroup.quads.rawValue)
    }

    func testSavingALegacyWorkoutKeepsMetadataResolvedFromADeletedExercise() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let deleted = makeExercise("Hack Squat", owner: owner)
        deleted.deletedAt = .now
        context.insert(deleted)
        let session = WorkoutSession(title: "Old", startedAt: .now, status: .completed, source: .blank, syncOwnerTokenIdentifier: owner)
        context.insert(session)
        let legacy = LoggedExercise(
            orderIndex: 0, exercise: deleted, exerciseSnapshotName: "Hack Squat",
            exerciseSnapshotEquipmentRaw: ExerciseEquipment.other.rawValue,
            exerciseSnapshotPrimaryMuscleGroupRaw: ExerciseMuscleGroup.other.rawValue
        )
        legacy.hasSnapshotMetadata = false
        legacy.session = session
        session.loggedExercises.append(legacy)
        context.insert(legacy)

        let entry = try XCTUnwrap(WorkoutTemplateEntry.entries(copying: session).first)

        XCTAssertNil(entry.exerciseID)
        XCTAssertEqual(entry.exerciseSnapshotEquipmentRaw, deleted.equipmentRaw)
        XCTAssertEqual(entry.exerciseSnapshotPrimaryMuscleGroupRaw, deleted.primaryMuscleGroupRaw)
    }

    func testHistorysSaveAsTemplateStartsANamedDraft() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let bench = makeExercise("Bench Press", owner: owner)
        context.insert(bench)
        let session = WorkoutSession(title: "Push Day", startedAt: .now, status: .completed, source: .blank, syncOwnerTokenIdentifier: owner)
        context.insert(session)
        let loggedExercise = LoggedExercise(orderIndex: 0, exercise: bench)
        loggedExercise.session = session
        session.loggedExercises.append(loggedExercise)
        context.insert(loggedExercise)

        let draft = NewTemplateFromWorkout(session: session).draft

        XCTAssertEqual(draft.name, "Push Day")
        XCTAssertEqual(draft.entries.map(\.exerciseID), [bench.id])
        XCTAssertTrue(draft.canSave)
    }

    func testFinishOffersNothingForAnUnchangedTemplateWorkout() throws {
        let (context, template) = try makeSupersetTemplate()
        let session = try ActiveWorkoutEngine().startWorkout(fromTemplate: template, ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(offer(for: session, in: context), FinishTemplateOffer.none)
    }

    func testFinishOffersUpdateWhenATemplateWorkoutChanged() throws {
        let (context, template) = try makeSupersetTemplate()
        let engine = ActiveWorkoutEngine()

        let dropped = try engine.startWorkout(fromTemplate: template, ownerTokenIdentifier: owner, context: context)
        dropped.sortedLoggedExercises[0].deletedAt = .now
        XCTAssertEqual(offer(for: dropped, in: context), .updateOrSaveAsNew(template))
        try engine.discardWorkout(dropped, context: context)

        let ungrouped = try engine.startWorkout(fromTemplate: template, ownerTokenIdentifier: owner, context: context)
        ungrouped.sortedLoggedExercises.forEach { $0.supersetGroupID = nil }
        XCTAssertEqual(offer(for: ungrouped, in: context), .updateOrSaveAsNew(template))
        try engine.discardWorkout(ungrouped, context: context)

        let reordered = try engine.startWorkout(fromTemplate: template, ownerTokenIdentifier: owner, context: context)
        let exercises = reordered.sortedLoggedExercises
        exercises[0].orderIndex = 5
        XCTAssertEqual(offer(for: reordered, in: context), .updateOrSaveAsNew(template))
    }

    func testFinishOffersTheSwitchWithoutALiveSourceTemplate() throws {
        let (context, template) = try makeSupersetTemplate()
        let engine = ActiveWorkoutEngine()
        let session = try engine.startWorkout(fromTemplate: template, ownerTokenIdentifier: owner, context: context)
        session.sortedLoggedExercises[0].deletedAt = .now

        session.sourceTemplateID = nil
        XCTAssertEqual(offer(for: session, in: context), .saveAsNew, "a template workout from before the link")

        session.sourceTemplateID = template.id
        template.deletedAt = .now
        XCTAssertEqual(offer(for: session, in: context), .saveAsNew, "its template was deleted")
    }

    func testFinishOffersTheSwitchForOtherWorkoutsWithExercises() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let session = WorkoutSession(title: "Push", startedAt: .now, status: .active, source: .blank, syncOwnerTokenIdentifier: owner)
        context.insert(session)
        XCTAssertEqual(offer(for: session, in: context), FinishTemplateOffer.none, "no exercises")

        let bench = makeExercise("Bench Press", owner: owner)
        context.insert(bench)
        let loggedExercise = LoggedExercise(orderIndex: 0, exercise: bench)
        loggedExercise.session = session
        session.loggedExercises.append(loggedExercise)
        context.insert(loggedExercise)
        XCTAssertEqual(offer(for: session, in: context), .saveAsNew)
    }

    func testSameExercisesMatchADeletedLibraryExerciseByName() {
        let id = UUID()
        let template = [WorkoutTemplateEntry(
            exerciseID: id, exerciseSnapshotName: "Hack Squat",
            exerciseSnapshotEquipmentRaw: "", exerciseSnapshotPrimaryMuscleGroupRaw: ""
        )]
        let workout = [WorkoutTemplateEntry(
            exerciseID: nil, exerciseSnapshotName: "hack squat",
            exerciseSnapshotEquipmentRaw: "", exerciseSnapshotPrimaryMuscleGroupRaw: ""
        )]
        XCTAssertTrue(WorkoutTemplateEntry.haveSameExercises(template, workout))
        var swapped = template
        swapped[0].exerciseID = UUID()
        XCTAssertFalse(WorkoutTemplateEntry.haveSameExercises(template, swapped))
    }

    private func makeSupersetTemplate() throws -> (ModelContext, WorkoutTemplate) {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        retainedContainers.append(container)
        let bench = makeExercise("Bench Press", owner: owner)
        let row = makeExercise("Row", owner: owner)
        let curl = makeExercise("Curl", owner: owner)
        [bench, row, curl].forEach(context.insert)
        let group = UUID()
        let template = WorkoutTemplate(
            name: "Upper Day",
            entries: [
                WorkoutTemplateEntry(exercise: bench),
                WorkoutTemplateEntry(exercise: row, supersetGroupID: group),
                WorkoutTemplateEntry(exercise: curl, supersetGroupID: group),
            ],
            syncOwnerTokenIdentifier: owner
        )
        context.insert(template)
        return (context, template)
    }

    private func offer(for session: WorkoutSession, in context: ModelContext) -> FinishTemplateOffer {
        let templates = (try? context.fetch(FetchDescriptor<WorkoutTemplate>())) ?? []
        return FinishTemplateOffer(session: session, templates: templates, ownerTokenIdentifier: owner)
    }

    private func makeExercise(_ name: String, owner: String?, seedIdentifier: String? = nil) -> Exercise {
        Exercise(
            seedIdentifier: seedIdentifier,
            name: name,
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            isSeeded: seedIdentifier != nil,
            syncOwnerTokenIdentifier: owner
        )
    }

    private func deleteOutbox(_ context: ModelContext) throws {
        try context.fetch(FetchDescriptor<SyncOutboxEntry>()).forEach(context.delete)
        try context.save()
    }

    private func entryPayload(id: UUID, exerciseID: UUID?, name: String, group: UUID? = nil) -> WorkoutTemplateEntrySyncPayload {
        WorkoutTemplateEntrySyncPayload(
            id: id.uuidString.lowercased(),
            exerciseClientId: exerciseID?.uuidString.lowercased(),
            exerciseSnapshotName: name,
            exerciseSnapshotEquipmentRaw: "barbell",
            exerciseSnapshotPrimaryMuscleGroupRaw: "chest",
            supersetGroupID: group?.uuidString.lowercased()
        )
    }

    private func record(
        id: UUID, name: String, updatedAt: Double, deletedAt: Double? = nil,
        serverUpdatedAt: Double, entries: [WorkoutTemplateEntrySyncPayload]
    ) -> WorkoutTemplateSyncRecord {
        WorkoutTemplateSyncRecord(
            clientId: id.uuidString.lowercased(), createdAt: 10, updatedAt: updatedAt,
            deletedAt: deletedAt, serverUpdatedAt: serverUpdatedAt, name: name, entries: entries
        )
    }

    private func response(templates: [WorkoutTemplateSyncRecord]) -> SyncFetchChangesResponse {
        SyncFetchChangesResponse(
            userSettings: [],
            exercises: [],
            workoutSessions: [],
            loggedExercises: [],
            loggedSets: [],
            workoutTemplates: templates,
            cursors: SyncChangeCursors(
                userSettings: 0, exercises: 0,
                workoutTemplates: templates.map(\.serverUpdatedAt).max() ?? 0
            ),
            hasMore: SyncHasMore(userSettings: false, exercises: false, workoutTemplates: false)
        )
    }
}
