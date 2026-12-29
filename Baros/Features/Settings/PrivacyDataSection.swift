import BarosCore
import ClerkKit
import SwiftData
import SwiftUI

enum PrivacyDataDeletionAction: Equatable {
    case account
    case localData

    static func resolve(isAuthenticated: Bool) -> Self {
        if isAuthenticated {
            return .account
        }

        return .localData
    }

    var mode: DeleteDataMode {
        switch self {
        case .account:
            .account
        case .localData:
            .localData
        }
    }

    var title: String {
        switch self {
        case .account:
            "Delete Account"
        case .localData:
            "Delete Local Data"
        }
    }

    var detail: String {
        switch self {
        case .account:
            "Delete cloud account and data."
        case .localData:
            "Delete data saved on this iPhone."
        }
    }

    var systemImage: String {
        switch self {
        case .account:
            "person.crop.circle.badge.xmark"
        case .localData:
            "trash"
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .account:
            "SettingsDeleteAccountRow"
        case .localData:
            "SettingsDeleteLocalDataRow"
        }
    }
}

struct PrivacyDataSection: View {
    @Environment(\.openURL) private var openURL
    @Environment(Clerk.self) private var clerk

    let isExporting: Bool
    let exportWorkoutHistory: () -> Void
    let links: PrivacySupportConfiguration

    private var deletionAction: PrivacyDataDeletionAction {
        let isAuthenticated =
            UITestAuthOverride.isForcedSignedIn ||
            (!UITestAuthOverride.isForcedSignedOut && clerk.user != nil)

        return PrivacyDataDeletionAction.resolve(isAuthenticated: isAuthenticated)
    }

    var body: some View {
        Section("Privacy & Data") {
            Button(action: exportWorkoutHistory) {
                Label {
                    Text(isExporting ? "Exporting Workout History…" : "Export Workout History")
                } icon: {
                    if isExporting {
                        ProgressView()
                    } else {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
            }
            .disabled(isExporting)
            .accessibilityIdentifier("ExportWorkoutHistoryButton")

            linkRow(title: "Privacy Policy", systemImage: "hand.raised", url: links.privacyPolicyURL)
                .accessibilityIdentifier("SettingsPrivacyPolicyRow")

            linkRow(title: "Support", systemImage: "questionmark.circle", url: links.supportURL)
                .accessibilityIdentifier("SettingsSupportRow")

            NavigationLink(value: SettingsRoute.deleteData(deletionAction.mode)) {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(deletionAction.title)
                            .foregroundStyle(AppTheme.destructiveForeground)
                        Text(deletionAction.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: deletionAction.systemImage)
                        .foregroundStyle(AppTheme.destructiveForeground)
                }
            }
            .accessibilityIdentifier(deletionAction.accessibilityIdentifier)
        }
    }

    private func linkRow(title: String, systemImage: String, url: URL) -> some View {
        Button {
            openURL(url)
        } label: {
            Label(title, systemImage: systemImage)
        }
    }
}

struct DeleteDataDestination: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accountDeletionFactory) private var accountDeletionFactory
    @Environment(Clerk.self) private var clerk
    @Environment(SyncScheduler.self) private var syncScheduler

    let mode: DeleteDataMode

    var body: some View {
        DeleteDataConfirmationView(
            mode: mode,
            coordinator: accountDeletionFactory.makeCoordinator(
                modelContext,
                syncScheduler,
                clerk
            )
        )
    }
}
