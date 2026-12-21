import Foundation
import SwiftData

public struct SignedOutOwnerData: Equatable {
    let ownerTokenIdentifier: String?
    let completedWorkoutCount: Int

    public var signInMessage: String {
        switch completedWorkoutCount {
        case 0:
            "Sign in to see the workouts saved to your account."
        case 1:
            "Your workout is safe. Sign in to see it again."
        default:
            "Your \(completedWorkoutCount) workouts are safe. Sign in to see them again."
        }
    }

    static func find(
        in context: ModelContext,
        preferredOwnerTokenIdentifiers: [String?]
    ) -> SignedOutOwnerData? {
        let localOwners = LocalOwnerInventory.visibleOwners(in: context)
        for case let ownerTokenIdentifier? in preferredOwnerTokenIdentifiers
        where localOwners.contains(ownerTokenIdentifier) {
            return makeScoped(to: ownerTokenIdentifier, in: context)
        }

        if localOwners.count == 1, let ownerTokenIdentifier = localOwners.first {
            return makeScoped(to: ownerTokenIdentifier, in: context)
        }
        return localOwners.isEmpty
            ? nil
            : SignedOutOwnerData(ownerTokenIdentifier: nil, completedWorkoutCount: 0)
    }

    private static func makeScoped(to ownerTokenIdentifier: String, in context: ModelContext) -> SignedOutOwnerData {
        let optionalOwnerTokenIdentifier: String? = ownerTokenIdentifier
        let completedWorkoutCount = (try? context.fetchCount(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { session in
                session.syncOwnerTokenIdentifier == optionalOwnerTokenIdentifier
                    && session.statusRaw == "completed"
                    && session.deletedAt == nil
            }
        ))) ?? 0
        return SignedOutOwnerData(
            ownerTokenIdentifier: ownerTokenIdentifier,
            completedWorkoutCount: completedWorkoutCount
        )
    }
}

public enum SignedOutReminderPresentation {
    public static func bannerData(
        currentOwnerState: CurrentOwnerCoordinator.State,
        signedOutOwnerData: SignedOutOwnerData?,
        isDismissed: Bool
    ) -> SignedOutOwnerData? {
        guard currentOwnerState == .localOnly, !isDismissed else { return nil }
        return signedOutOwnerData
    }
}

@MainActor
public final class SignedOutReminderStore {
    static let standardKeyPrefix = "signedOutReminder"
    public static let standard = SignedOutReminderStore()

    private let userDefaults: UserDefaults
    private let dismissedKey: String
    private let ownerKey: String

    init(userDefaults: UserDefaults = .standard, keyPrefix: String = standardKeyPrefix) {
        self.userDefaults = userDefaults
        dismissedKey = "\(keyPrefix).dismissed"
        ownerKey = "\(keyPrefix).ownerTokenIdentifier"
    }

    var isDismissed: Bool {
        get { userDefaults.bool(forKey: dismissedKey) }
        set {
            if newValue {
                userDefaults.set(true, forKey: dismissedKey)
            } else {
                userDefaults.removeObject(forKey: dismissedKey)
            }
        }
    }

    var ownerTokenIdentifier: String? {
        get { userDefaults.string(forKey: ownerKey) }
        set {
            guard let newValue, !newValue.isEmpty else {
                userDefaults.removeObject(forKey: ownerKey)
                return
            }
            userDefaults.set(newValue, forKey: ownerKey)
        }
    }

    func clear() {
        isDismissed = false
        ownerTokenIdentifier = nil
    }

    public static func resetForUITestingIfRequested(arguments: [String], defaults: UserDefaults = .standard) {
        guard arguments.contains("--uitest-reset-signed-out-reminder") else {
            return
        }

        SignedOutReminderStore(userDefaults: defaults).clear()
    }
}
