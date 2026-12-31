import BarosCore
import ClerkKit
@preconcurrency import ConvexMobile
import SwiftData
import SwiftUI
import UIKit

@main
struct BarosApp: App {
    private let modelContainer: ModelContainer
    private let convexClient: ConvexClientWithAuth<String>
    private let uiTestSyncOwner: String?
    private let uiTestSyncFailureMessage: String?
    #if DEBUG
    private let uiTestClerkSessionProvider: CurrentOwnerClerkSessionUITestProvider?
    #endif
    private let delaysCurrentOwnerStartForUITesting: Bool
    private let observesNetworkRecovery: Bool
    private let networkRecoveryActivity: NetworkRecoveryActivity
    private let networkPathObserver: NetworkPathObserver<
        NetworkRecoveryActivity.Candidate<CurrentOwnerCoordinator.NetworkRecoveryCandidate>
    >
    @Environment(\.scenePhase) private var scenePhase
    @State private var navigationState = AppNavigationState()
    @State private var activeWorkoutEngine = ActiveWorkoutEngine(
        restTimer: .live(),
        exerciseCollapseStore: WorkoutExerciseCollapseStore(defaults: .standard),
        reportSetSaveFailure: { SentrySetSaveFailureReporter.capture($0) }
    )
    @State private var workoutLiveActivityCoordinator = WorkoutLiveActivityCoordinator()
    @State private var appAppearanceStore: AppAppearancePreferenceStore
    @State private var syncScheduler: SyncScheduler
    @State private var currentOwnerCoordinator: CurrentOwnerCoordinator
    @State private var appleHealthController: AppleHealthController

    init() {
        let syncObservability = SentryRuntime.startIfEnabled()
        Clerk.configure(publishableKey: ClerkConfiguration.publishableKey)
        let convexClient = ConvexClientFactory.makeAuthenticatedClient()
        self.convexClient = convexClient

        let arguments = ProcessInfo.processInfo.arguments
        delaysCurrentOwnerStartForUITesting = arguments.contains(
            "--uitest-delay-current-owner-start"
        )
        #if DEBUG
        RPEPreference.applyUITestingOverrides(arguments: arguments)
        if arguments.contains("--uitest-disable-animations") {
            UIView.setAnimationsEnabled(false)
        }
        #endif
        let ownerLaunchConfiguration = CurrentOwnerLaunchConfiguration(arguments: arguments)
        observesNetworkRecovery = ownerLaunchConfiguration.observesNetworkRecovery
        let networkRecoveryActivity = NetworkRecoveryActivity()
        self.networkRecoveryActivity = networkRecoveryActivity
        uiTestSyncOwner = ownerLaunchConfiguration.fixedOwnerTokenIdentifier
        #if DEBUG
        let uiTestClerkSessionProvider = arguments.contains("--uitest-clerk-session-control")
            ? CurrentOwnerClerkSessionUITestProvider(
                ownerTokenIdentifier: uiTestSyncOwner ?? "issuer|ui_owner"
            )
            : nil
        self.uiTestClerkSessionProvider = uiTestClerkSessionProvider
        #endif
        uiTestSyncFailureMessage = if let uiTestSyncOwner,
                                      arguments.contains("--uitest-show-sync-failure") {
            "Convex function sync:fetchChanges failed for token \(uiTestSyncOwner)"
        } else {
            nil
        }
        FirstRunExperienceStore.resetForUITestingIfRequested(arguments: arguments)
        FirstRunExperienceStore.markSeenForUITestingIfRequested(arguments: arguments)
        ExercisePickerSortPreferenceStore.resetForUITestingIfRequested(arguments: arguments)
        AppAppearancePreferenceStore.resetForUITestingIfRequested(arguments: arguments)
        HomeRingPeriod.resetForUITestingIfRequested(arguments: arguments)
        SignedOutReminderStore.resetForUITestingIfRequested(arguments: arguments)
        WorkoutExerciseCollapseStore.resetForUITestingIfRequested(arguments: arguments)
        _appAppearanceStore = State(initialValue: AppAppearancePreferenceStore())

        do {
            let useInMemoryStore = arguments.contains("--uitest-in-memory-store")
            if arguments.contains("--uitest-reset-persistent-store") {
                try ModelContainerFactory.resetPersistentStoreFiles()
            }
            let container = try ModelContainerFactory.makeModelContainer(
                isStoredInMemoryOnly: useInMemoryStore
            )
            if let uiTestSyncOwner {
                try SeedDataService.seedIfNeeded(
                    context: container.mainContext,
                    ownerTokenIdentifier: uiTestSyncOwner
                )
            } else {
                try SeedDataService.seedIfNeeded(
                    context: container.mainContext,
                    ownerlessScope: .allExisting
                )
            }
            #if DEBUG
            try UITestFixtureSeeder.seedFixtures(
                from: arguments,
                ownerTokenIdentifier: uiTestSyncOwner
                    ?? UITestFixtureSeeder.signedOutOwner(in: arguments),
                context: container.mainContext
            )
            #endif
            RPEPreference.checkExistingRatingsOnce(context: container.mainContext)
            modelContainer = container

            let syncScheduler = SyncScheduler(observability: syncObservability)
            switch ownerLaunchConfiguration.startupMode {
            case .live:
                syncScheduler.configure(
                    coordinator: SyncCoordinator(
                        client: ConvexSyncClient(client: convexClient),
                        observability: syncObservability
                    ),
                    modelContext: container.mainContext
                )
            case .restoreCachedOwner, .signedOut:
                syncScheduler.configure(modelContext: container.mainContext)
            case .fixedOwner:
                break
            }
            _syncScheduler = State(initialValue: syncScheduler)
            let authenticationClient: any CurrentOwnerAuthenticationClient
            let clerkSessionProvider: any CurrentOwnerClerkSessionProviding
            let startupMode: CurrentOwnerCoordinator.StartupMode
            #if DEBUG
            if let uiTestClerkSessionProvider {
                syncScheduler.configure(modelContext: container.mainContext)
                authenticationClient = PendingCurrentOwnerUITestAuthenticationClient()
                clerkSessionProvider = uiTestClerkSessionProvider
                startupMode = .live
            } else {
                authenticationClient = ConvexCurrentOwnerAuthenticationClient(client: convexClient)
                clerkSessionProvider = ClerkCurrentOwnerSessionProvider()
                startupMode = ownerLaunchConfiguration.startupMode
            }
            #else
            authenticationClient = ConvexCurrentOwnerAuthenticationClient(client: convexClient)
            clerkSessionProvider = ClerkCurrentOwnerSessionProvider()
            startupMode = ownerLaunchConfiguration.startupMode
            #endif
            let currentOwnerCoordinator = CurrentOwnerCoordinator(
                authenticationClient: authenticationClient,
                syncScheduler: syncScheduler,
                clerkSessionProvider: clerkSessionProvider,
                startupMode: startupMode
            )
            _currentOwnerCoordinator = State(initialValue: currentOwnerCoordinator)
            _appleHealthController = State(initialValue: AppleHealthController(
                container: container,
                currentOwner: {
                    WorkoutLiveActivityOwnerResolutionPolicy.shouldDeferOwnerSensitiveWork(
                        currentOwnerState: currentOwnerCoordinator.state
                    ) ? .unresolved : .resolved(
                        ownerTokenIdentifier: currentOwnerCoordinator.localDataOwnerTokenIdentifier
                    )
                }
            ))
            networkPathObserver = NetworkPathObserver {
                networkRecoveryActivity.makeCandidate {
                    currentOwnerCoordinator.makeNetworkRecoveryCandidate()
                }
            }
        } catch {
            fatalError("Unable to initialize Baros persistence: \(error)")
        }
    }

    private var accountSignOutAction: AccountSignOutAction {
        #if DEBUG
        if let uiTestClerkSessionProvider {
            return AccountSignOutAction { uiTestClerkSessionProvider.signOut() }
        }
        if UITestAuthOverride.isForcedSignedIn {
            return AccountSignOutAction { }
        }
        #endif
        return .live
    }

    var body: some Scene {
        WindowGroup {
            AppShellView(
                navigationState: navigationState,
                activeWorkoutEngine: activeWorkoutEngine,
                workoutLiveActivityCoordinator: workoutLiveActivityCoordinator
            )
            #if DEBUG
            .overlay(alignment: .topTrailing) {
                AppAppearanceUITestProbe(appearance: appAppearanceStore.appearance)
            }
            #endif
            .preferredColorScheme(appAppearanceStore.appearance.preferredColorScheme)
            .modelContainer(modelContainer)
            .environment(Clerk.shared)
            .environment(appAppearanceStore)
            .environment(activeWorkoutEngine.restTimer)
            .environment(activeWorkoutEngine)
            .environment(syncScheduler)
            .environment(currentOwnerCoordinator)
            .environment(appleHealthController)
            .environment(\.accountSignOutAction, accountSignOutAction)
            .environment(
                \.syncRecoveryAction,
                SyncRecoveryAction { trigger in
                    currentOwnerCoordinator.requestSyncRecovery(for: trigger)
                }
            )
            .environment(
                \.accountDeletionFactory,
                AccountDeletionFactory.live(
                    syncClient: ConvexSyncClient(client: convexClient),
                    localDataResetObserver: appleHealthController,
                    exerciseCollapseStore: activeWorkoutEngine.exerciseCollapseStore
                )
            )
            .overlay(alignment: .bottom) {
                if uiTestSyncOwner != nil {
                    Text("UITestSyncRequestCount-\(syncScheduler.requestCount)")
                        .font(.caption2)
                        .accessibilityIdentifier("UITestSyncRequestCount")
                }
            }
            #if DEBUG
            .overlay(alignment: .topLeading) {
                ExerciseHistoryUITestMetricsOverlay()
            }
            .overlay(alignment: .trailing) {
                CurrentOwnerSwitchUITestControl(syncScheduler: syncScheduler)
            }
            .overlay(alignment: .leading) {
                CloudDeletionUITestReleaseControl()
            }
            .overlay(alignment: .top) {
                if let uiTestClerkSessionProvider {
                    VStack {
                        Button("Simulate Clerk Sign Out") { uiTestClerkSessionProvider.signOut() }
                            .accessibilityIdentifier("UITestClerkSignOutButton")
                        Button("Simulate Clerk Account Switch") { uiTestClerkSessionProvider.switchAccount() }
                            .accessibilityIdentifier("UITestClerkAccountSwitchButton")
                    }
                    .font(.caption2)
                }
            }
            #endif
            .task {
                if delaysCurrentOwnerStartForUITesting {
                    try? await Task.sleep(for: .milliseconds(500))
                }
                currentOwnerCoordinator.start()
                networkRecoveryActivity.setActive(scenePhase == .active)
                if observesNetworkRecovery {
                    networkPathObserver.start(
                        onAvailabilityChange: { availability in
                            syncScheduler.updateNetworkAvailability(availability)
                        },
                        onNetworkRecovery: { candidate in
                            networkRecoveryActivity.performIfCurrent(candidate) { ownerCandidate in
                                currentOwnerCoordinator.networkDidRecover(ownerCandidate)
                            }
                        }
                    )
                }
                if let uiTestSyncFailureMessage {
                    syncScheduler.recordFailureForTesting(message: uiTestSyncFailureMessage)
                }
            }
            .onChange(of: scenePhase) { _, newScenePhase in
                networkRecoveryActivity.setActive(newScenePhase == .active)
                guard newScenePhase == .active else { return }
                currentOwnerCoordinator.appDidEnterForeground()
            }
        }
    }
}

#if DEBUG
private struct CurrentOwnerSwitchUITestControl: View {
    let syncScheduler: SyncScheduler

    var body: some View {
        if ProcessInfo.processInfo.arguments.contains("--uitest-current-owner-switch-control") {
            Button("Simulate Account Switch") {
                syncScheduler.pauseCloudSync()
                _ = syncScheduler.activateValidatedOwnerTokenIdentifier("issuer|uitest_replacement_owner")
            }
            .font(.caption2)
            .accessibilityIdentifier("UITestCurrentOwnerSwitchButton")
        }
    }
}

private struct AppAppearanceUITestProbe: View {
    @Environment(\.colorScheme) private var colorScheme

    let appearance: AppAppearance

    var body: some View {
        if ProcessInfo.processInfo.arguments.contains("--uitest-inspect-app-appearance") {
            Text("App appearance test state")
                .font(.system(size: 1))
                .foregroundStyle(.clear)
                .frame(width: 1, height: 1)
                .accessibilityIdentifier("UITestAppAppearance")
                .accessibilityLabel("App appearance test state")
                .accessibilityValue(
                    "\(appearance.displayName), \(appearance.systemImage), \(effectiveDisplayName)"
                )
                .allowsHitTesting(false)
        }
    }

    private var effectiveDisplayName: String {
        switch colorScheme {
        case .dark:
            "Dark"
        case .light:
            "Light"
        @unknown default:
            "Unknown"
        }
    }
}

private struct ExerciseHistoryUITestMetricsOverlay: View {
    private let metrics = ExerciseHistoryUITestMetrics.shared
    @State private var displayedResolutionCount = 0
    @State private var displayedResolutionTimeMilliseconds = 0.0

    var body: some View {
        if metrics.isEnabled {
            VStack(alignment: .leading, spacing: 0) {
                Text(
                    "resolutions=\(displayedResolutionCount) "
                        + "resolutionTimeMilliseconds=\(displayedResolutionTimeMilliseconds)"
                )
                .font(.caption2)
                .accessibilityIdentifier("UITestExerciseHistoryMetrics")

                Button("Refresh history metrics") {
                    displayedResolutionCount = metrics.resolutionCount
                    displayedResolutionTimeMilliseconds = metrics.resolutionTimeMilliseconds
                }
                .font(.caption2)
                .accessibilityIdentifier("UITestExerciseHistoryMetricsRefresh")
            }
        }
    }
}
#endif
