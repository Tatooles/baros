#if DEBUG
import BarosCore
import Combine
import ConvexMobile
import SwiftData
import SwiftUI

@MainActor
struct DeveloperDiagnosticsView: View {
    @Environment(SyncScheduler.self) private var syncScheduler
    @Query(sort: \SyncOutboxEntry.updatedAt, order: .reverse) private var outboxEntries: [SyncOutboxEntry]
    @State private var client = ConvexClientFactory.makeAuthenticatedClient()
    @State private var authStateLabel = "Loading"
    @State private var smokeResult = "Not checked"
    @State private var authStateTask: Task<Void, Never>?
    @State private var smokeTask: Task<Void, Never>?
    @State private var recentHealthWorkouts = "Checking..."

    var body: some View {
        Form {
            Section("Source") {
                if let sourceMetadata = AppBuildInfo.current.sourceMetadata {
                    diagnosticsRow(
                        title: "Branch",
                        value: sourceMetadata.branchDisplay,
                        valueIdentifier: "DeveloperDiagnosticsSourceBranch"
                    )
                    diagnosticsRow(
                        title: "Source",
                        value: sourceMetadata.sourceDescription,
                        valueIdentifier: "DeveloperDiagnosticsSourceDescription"
                    )
                    diagnosticsRow(
                        title: "Built",
                        value: sourceMetadata.builtAtDisplay,
                        valueIdentifier: "DeveloperDiagnosticsBuiltAt"
                    )
                    diagnosticsRow(
                        title: "Configuration",
                        value: sourceMetadata.configurationDisplay,
                        valueIdentifier: "DeveloperDiagnosticsBuildConfiguration"
                    )
                } else {
                    diagnosticsRow(
                        title: "Source",
                        value: "Unavailable",
                        valueIdentifier: "DeveloperDiagnosticsSourceDescription"
                    )
                }
            }

            Section("Environment") {
                diagnosticsRow(
                    title: "Mode",
                    value: AppEnvironmentConfiguration.current.environment.rawValue,
                    valueIdentifier: "DeveloperDiagnosticsEnvironment"
                )
                diagnosticsRow(
                    title: "Clerk Domain",
                    value: ClerkConfiguration.associatedDomain,
                    valueIdentifier: "DeveloperDiagnosticsClerkDomain"
                )
            }

            Section("Convex") {
                diagnosticsRow(
                    title: "Deployment",
                    value: ConvexConfiguration.deploymentURLString,
                    valueIdentifier: "DeveloperDiagnosticsConvexDeployment"
                )
                diagnosticsRow(
                    title: "Auth State",
                    value: authStateLabel,
                    valueIdentifier: "DeveloperDiagnosticsAuthState"
                )
            }

            Section("Auth Smoke") {
                Button {
                    checkConvexAuth()
                } label: {
                    Label("Check Convex Auth", systemImage: "checkmark.shield")
                }
                .accessibilityIdentifier("DeveloperDiagnosticsCheckConvexAuthButton")

                Text(smokeResult)
                    .font(.footnote.monospaced())
                    .foregroundStyle(AppTheme.textSecondary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("DeveloperDiagnosticsConvexAuthResult")
            }

            Section("Sync") {
                Text(syncDiagnostics.summary)
                    .font(.footnote.monospaced())
                    .foregroundStyle(AppTheme.textSecondary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("DeveloperDiagnosticsSyncSummary")
            }

            Section {
                Text(watchLaunchDiagnostics)
                    .font(.footnote.monospaced())
                    .foregroundStyle(AppTheme.textSecondary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("DeveloperDiagnosticsWatchLaunches")
                Button {
                    UIPasteboard.general.string = watchLaunchDiagnostics
                } label: {
                    Label("Copy Watch Launches", systemImage: "doc.on.doc")
                }
            } header: {
                Text("Apple Watch Launches")
            } footer: {
                Text("Seconds after the iPhone asked the Watch to start. readyReceived after timedOut, or lateReadyDeclined, means the Watch was ready only after the iPhone gave up.")
            }

            Section {
                Text(healthReport)
                    .font(.footnote.monospaced())
                    .foregroundStyle(AppTheme.textSecondary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("DeveloperDiagnosticsHealthReport")
                Button {
                    UIPasteboard.general.string = healthReport
                } label: {
                    Label("Copy Apple Health Report", systemImage: "doc.on.doc")
                }
                .accessibilityIdentifier("DeveloperDiagnosticsCopyHealthButton")
            } header: {
                Text("Apple Health Recording")
            } footer: {
                Text("The report has calories, average heart rate, and time in zones for the latest workouts Baros saved. It stays on this iPhone unless you copy it.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppTheme.canvasBackground.ignoresSafeArea())
        .navigationTitle("Developer Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            observeAuthState()
            recentHealthWorkouts = await HealthRecordingDiagnostics.recentSavedWorkouts()
        }
        .onDisappear {
            authStateTask?.cancel()
            authStateTask = nil
            smokeTask?.cancel()
            smokeTask = nil
        }
    }

    private var syncDiagnostics: SyncDiagnosticsSnapshot {
        let entries = outboxEntries
            .filter { entry in
                guard entry.isActive else { return false }
                guard entry.entityKind?.isV1Synced == true else { return false }
                if let owner = syncScheduler.currentOwnerTokenIdentifier {
                    return entry.ownerTokenIdentifier == owner || entry.ownerTokenIdentifier == nil
                }
                return true
            }
            .map { entry in
                SyncDiagnosticsEntry(
                    entityKind: entry.entityKindRaw,
                    operation: entry.operationRaw,
                    status: entry.statusRaw,
                    ownerTokenIdentifier: entry.ownerTokenIdentifier,
                    attemptCount: entry.attemptCount,
                    updatedAt: entry.updatedAt,
                    lastErrorMessage: entry.lastErrorMessage
                )
            }

        return SyncDiagnosticsSnapshot.make(
            ownerTokenIdentifier: syncScheduler.currentOwnerTokenIdentifier,
            isSyncing: syncScheduler.isSyncing,
            lastFailureMessage: syncScheduler.lastFailure?.message,
            entries: entries
        )
    }

    /// The last Watch launches' timings, newest first, then the Watch's own launch log.
    private var watchLaunchDiagnostics: String {
        let defaults = UserDefaults.standard
        let launches = (defaults.array(forKey: LaunchTimings.key) as? [[String: String]] ?? []).reversed().map { launch in
            launch.sorted { lhs, rhs in
                if lhs.key == "requestedAt" { return true }
                if rhs.key == "requestedAt" { return false }
                return (Double(lhs.value) ?? 0) < (Double(rhs.value) ?? 0)
            }
            .map { "\($0.key) \($0.value)" }
            .joined(separator: "\n")
        }
        let watchEvents = (defaults.stringArray(forKey: WatchDiagnostics.storeKey) ?? []).suffix(40)
        let sections = [
            launches.isEmpty ? "No launches yet." : launches.joined(separator: "\n\n"),
            watchEvents.isEmpty ? "No Watch events yet." : "Watch:\n" + watchEvents.joined(separator: "\n"),
        ]
        return sections.joined(separator: "\n\n")
    }

    /// What the last recordings could collect, did collect, and saved, on the iPhone and the Watch, then the
    /// latest workouts Baros saved to Health.
    private var healthReport: String {
        let events = (UserDefaults.standard.stringArray(forKey: WatchDiagnostics.storeKey) ?? [])
            .filter { $0.contains(" health: ") }
        let recordings = events.isEmpty ? "No recordings yet." : events.suffix(20).joined(separator: "\n")
        return recordings + "\n\nIn Health:\n" + recentHealthWorkouts
    }

    private func diagnosticsRow(title: String, value: String, valueIdentifier: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer(minLength: 16)
            Text(value)
                .foregroundStyle(AppTheme.textSecondary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
                .accessibilityIdentifier(valueIdentifier)
        }
    }

    private func observeAuthState() {
        guard authStateTask == nil else { return }

        authStateTask = Task {
            for await state in client.authState.values {
                switch state {
                case .loading:
                    authStateLabel = "Loading"
                case .unauthenticated:
                    authStateLabel = "Unauthenticated"
                case .authenticated:
                    authStateLabel = "Authenticated"
                }
            }
        }
    }

    private func checkConvexAuth() {
        smokeTask?.cancel()
        smokeResult = "Checking..."

        smokeTask = Task {
            do {
                let publisher = client.subscribe(
                    to: "authSmoke:me",
                    yielding: ConvexAuthSmokeIdentity.self
                )

                for try await identity in publisher.values {
                    smokeResult = """
                    tokenIdentifier: \(identity.tokenIdentifier)
                    subject: \(identity.subject)
                    issuer: \(identity.issuer)
                    email: \(identity.email ?? "nil")
                    """
                    break
                }
            } catch {
                smokeResult = error.localizedDescription
            }
        }
    }
}

private struct ConvexAuthSmokeIdentity: Decodable {
    let tokenIdentifier: String
    let subject: String
    let issuer: String
    let email: String?
}
#endif
