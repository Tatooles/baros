import BarosCore
import ClerkKit
import Foundation

@MainActor
final class ClerkAccountDeleter: AccountDeleting {
    private let clerk: Clerk

    init(clerk: Clerk = .shared) {
        self.clerk = clerk
    }

    func deleteCurrentAccount() async throws {
        guard let user = clerk.user else {
            throw ClerkAccountDeletionError.noCurrentUser
        }

        try await user.delete()
    }
}

private enum ClerkAccountDeletionError: Error {
    case noCurrentUser
}
