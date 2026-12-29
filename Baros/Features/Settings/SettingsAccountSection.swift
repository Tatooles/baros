import BarosCore
import SwiftData
import SwiftUI

struct SettingsAccountSection: View {
    @Binding var accountSheet: SettingsAccountSheet?

    var body: some View {
        Section {
            SettingsAccountRow(presentedSheet: $accountSheet)

            WorkoutRecoveryNotice()

            SettingsSyncStatusRow()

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
}

private struct SettingsSyncStatusRow: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(SyncScheduler.self) private var syncScheduler
    @Environment(\.syncRecoveryAction) private var syncRecoveryAction
    @State private var syncStatusRedrawDate = Date.distantPast
    @State private var recountID = 0

    private func displayState(now: Date) -> SyncStatusDisplayState {
        // Not a @Query: that loads every waiting entry again for each upload,
        // even after leaving Settings.
        let counts = SyncOutboxCounts.fetch(
            ownerTokenIdentifier: syncScheduler.currentOwnerTokenIdentifier,
            context: modelContext
        )
        return SyncStatusDisplayState.make(
            ownerTokenIdentifier: syncScheduler.currentOwnerTokenIdentifier,
            isSyncing: syncScheduler.isSyncing,
            syncStartedAt: syncScheduler.syncStartedAt,
            networkAvailability: syncScheduler.networkAvailability,
            transientCondition: syncScheduler.lastTransientCondition?.errorCode,
            hasQueuedSyncRequest: syncScheduler.hasQueuedSyncRequest,
            lastSyncedAt: syncScheduler.lastSyncedAt,
            lastFailureMessage: syncScheduler.lastFailure?.message,
            lastFailureReason: syncScheduler.lastFailure?.reason,
            pendingCount: counts.waiting,
            failedCount: counts.failed,
            blockedEntityKinds: counts.blockedEntityKinds,
            now: now
        )
    }

    /// Redraws the row once a running sync crosses the long-running
    /// threshold, so its waiting count appears without another state change.
    private func redrawWhenSyncRunsLong() async {
        guard let syncStartedAt = syncScheduler.syncStartedAt else { return }
        let deadline = syncStartedAt.addingTimeInterval(SyncStatusDisplayState.longRunningSyncThreshold)
        try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
        guard !Task.isCancelled else { return }
        // The deadline, not .now: the sleep runs on a monotonic clock, so this
        // still crosses the threshold if the wall clock moved back meanwhile.
        syncStatusRedrawDate = deadline
    }

    var body: some View {
        // Reading syncStatusRedrawDate and recountID here is what makes a bump redraw the row.
        let _ = recountID
        syncStatusRow(displayState: displayState(now: max(.now, syncStatusRedrawDate)))
            .task(id: syncScheduler.syncStartedAt) { await redrawWhenSyncRunsLong() }
            .task(id: syncScheduler.isSyncing) {
                await SyncOutboxRecount.run(
                    container: modelContext.container,
                    isSyncing: syncScheduler.isSyncing
                ) { recountID += 1 }
            }
    }

    private func syncStatusRow(displayState: SyncStatusDisplayState) -> some View {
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
                    .foregroundStyle(tint(displayState.tint))
            }

            Spacer()

            if displayState.canRetry {
                Button("Retry") {
                    syncRecoveryAction(.manualRetry)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("SettingsSyncRetryButton")
            } else if let trailingText = displayState.trailingText {
                Text(trailingText)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func tint(_ tint: SyncStatusDisplayState.Tint) -> Color {
        switch tint {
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
