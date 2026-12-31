import SwiftData
import XCTest
@testable import BarosCore

/// What a sign-in leaves in the outbox and on the records, for stores with
/// every kind of leftover entry. The expected rows were recorded from the
/// bootstrap that fetched the outbox for each record.
@MainActor
final class SyncBootstrapOutboxTests: XCTestCase {
    private let me = "issuer|me"
    private let other = "issuer|other"

    func testFirstSignInQueuesTheSameEntriesForEveryLeftoverEntry() throws {
        let store = BootstrapStore()
        try store.write { store in
            store.addAwkwardWorkouts()
            store.addLibrary()
        }

        let first = try store.prepare(owner: me)
        XCTAssertEqual(first, Self.expectedFirstSignIn)
        // The second run adds nothing. It only claims the entry with an unknown
        // status, which waits until its workout has an owner.
        XCTAssertEqual(
            try store.prepare(owner: me, now: 9_000),
            first.replacingOccurrences(of: "create paused none", with: "create paused me")
        )
    }

    func testSignInWithAnotherAccountsWorkoutOnlyClaimsWaitingEntries() throws {
        let store = BootstrapStore()
        try store.write { store in
            store.addAwkwardWorkouts()
            store.workout("theirs", owner: other)
            store.entry(.workoutSession, "theirs", .create, owner: nil)
            store.entry(.loggedSet, "theirs.a.1", .create, owner: nil)
        }

        let first = try store.prepare(owner: me)
        XCTAssertEqual(first, Self.expectedWithAnotherAccount)
        XCTAssertEqual(try store.prepare(owner: me, now: 9_000), first, "A second run must add nothing")
    }

    func testSetBackfillQueuesTheSameEntriesForEveryLeftoverEntry() throws {
        let store = BootstrapStore()
        try store.write { store in
            store.addAwkwardWorkouts()
            store.context.insert(SyncCursorState(
                ownerTokenIdentifier: me,
                hasBootstrappedSettingsExercises: true,
                hasBootstrappedWorkoutGraph: true
            ))
        }

        let first = try store.prepare(owner: me)
        XCTAssertEqual(first, Self.expectedBackfill)
        XCTAssertEqual(try store.prepare(owner: me, now: 9_000), first, "A second run must add nothing")
    }

    /// Entries are looked up a page at a time; this store needs three pages.
    func testFirstSignInClaimsEveryEntryOfALongSignedOutHistory() throws {
        let store = BootstrapStore()
        try store.write { store in
            for index in 0..<600 {
                store.workout("w\(index)")
                for (kind, name) in store.records(ofWorkout: "w\(index)") {
                    store.entry(kind, name, .create, owner: nil)
                }
            }
        }

        let rows = try store.prepare(owner: me).split(separator: "\n")
        XCTAssertEqual(rows.count { $0.hasPrefix("entry ") && $0.contains("create pending me created=100 updated=5000") }, 600 * 4)
        XCTAssertEqual(rows.count { $0.hasPrefix("entry workoutSessions ") }, 600)
        XCTAssertEqual(rows.count { $0.hasPrefix("owner w") && $0.hasSuffix(" me") }, 600)
    }

    func testConnectionDroppedAfterFirstSignInStillUploadsEveryRecordOnce() async throws {
        let store = BootstrapStore()
        try store.write { store in
            store.workout("queued")
            for (kind, name) in store.records(ofWorkout: "queued") {
                store.entry(kind, name, .create, owner: nil)
            }
            store.workout("unqueued")
        }

        let offline = FakeSyncClient()
        offline.onUpsertWorkoutSession = { _ in throw URLError(.networkConnectionLost) }
        let entriesAfterDrop = try await store.sync(owner: me, client: offline)
        XCTAssertEqual(entriesAfterDrop, 8)
        XCTAssertTrue(offline.operationLog.isEmpty)

        let online = FakeSyncClient()
        let entriesAfterRetry = try await store.sync(owner: me, client: online)
        XCTAssertEqual(entriesAfterRetry, 0)
        let expected = ["queued", "unqueued"].flatMap(store.records(ofWorkout:)).map { store.id($0.1).uuidString }
        let uploaded = online.operationLog.map { String($0.split(separator: ":")[1]) }
        XCTAssertEqual(uploaded.sorted(), expected.sorted())
    }

    /// The server lets a Connected Assistant put only uploaded exercises in a template
    /// (convex/mcp/templates.ts), so a new account needs every built-in one there.
    func testFirstSyncUploadsEveryBuiltInExercise() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        try SeedDataService.seedIfNeeded(context: context)
        try SeedDataService.seedIfNeeded(
            context: context, ownerTokenIdentifier: "issuer|new", claimOwnerlessVisibleDefaults: true
        )
        let client = FakeSyncClient()

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: "issuer|new", context: context)

        XCTAssertEqual(
            client.upsertedExercises.compactMap(\.seedIdentifier).sorted(),
            SeedDataService.exerciseSeeds.map(\.seedIdentifier).sorted()
        )
    }

    private static let expectedFirstSignIn = """
    entry exercises lift create pending me created=5000 updated=5000
    entry exercises liftDeleted delete pending me created=5000 updated=5000
    entry exercises liftDeletedRejected delete blocked me created=100 updated=100 attempts=9@100 rejections=9@100 next=8000 code rejected
    entry exercises liftEdited create pending me created=100 updated=5000
    entry exercises liftRejected update failed me created=100 updated=100 attempts=2@100 rejections=2@100 next=8000 code rejected
    entry loggedExercises elsewhere.a create failed other created=100 updated=100 attempts=2@100 rejections=2@100 next=8000 code rejected
    entry loggedExercises elsewhere.a create pending me created=5000 updated=5000
    entry loggedExercises mine.a update pending me created=220 updated=5000 scope=layout other=150.0
    entry loggedExercises ownerless.a create pending me created=100 updated=5000
    entry loggedExercises plain.a create pending me created=5000 updated=5000
    entry loggedExercises rejected.a update blocked me created=100 updated=320 attempts=9@320 rejections=9@100 next=8000 code rejected
    entry loggedExercises repeated.a create pending me created=440 updated=5000 attempts=1@440
    entry loggedExercises repeated.a update pending me created=450 updated=450
    entry loggedExercises unknown.a create pending me created=100 updated=5000 attempts=1@100
    entry loggedSets deleted.a.1 create pending me created=100 updated=100
    entry loggedSets discarded.a.1 create pending me created=100 updated=100
    entry loggedSets elsewhere.a.1 create pending me created=120 updated=5000
    entry loggedSets elsewhere.a.1 create pending other created=100 updated=100
    entry loggedSets elsewhere.a.2 create pending me created=5000 updated=5000
    entry loggedSets mine.a.1 create pending me created=230 updated=5000
    entry loggedSets mine.a.2 delete pending me created=250 updated=5000 attempts=1@260
    entry loggedSets missing update pending none created=100 updated=100
    entry loggedSets ownerless.a.1 create pending me created=100 updated=5000
    entry loggedSets ownerless.a.2 create pending me created=100 updated=5000
    entry loggedSets plain.a.1 create pending me created=5000 updated=5000
    entry loggedSets plain.a.2 create pending me created=5000 updated=5000
    entry loggedSets rejected.a.1 delete pending me created=100 updated=5000 attempts=4@330 rejections=4@100 next=- code -
    entry loggedSets rejected.a.2 create failed me created=100 updated=340 attempts=5@340 rejections=5@100 next=8000 code rejected
    entry loggedSets repeated.a.1 delete pending me created=460 updated=5000
    entry loggedSets repeated.a.1 update pending me created=460 updated=470
    entry loggedSets repeated.a.2 create failed me created=490 updated=490 attempts=2@490 rejections=2@490 next=8000 code rejected
    entry loggedSets repeated.a.2 update pending me created=480 updated=480
    entry loggedSets unknown.a.1 create paused none created=100 updated=100 attempts=1@100
    entry loggedSets unknown.a.1 create pending me created=5000 updated=5000
    entry loggedSets unknown.a.2 create pending me created=5000 updated=5000
    entry loggedSets unknown.a.2 merge pending me created=100 updated=100 attempts=1@100
    entry userSettings settings create pending me created=5000 updated=5000
    entry workoutSessions active create pending me created=100 updated=100
    entry workoutSessions deleted delete pending me created=100 updated=100
    entry workoutSessions elsewhere create pending me created=5000 updated=5000
    entry workoutSessions elsewhere update pending other created=100 updated=100 attempts=1@100
    entry workoutSessions mine create pending me created=100 updated=5000 attempts=2@210
    entry workoutSessions ownerless create pending me created=100 updated=5000
    entry workoutSessions plain create pending me created=5000 updated=5000
    entry workoutSessions rejected create failed me created=100 updated=310 attempts=3@310 rejections=3@100 next=8000 code rejected
    entry workoutSessions repeated delete pending me created=410 updated=5000
    entry workoutSessions repeated update pending me created=420 updated=420
    entry workoutSessions unknown create completed me created=100 updated=100 attempts=1@100
    entry workoutSessions unknown create pending me created=5000 updated=5000
    entry workoutTemplates template create pending me created=100 updated=100
    owner active me
    owner activeQuietly none
    owner deleted me
    owner deletedQuietly none
    owner discarded me
    owner discardedQuietly none
    owner elsewhere me
    owner lift me
    owner liftDeleted me
    owner liftDeletedRejected me
    owner liftDeletedUnsent me
    owner liftEdited me
    owner liftRejected me
    owner mine me
    owner ownerless me
    owner plain me
    owner rejected me
    owner repeated me
    owner settings me
    owner template me
    owner unknown me
    state library=true workouts=true sets=1.0
    """

    private static let expectedWithAnotherAccount = """
    entry loggedExercises elsewhere.a create failed other created=100 updated=100 attempts=2@100 rejections=2@100 next=8000 code rejected
    entry loggedExercises mine.a update pending me created=220 updated=220 scope=layout other=150.0
    entry loggedExercises ownerless.a create pending me created=100 updated=100
    entry loggedExercises rejected.a update blocked me created=100 updated=320 attempts=9@320 rejections=9@100 next=8000 code rejected
    entry loggedExercises repeated.a create pending me created=440 updated=440 attempts=1@440
    entry loggedExercises repeated.a update pending me created=450 updated=450
    entry loggedExercises unknown.a create paused me created=100 updated=100 attempts=1@100
    entry loggedSets deleted.a.1 create pending me created=100 updated=100
    entry loggedSets discarded.a.1 create pending me created=100 updated=100
    entry loggedSets elsewhere.a.1 create pending me created=120 updated=100
    entry loggedSets elsewhere.a.1 create pending other created=100 updated=100
    entry loggedSets mine.a.1 update pending me created=230 updated=240
    entry loggedSets mine.a.2 delete pending me created=250 updated=260 attempts=1@260
    entry loggedSets missing update pending none created=100 updated=100
    entry loggedSets ownerless.a.1 create pending me created=100 updated=100
    entry loggedSets ownerless.a.2 create pending me created=100 updated=100
    entry loggedSets rejected.a.1 delete failed me created=100 updated=330 attempts=4@330 rejections=4@100 next=8000 code rejected
    entry loggedSets rejected.a.2 create failed me created=100 updated=340 attempts=5@340 rejections=5@100 next=8000 code rejected
    entry loggedSets repeated.a.1 delete pending me created=460 updated=465
    entry loggedSets repeated.a.1 update pending me created=460 updated=470
    entry loggedSets repeated.a.2 create failed me created=490 updated=490 attempts=2@490 rejections=2@490 next=8000 code rejected
    entry loggedSets repeated.a.2 update pending me created=480 updated=480
    entry loggedSets theirs.a.1 create pending none created=100 updated=100
    entry loggedSets unknown.a.1 create paused none created=100 updated=100 attempts=1@100
    entry loggedSets unknown.a.2 merge pending me created=100 updated=100 attempts=1@100
    entry workoutSessions active create pending me created=100 updated=100
    entry workoutSessions deleted delete pending me created=100 updated=100
    entry workoutSessions elsewhere update pending other created=100 updated=100 attempts=1@100
    entry workoutSessions mine update pending me created=100 updated=5000 attempts=2@210
    entry workoutSessions ownerless create pending me created=100 updated=100
    entry workoutSessions rejected create failed me created=100 updated=310 attempts=3@310 rejections=3@100 next=8000 code rejected
    entry workoutSessions repeated delete pending me created=410 updated=430
    entry workoutSessions repeated update pending me created=420 updated=420
    entry workoutSessions theirs create pending none created=100 updated=100
    entry workoutSessions unknown create completed me created=100 updated=100 attempts=1@100
    owner active me
    owner activeQuietly none
    owner deleted me
    owner deletedQuietly none
    owner discarded me
    owner discardedQuietly none
    owner elsewhere me
    owner mine me
    owner ownerless me
    owner plain none
    owner rejected me
    owner repeated me
    owner theirs other
    owner unknown none
    state library=true workouts=false sets=0.0
    """

    private static let expectedBackfill = """
    entry loggedExercises elsewhere.a create failed other created=100 updated=100 attempts=2@100 rejections=2@100 next=8000 code rejected
    entry loggedExercises mine.a update pending me created=220 updated=220 scope=layout other=150.0
    entry loggedExercises ownerless.a create pending me created=100 updated=100
    entry loggedExercises rejected.a update blocked me created=100 updated=320 attempts=9@320 rejections=9@100 next=8000 code rejected
    entry loggedExercises repeated.a create pending me created=440 updated=440 attempts=1@440
    entry loggedExercises repeated.a update pending me created=450 updated=450
    entry loggedExercises unknown.a create paused me created=100 updated=100 attempts=1@100
    entry loggedSets deleted.a.1 create pending me created=100 updated=100
    entry loggedSets discarded.a.1 create pending me created=100 updated=100
    entry loggedSets elsewhere.a.1 create pending me created=120 updated=5000
    entry loggedSets elsewhere.a.1 create pending other created=100 updated=100
    entry loggedSets elsewhere.a.2 create pending me created=5000 updated=5000
    entry loggedSets mine.a.1 create pending me created=230 updated=5000
    entry loggedSets mine.a.2 delete pending me created=250 updated=5000 attempts=1@260
    entry loggedSets missing update pending none created=100 updated=100
    entry loggedSets ownerless.a.1 create pending me created=100 updated=5000
    entry loggedSets ownerless.a.2 create pending me created=100 updated=5000
    entry loggedSets rejected.a.1 delete pending me created=100 updated=5000 attempts=4@330 rejections=4@100 next=- code -
    entry loggedSets rejected.a.2 create failed me created=100 updated=340 attempts=5@340 rejections=5@100 next=8000 code rejected
    entry loggedSets repeated.a.1 delete pending me created=460 updated=5000
    entry loggedSets repeated.a.1 update pending me created=460 updated=470
    entry loggedSets repeated.a.2 create failed me created=490 updated=490 attempts=2@490 rejections=2@490 next=8000 code rejected
    entry loggedSets repeated.a.2 update pending me created=480 updated=480
    entry loggedSets unknown.a.1 create paused none created=100 updated=100 attempts=1@100
    entry loggedSets unknown.a.2 merge pending me created=100 updated=100 attempts=1@100
    entry workoutSessions active create pending me created=100 updated=100
    entry workoutSessions deleted delete pending me created=100 updated=100
    entry workoutSessions elsewhere update pending other created=100 updated=100 attempts=1@100
    entry workoutSessions mine update pending me created=100 updated=5000 attempts=2@210
    entry workoutSessions ownerless create pending me created=100 updated=100
    entry workoutSessions rejected create failed me created=100 updated=310 attempts=3@310 rejections=3@100 next=8000 code rejected
    entry workoutSessions repeated delete pending me created=410 updated=430
    entry workoutSessions repeated update pending me created=420 updated=420
    entry workoutSessions unknown create completed me created=100 updated=100 attempts=1@100
    owner active me
    owner activeQuietly none
    owner deleted me
    owner deletedQuietly none
    owner discarded me
    owner discardedQuietly none
    owner elsewhere me
    owner mine me
    owner ownerless me
    owner plain none
    owner rejected me
    owner repeated me
    owner unknown none
    state library=true workouts=true sets=1.0
    """
}

/// A store on disk whose records have readable names. Each `prepare` opens it
/// again, as a launch does.
@MainActor
final class BootstrapStore {
    private let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("SyncBootstrapOutboxTests-\(UUID().uuidString).store")
    private var ids: [String: UUID] = [:]
    private var names: [UUID: String] = [:]
    private(set) var context: ModelContext!

    deinit {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }

    func write(_ body: (BootstrapStore) throws -> Void) throws {
        let container = try SwiftDataTestSupport.makeDiskBackedContainer(storeURL: url)
        context = ModelContext(container)
        try body(self)
        try context.save()
        context = nil
    }

    /// Runs the sign-in step and returns the saved store as sorted lines.
    func prepare(owner: String, now: TimeInterval = 5_000) throws -> String {
        let container = try SwiftDataTestSupport.makeDiskBackedContainer(storeURL: url)
        try SyncCoordinator(client: FakeSyncClient(), clock: { Date(timeIntervalSince1970: now) })
            .prepareForSync(ownerTokenIdentifier: owner, context: container.mainContext)
        return try lines(ModelContext(container)).sorted().joined(separator: "\n")
    }

    /// Runs a whole sync and returns how many entries still wait.
    func sync(owner: String, client: FakeSyncClient) async throws -> Int {
        let container = try SwiftDataTestSupport.makeDiskBackedContainer(storeURL: url)
        _ = try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: container.mainContext)
        return try ModelContext(container).fetchCount(FetchDescriptor<SyncOutboxEntry>())
    }

    func id(_ name: String) -> UUID {
        if let id = ids[name] { return id }
        let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", ids.count + 1))!
        ids[name] = id
        names[id] = name
        return id
    }

    /// `<name>`, with exercise `<name>.a` holding sets `<name>.a.1` and
    /// `<name>.a.2`, plus the tombstones asked for.
    func workout(
        _ name: String,
        status: WorkoutSessionStatus = .completed,
        owner: String? = nil,
        isDeleted: Bool = false,
        deletedChildren: Bool = false
    ) {
        let tombstone = Date(timeIntervalSince1970: 50)
        let session = WorkoutSession(
            id: id(name), title: name, startedAt: Date(timeIntervalSince1970: 10), status: status,
            source: .blank, deletedAt: isDeleted ? tombstone : nil, syncOwnerTokenIdentifier: owner
        )
        context.insert(session)
        let letters = deletedChildren ? ["a", "x"] : ["a"]
        for (index, letter) in letters.enumerated() {
            let exercise = LoggedExercise(
                id: id("\(name).\(letter)"), orderIndex: index, exerciseSnapshotName: letter,
                deletedAt: letter == "x" ? tombstone : nil
            )
            context.insert(exercise)
            exercise.session = session
            for number in deletedChildren ? [1, 2, 3] : [1, 2] {
                let set = LoggedSet(
                    id: id("\(name).\(letter).\(number)"), orderIndex: number, isCompleted: true,
                    deletedAt: number == 3 ? tombstone : nil
                )
                context.insert(set)
                set.loggedExercise = exercise
            }
        }
    }

    func records(ofWorkout name: String) -> [(SyncEntityKind, String)] {
        [(.workoutSession, name), (.loggedExercise, "\(name).a"), (.loggedSet, "\(name).a.1"), (.loggedSet, "\(name).a.2")]
    }

    @discardableResult
    func entry(
        _ kind: SyncEntityKind,
        _ name: String,
        _ operation: SyncOperation,
        _ status: SyncOutboxStatus = .pending,
        owner: String?,
        created: TimeInterval = 100,
        updated: TimeInterval = 100,
        attempts: Int = 0
    ) -> SyncOutboxEntry {
        let entry = SyncOutboxEntry(
            entityKind: kind, entityID: id(name), operation: operation, status: status, ownerTokenIdentifier: owner,
            createdAt: Date(timeIntervalSince1970: created), updatedAt: Date(timeIntervalSince1970: updated),
            lastAttemptAt: attempts > 0 ? Date(timeIntervalSince1970: updated) : nil, attemptCount: attempts,
            lastErrorMessage: status == .failed || status == .blocked ? "rejected" : nil
        )
        if status == .failed || status == .blocked {
            entry.rejectionCount = attempts
            entry.firstRejectedAt = entry.createdAt
            entry.nextAttemptAt = Date(timeIntervalSince1970: 8_000)
            entry.lastRejectionCode = "code"
        }
        context.insert(entry)
        return entry
    }

    func addAwkwardWorkouts() {
        let me = "issuer|me", other = "issuer|other"
        workout("plain", deletedChildren: true)

        workout("ownerless")
        for (kind, name) in records(ofWorkout: "ownerless") {
            entry(kind, name, .create, owner: nil)
        }

        workout("mine", owner: me)
        entry(.workoutSession, "mine", .update, .inFlight, owner: me, updated: 210, attempts: 2)
        // A create queued signed out, then a layout edit queued signed in.
        entry(.loggedExercise, "mine.a", .create, owner: nil)
        let layout = entry(.loggedExercise, "mine.a", .update, owner: me, created: 220, updated: 220)
        layout.fieldScope = .layout
        layout.otherScopeUpdatedAt = 150
        entry(.loggedSet, "mine.a.1", .update, owner: me, created: 230, updated: 240)
        entry(.loggedSet, "mine.a.2", .delete, owner: me, created: 250, updated: 260, attempts: 1)

        workout("rejected")
        entry(.workoutSession, "rejected", .create, .failed, owner: me, updated: 310, attempts: 3)
        entry(.loggedExercise, "rejected.a", .update, .blocked, owner: me, updated: 320, attempts: 9)
        entry(.loggedSet, "rejected.a.1", .delete, .failed, owner: me, updated: 330, attempts: 4)
        entry(.loggedSet, "rejected.a.2", .create, .failed, owner: nil, updated: 340, attempts: 5)

        workout("repeated")
        entry(.workoutSession, "repeated", .update, owner: me, created: 420, updated: 420)
        entry(.workoutSession, "repeated", .delete, owner: me, created: 410, updated: 430)
        entry(.loggedExercise, "repeated.a", .update, owner: nil, created: 450, updated: 450)
        entry(.loggedExercise, "repeated.a", .create, owner: nil, created: 440, updated: 440, attempts: 1)
        entry(.loggedSet, "repeated.a.1", .update, owner: me, created: 460, updated: 470)
        entry(.loggedSet, "repeated.a.1", .delete, owner: me, created: 460, updated: 465)
        entry(.loggedSet, "repeated.a.2", .update, owner: me, created: 480, updated: 480)
        entry(.loggedSet, "repeated.a.2", .create, .failed, owner: me, created: 490, updated: 490, attempts: 2)

        workout("elsewhere")
        entry(.workoutSession, "elsewhere", .update, owner: other, attempts: 1)
        entry(.loggedExercise, "elsewhere.a", .create, .failed, owner: other, attempts: 2)
        entry(.loggedSet, "elsewhere.a.1", .create, owner: other)
        entry(.loggedSet, "elsewhere.a.1", .create, owner: nil, created: 120)

        // Raw values another build could have written.
        workout("unknown")
        entry(.workoutSession, "unknown", .create, .completed, owner: me, attempts: 1)
        entry(.loggedExercise, "unknown.a", .create, owner: me, attempts: 1).statusRaw = "paused"
        entry(.loggedSet, "unknown.a.1", .create, owner: nil, attempts: 1).statusRaw = "paused"
        entry(.loggedSet, "unknown.a.2", .create, owner: me, attempts: 1).operationRaw = "merge"

        workout("deleted", isDeleted: true)
        entry(.workoutSession, "deleted", .delete, owner: nil)
        entry(.loggedSet, "deleted.a.1", .create, owner: nil)
        workout("deletedQuietly", isDeleted: true)
        workout("active", status: .active)
        entry(.workoutSession, "active", .create, owner: nil)
        workout("activeQuietly", status: .active)
        workout("discarded", status: .discarded)
        entry(.loggedSet, "discarded.a.1", .create, owner: nil)
        workout("discardedQuietly", status: .discarded)
        entry(.loggedSet, "missing", .update, owner: nil)
    }

    func addLibrary() {
        let me = "issuer|me"
        context.insert(UserSettings(id: id("settings")))
        for name in ["lift", "liftEdited", "liftRejected", "liftDeleted", "liftDeletedUnsent", "liftDeletedRejected"] {
            let exercise = Exercise(
                id: id(name), name: name, category: .strength, equipment: .barbell, primaryMuscle: "Chest"
            )
            if name.hasPrefix("liftDeleted") { exercise.deletedAt = Date(timeIntervalSince1970: 50) }
            context.insert(exercise)
        }
        entry(.exercise, "liftEdited", .update, owner: nil)
        entry(.exercise, "liftRejected", .update, .failed, owner: me, attempts: 2)
        entry(.exercise, "liftDeletedUnsent", .create, owner: me)
        entry(.exercise, "liftDeletedRejected", .delete, .blocked, owner: me, attempts: 9)
        context.insert(WorkoutTemplate(id: id("template"), name: "template"))
        entry(.workoutTemplate, "template", .create, owner: nil)
    }

    private func lines(_ context: ModelContext) throws -> [String] {
        func owner(_ value: String?) -> String { value?.replacingOccurrences(of: "issuer|", with: "") ?? "none" }
        func time(_ value: Date?) -> String { value.map { String(Int($0.timeIntervalSince1970)) } ?? "-" }
        var lines: [String] = []
        for entry in try context.fetch(FetchDescriptor<SyncOutboxEntry>()) {
            var line = "entry \(entry.entityKindRaw) \(names[entry.entityID] ?? "?") \(entry.operationRaw) \(entry.statusRaw)"
            line += " \(owner(entry.ownerTokenIdentifier)) created=\(time(entry.createdAt)) updated=\(time(entry.updatedAt))"
            if entry.attemptCount > 0 { line += " attempts=\(entry.attemptCount)@\(time(entry.lastAttemptAt))" }
            if entry.rejectionCount > 0 {
                line += " rejections=\(entry.rejectionCount)@\(time(entry.firstRejectedAt)) next=\(time(entry.nextAttemptAt))"
                line += " \(entry.lastRejectionCode ?? "-") \(entry.lastErrorMessage ?? "-")"
            }
            if let scope = entry.fieldScope { line += " scope=\(scope) other=\(entry.otherScopeUpdatedAt ?? 0)" }
            lines.append(line)
        }
        for session in try context.fetch(FetchDescriptor<WorkoutSession>()) {
            lines.append("owner \(session.title) \(owner(session.syncOwnerTokenIdentifier))")
        }
        for exercise in try context.fetch(FetchDescriptor<Exercise>()) {
            lines.append("owner \(exercise.name) \(owner(exercise.syncOwnerTokenIdentifier))")
        }
        for settings in try context.fetch(FetchDescriptor<UserSettings>()) {
            lines.append("owner settings \(owner(settings.syncOwnerTokenIdentifier))")
        }
        for template in try context.fetch(FetchDescriptor<WorkoutTemplate>()) {
            lines.append("owner \(template.name) \(owner(template.syncOwnerTokenIdentifier))")
        }
        for state in try context.fetch(FetchDescriptor<SyncCursorState>()) {
            lines.append("state library=\(state.hasBootstrappedSettingsExercises) workouts=\(state.hasBootstrappedWorkoutGraph) sets=\(state.loggedSetsCursor)")
        }
        return lines
    }
}
