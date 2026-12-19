import BarosCore
import SwiftData
import SwiftUI

struct SettingsAccountSection: View {
    @Environment(SyncScheduler.self) private var syncScheduler
    @Environment(\.syncRecoveryAction) private var syncRecoveryAction
    @Query(sort: \SyncOutboxEntry.updatedAt, order: .reverse) private var outboxEntries: [SyncOutboxEntry]
    @Binding var accountSheet: SettingsAccountSheet?
    @State private var syncStatusRedrawDate = Date.distantPast

    private func displayState(now: Date) -> SyncStatusDisplayState {
        let entries = relevantOutboxEntries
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
            pendingCount: entries.filter { $0.status == .pending || $0.status == .inFlight }.count,
            failedCount: entries.filter { $0.status == .failed }.count,
            blockedEntityKinds: entries.filter { $0.status == .blocked }.compactMap(\.entityKind),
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

    private var relevantOutboxEntries: [SyncOutboxEntry] {
        outboxEntries.filter { entry in
            guard entry.isActive else { return false }
            guard entry.entityKind?.isV1Synced == true else { return false }
            if let owner = syncScheduler.currentOwnerTokenIdentifier {
                return entry.ownerTokenIdentifier == owner || entry.ownerTokenIdentifier == nil
            }
            return entry.ownerTokenIdentifier == nil
        }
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
        // Reading syncStatusRedrawDate here is what makes the bump redraw the row.
        syncStatusRow(displayState: displayState(now: max(.now, syncStatusRedrawDate)))
            .task(id: syncScheduler.syncStartedAt) { await redrawWhenSyncRunsLong() }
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
            } else {
                Text(displayState.trailingText)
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
