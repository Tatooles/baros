import BarosCore
import SwiftData
import SwiftUI

struct SettingsAccountSection: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(SyncScheduler.self) private var syncScheduler
    @Environment(CurrentOwnerCoordinator.self) private var currentOwnerCoordinator
    @Environment(\.syncRecoveryAction) private var syncRecoveryAction
    @Query(sort: \SyncOutboxEntry.updatedAt, order: .reverse) private var outboxEntries: [SyncOutboxEntry]
    @Binding var accountSheet: SettingsAccountSheet?

    private var displayState: SyncStatusDisplayState {
        let ownerTokenIdentifier = currentOwnerCoordinator.localDataOwnerTokenIdentifier
        return SyncStatusDisplayState.make(
            ownerTokenIdentifier: ownerTokenIdentifier,
            isSyncing: syncScheduler.isSyncing,
            networkAvailability: syncScheduler.networkAvailability,
            transientCondition: syncScheduler.lastTransientCondition?.errorCode,
            hasQueuedSyncRequest: syncScheduler.hasQueuedSyncRequest,
            lastSyncedAt: syncScheduler.lastSyncedAt,
            lastFailureMessage: syncScheduler.lastFailure?.message,
            lastFailureReason: syncScheduler.lastFailure?.reason,
            unfinishedWork: UnfinishedSyncWork(
                ownerTokenIdentifier: ownerTokenIdentifier,
                among: outboxEntries,
                context: modelContext
            )
        )
    }

    var body: some View {
        Section {
            SettingsAccountRow(presentedSheet: $accountSheet)

            WorkoutRecoveryNotice()

            syncStatusRow

            #if DEBUG
            if !MarketingScreenshotSeeder.isCapturing {
                NavigationLink(value: SettingsRoute.developerDiagnostics) {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Developer Diagnostics")
                            Text("Environment and Convex auth checks.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "stethoscope")
                            .foregroundStyle(AppTheme.brandAccentForeground)
                    }
                }
                .accessibilityIdentifier("SettingsDeveloperDiagnosticsRow")
            }
            #endif

        } header: {
            Text("Account")
                .accessibilityIdentifier("Account")
        }
    }

    private var syncStatusRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(displayState.title)
                    Text(displayState.subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let detailText = displayState.detailText {
                        Text(detailText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: displayState.systemImage)
                    .foregroundStyle(displayTint)
            }

            Spacer()

            if displayState.canRetry {
                Button("Retry") {
                    syncRecoveryAction(.manualRetry)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("SettingsSyncRetryButton")
            } else {
                Text(displayState.trailingText)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var displayTint: Color {
        switch displayState.tint {
        case .secondary:
            return .secondary
        case .attention:
            return AppTheme.brandAccentForeground
        case .destructive:
            return AppTheme.destructiveForeground
        case .success:
            return AppTheme.successForeground
        }
    }
}
