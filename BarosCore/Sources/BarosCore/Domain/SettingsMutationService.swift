import Foundation
import SwiftData

@MainActor
public struct SettingsMutationService {
    private let recorder = SyncOutboxRecorder()
    private let syncScheduler: SyncScheduler?

    public init(syncScheduler: SyncScheduler? = nil) {
        self.syncScheduler = syncScheduler
    }

    public func updateWeightUnit(
        _ newUnit: MeasurementUnit,
        settings: UserSettings,
        context: ModelContext,
        now: Date = .now
    ) throws {
        guard settings.weightUnit != newUnit else { return }
        try chooseWeightUnit(
            newUnit,
            settings: settings,
            context: context,
            now: now
        )
    }

    func chooseWeightUnit(
        _ newUnit: MeasurementUnit,
        settings: UserSettings,
        context: ModelContext,
        now: Date = .now
    ) throws {
        let effectiveOwner = try SyncMutationOwnershipError.mutationOwner(
            currentOwner: settings.syncOwnerTokenIdentifier,
            requestedOwner: syncScheduler?.currentOwnerTokenIdentifier
        )

        settings.syncOwnerTokenIdentifier = effectiveOwner ?? settings.syncOwnerTokenIdentifier
        settings.weightUnitRaw = newUnit.rawValue
        settings.touch(now: now)
        try recorder.recordUpdate(
            entityKind: .userSettings,
            entityID: settings.id,
            ownerTokenIdentifier: effectiveOwner,
            context: context,
            now: now
        )
        try context.save()
        syncScheduler?.requestSync()
    }

    public func updateDefaultRestTimerSeconds(
        _ seconds: Int,
        settings: UserSettings,
        context: ModelContext,
        now: Date = .now
    ) throws {
        guard settings.defaultRestTimerSeconds != seconds else { return }
        let effectiveOwner = try SyncMutationOwnershipError.mutationOwner(
            currentOwner: settings.syncOwnerTokenIdentifier,
            requestedOwner: syncScheduler?.currentOwnerTokenIdentifier
        )

        settings.syncOwnerTokenIdentifier = effectiveOwner ?? settings.syncOwnerTokenIdentifier
        settings.defaultRestTimerSeconds = seconds
        settings.touch(now: now)
        try recorder.recordUpdate(
            entityKind: .userSettings,
            entityID: settings.id,
            ownerTokenIdentifier: effectiveOwner,
            context: context,
            now: now
        )
        try context.save()
        syncScheduler?.requestSync()
    }
}

enum SyncMutationOwnershipError: Error, Equatable {
    case ownerMismatch

    /// The account that owns an edit, or an error if the record belongs to a different one.
    static func mutationOwner(currentOwner: String?, requestedOwner: String?) throws -> String? {
        guard let currentOwner else { return requestedOwner }
        guard let requestedOwner, requestedOwner != currentOwner else { return currentOwner }
        throw Self.ownerMismatch
    }
}
