import BarosCore
import ClerkKitUI
import SwiftUI

enum EmptyHistoryPresentation: Equatable {
    case signedOutOwner(SignedOutOwnerData)
    case firstTimeSignIn
    case syncing
    case ordinaryEmpty

    static func make(
        currentOwnerState: CurrentOwnerCoordinator.State,
        isSyncing: Bool,
        signedOutOwnerData: SignedOutOwnerData? = nil,
        hasVisibleCompletedWorkouts: Bool = false,
        isRecoveringAuthentication: Bool = false
    ) -> Self {
        switch currentOwnerState {
        case .localOnly:
            if let signedOutOwnerData {
                return .signedOutOwner(signedOutOwnerData)
            }
            return hasVisibleCompletedWorkouts ? .ordinaryEmpty : .firstTimeSignIn
        case .resolving(let ownerTokenIdentifier):
            return isRecoveringAuthentication && ownerTokenIdentifier != nil ? .syncing : .ordinaryEmpty
        case .active:
            return isRecoveringAuthentication || isSyncing ? .syncing : .ordinaryEmpty
        }
    }
}

struct EmptyHistoryStateView: View {
    static let signedOutTitle = "You're signed out"

    @Environment(CurrentOwnerCoordinator.self) private var currentOwnerCoordinator
    @Environment(SyncScheduler.self) private var syncScheduler
    let emptyTitle: String
    let emptyMessage: String
    var hasVisibleCompletedWorkouts = false
    @State private var authIsPresented = false

    private var presentation: EmptyHistoryPresentation {
        EmptyHistoryPresentation.make(
            currentOwnerState: currentOwnerCoordinator.state,
            isSyncing: syncScheduler.isSyncing,
            signedOutOwnerData: syncScheduler.signedOutOwnerData,
            hasVisibleCompletedWorkouts: hasVisibleCompletedWorkouts,
            isRecoveringAuthentication: currentOwnerCoordinator.isRecoveringAuthentication
        )
    }

    var body: some View {
        Group {
            switch presentation {
            case .signedOutOwner(let signedOutOwnerData):
                SurfaceCard {
                    VStack(spacing: 12) {
                        Text(Self.signedOutTitle)
                            .font(.system(size: 20, weight: .bold))
                            .multilineTextAlignment(.center)

                        Text(signedOutOwnerData.signInMessage)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(AppTheme.textSecondary)
                            .accessibilityIdentifier("EmptyHistorySignedOutMessage")

                        AccountSignInButton {
                            authIsPresented = true
                        }
                        .accessibilityIdentifier("EmptyHistorySignInButton")
                    }
                    .frame(maxWidth: .infinity)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("EmptyHistorySignInPrompt")

            case .firstTimeSignIn:
                SurfaceCard {
                    VStack(spacing: 10) {
                        Image(systemName: "tray")
                            .font(.system(size: 28))
                            .foregroundStyle(AppTheme.textSecondary)

                        Text(emptyTitle)
                            .font(.system(size: 20, weight: .bold))
                            .multilineTextAlignment(.center)

                        Text(emptyMessage)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(AppTheme.textSecondary)

                        Text("Already have an account?")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textSecondary)
                            .padding(.top, 4)

                        AccountSignInButton {
                            authIsPresented = true
                        }
                        .accessibilityIdentifier("EmptyHistorySignInButton")
                    }
                    .frame(maxWidth: .infinity)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("EmptyHistoryFirstTimePrompt")

            case .syncing:
                LoadingStateView(title: "Syncing your workout history…")
                    .accessibilityIdentifier("EmptyHistorySyncingState")

            case .ordinaryEmpty:
                EmptyStateView(title: emptyTitle, message: emptyMessage)
            }
        }
        .sheet(isPresented: $authIsPresented) {
            AuthView()
                .presentationDragIndicator(.visible)
                .accessibilityIdentifier("EmptyHistoryAuthView")
        }
    }
}
