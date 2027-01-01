import BarosCore
import SwiftData
import SwiftUI
import UIKit

/// Finds the active workout. SwiftData refetches a query on every save, so this view's body runs
/// after every set, and `AppShellContent` is rebuilt only when the answer changes.
struct AppShellView: View {
    @Environment(CurrentOwnerCoordinator.self) private var currentOwnerCoordinator
    let navigationState: AppNavigationState
    let activeWorkoutEngine: ActiveWorkoutEngine
    let workoutLiveActivityCoordinator: WorkoutLiveActivityCoordinator
    @Query(filter: WorkoutSession.activeRows, sort: \.startedAt, order: .reverse)
    private var activeSessions: [WorkoutSession]
    @State private var updateService = AppUpdateService.live()

    var body: some View {
        let activeSession = WorkoutSession.visibleActiveSessions(
            from: activeSessions,
            ownerTokenIdentifier: currentOwnerCoordinator.localDataOwnerTokenIdentifier
        ).first
        AppShellContent(
            navigationState: navigationState,
            activeWorkoutEngine: activeWorkoutEngine,
            workoutLiveActivityCoordinator: workoutLiveActivityCoordinator,
            updateService: updateService,
            activeSession: activeSession,
            activeSessionID: activeSession?.id,
            hasUnfinishedWorkout: activeSessions.contains { !$0.isDeleted }
        )
        .equatable()
    }
}

/// Rebuilding this view also re-sends the environment to the workout sheet, which then redraws every
/// label and field in the workout.
private struct AppShellContent: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @Environment(CurrentOwnerCoordinator.self) private var currentOwnerCoordinator
    @Environment(AppleHealthController.self) private var appleHealthController
    @Bindable var navigationState: AppNavigationState
    @Bindable var activeWorkoutEngine: ActiveWorkoutEngine
    let workoutLiveActivityCoordinator: WorkoutLiveActivityCoordinator
    let updateService: AppUpdateService
    let activeSession: WorkoutSession?
    /// A save reports every property of the workout as changed, so reading even `activeSession.id`
    /// in `body` would rebuild this view after every set.
    let activeSessionID: UUID?
    /// Includes a workout the current owner can't see.
    let hasUnfinishedWorkout: Bool
    private let firstRunStore = FirstRunExperienceStore()
    @State private var launchPresentation: LaunchExperiencePresentation?
    @State private var hasMadeLaunchExperienceDecision = false
    @State private var prepareActiveWorkoutForMinimization: (() -> Void)?

    var body: some View {
        tabShell
            .task(id: scenePhase) {
                if scenePhase == .active { await updateService.check() }
            }
            .background {
                RestTimerLifecycleObserver(session: activeSession, timer: activeWorkoutEngine.restTimer,
                    ownerState: currentOwnerCoordinator.state)
            }
            .onChange(of: uiHangShellState, initial: true) { oldState, newState in
                let context = UIHangContextObservability.shared
                context.shellChanged(screen: newState.screen, presentation: newState.presentation)
                if newState.presentation == .activeWorkout,
                   oldState.presentation != .activeWorkout || oldState == newState,
                   let activeSession {
                    let size = UIHangWorkoutSize(session: activeSession)
                    context.activeWorkoutBecameCurrent(exerciseCount: size.exerciseCount, setCount: size.setCount)
                }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                let diagnosticPhase: UIHangScenePhase = switch phase {
                case .active: .active
                case .inactive: .inactive
                case .background: .background
                @unknown default: .inactive
                }
                UIHangContextObservability.shared.sceneChanged(to: diagnosticPhase)
                activeWorkoutEngine.restTimer.setScenePhase(RestTimerScenePhase(phase))
            }
            .tint(AppTheme.brandAccentForeground)
            .tabBarMinimizeBehavior(.never)
            .alert("Couldn't Save Template", isPresented: $activeWorkoutEngine.failedToSaveTemplate) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Your workout was saved. Save it as a template from History.")
            }
            .safeAreaInset(edge: .bottom) {
                GlobalSyncFailureNotice(navigationState: navigationState)
            }
            .sheet(isPresented: activeWorkoutPresentationBinding, onDismiss: {
                activeWorkoutEngine.clearSetSaveIfInaccessible(in: activeSession)
                if activeWorkoutEngine.hasPendingSetSave {
                    navigationState.presentActiveWorkout()
                }
            }) {
                if let activeSession {
                    NavigationStack {
                        ZStack(alignment: .topTrailing) {
                            WorkoutSessionView(
                                session: activeSession,
                                engine: activeWorkoutEngine,
                                navigationState: navigationState,
                                onMinimizePreparationChanged: { action in
                                    prepareActiveWorkoutForMinimization = action
                                }
                            )

                            #if DEBUG
                            if ProcessInfo.processInfo.arguments.contains("--uitest-active-workout-current-owner-change-control") {
                                Button("Simulate Current Owner Change") {
                                    activeSession.syncOwnerTokenIdentifier = "issuer|uitest_replacement_owner"
                                    activeSession.touch()
                                    try? modelContext.save()
                                }
                                .font(.caption2)
                                .accessibilityIdentifier("UITestActiveWorkoutCurrentOwnerChangeButton")
                            }
                            #endif
                        }
                        .padding(.top, 16)
                        .background(AppTheme.canvasBackground.ignoresSafeArea())
                    }
                    .tint(AppTheme.brandAccentForeground)
                    .interactiveDismissDisabled(activeWorkoutEngine.hasPendingSetSave)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                    .accessibilityIdentifier("ActiveWorkoutSheet")
                    .background {
                        ActiveWorkoutPresentationCompletionObserver {
                            navigationState.activeWorkoutPresentationDidFinish()
                        }
                        .frame(width: 0, height: 0)
                    }
                }
            }
            .sheet(item: $launchPresentation) { presentation in
                LaunchExperienceSheet(presentation: presentation) {
                    switch presentation {
                    case .onboarding:
                        completeLaunchPresentation(presentation)
                    case .whatsNew:
                        launchPresentation = nil
                    }
                }
                .onDisappear {
                    markWhatsNewSeenIfNeeded(presentation)
                }
                .accessibilityDynamicTypeForUITesting()
            }
            .onChange(of: activeSessionID, initial: true) { _, sessionID in
                if sessionID != nil {
                    launchPresentation = nil
                }
                navigationState.reconcileActiveWorkout(sessionID: sessionID)
                chooseLaunchExperienceIfReady()
            }
            .onChange(of: currentOwnerCoordinator.state, initial: true) { _, _ in
                chooseLaunchExperienceIfReady()
            }
            .workoutLiveActivityIntegration(
                session: activeSession,
                restTimer: activeWorkoutEngine.restTimer,
                navigationState: navigationState,
                coordinator: workoutLiveActivityCoordinator,
                willHandleWorkoutLiveActivityLink: { launchPresentation = nil }
            )
            .appleHealthIntegration(
                controller: appleHealthController,
                activeSessionID: activeSessionID
            )
            .onChange(of: activeSessionID, initial: true) { _, _ in
                activeWorkoutEngine.clearSetSaveIfInaccessible(in: activeSession)
            }
            .onChange(of: currentOwnerCoordinator.localDataOwnerTokenIdentifier, initial: true) { _, owner in
                activeWorkoutEngine.restSettingsOwnerTokenIdentifier = owner
                activeWorkoutEngine.discardSetSave()
            }
            .task {
                activeWorkoutEngine.loadActiveSession(
                    ownerTokenIdentifier: currentOwnerCoordinator.localDataOwnerTokenIdentifier,
                    context: modelContext
                )
            }
            .accessibilityDynamicTypeForUITesting()
    }

    private var isIdleForAppUpdate: Bool {
        if case .resolving = currentOwnerCoordinator.state { return false }
        return hasMadeLaunchExperienceDecision && launchPresentation == nil
            && firstRunStore.state.hasCompletedOnboarding
            && !activeWorkoutEngine.isAccountTransitionInProgress
            && !hasUnfinishedWorkout
            && !navigationState.isActiveWorkoutPresented
    }

    private struct UIHangShellState: Equatable {
        let screen: UIHangScreen
        let presentation: UIHangPresentation?
    }

    private var uiHangShellState: UIHangShellState {
        let presentation: UIHangPresentation?
        if navigationState.isActiveWorkoutPresented, activeSession != nil {
            presentation = .activeWorkout
        } else {
            presentation = switch launchPresentation {
            case .onboarding: .onboarding
            case .whatsNew: .whatsNew
            case nil: nil
            }
        }
        return UIHangShellState(screen: UIHangScreen(tab: navigationState.selectedTab), presentation: presentation)
    }

    private var updateOffer: AppUpdateOffer? {
        isIdleForAppUpdate ? updateService.offer : nil
    }

    private var showsActiveWorkoutAccessory: Bool {
        navigationState.mountsActiveWorkoutAccessory && activeSession != nil
    }

    @ViewBuilder
    private var tabShell: some View {
        if #available(iOS 26.1, *) {
            tabs
                .tabViewBottomAccessory(isEnabled: showsActiveWorkoutAccessory || updateOffer != nil) {
                    if showsActiveWorkoutAccessory {
                        activeWorkoutAccessory
                    } else if let updateOffer {
                        AppUpdateBar(offer: updateOffer) { updateService.dismiss(updateOffer) }
                            .accessibilityDynamicTypeForUITesting()
                    }
                }
        // iOS 26.0 has no `isEnabled`, so adding the accessory rebuilds the tabs and closes any sheet
        // open on them. The update bar can appear at any moment, so it's left out there.
        } else if showsActiveWorkoutAccessory {
            tabs
                .tabViewBottomAccessory {
                    activeWorkoutAccessory
                }
        } else {
            tabs
        }
    }

    private var tabs: some View {
        TabView(selection: $navigationState.selectedTab) {
            NavigationStack(path: $navigationState.historyPath) {
                HistoryView(navigationState: navigationState)
            }
            .tabItem {
                Label(AppTab.history.title, systemImage: AppTab.history.symbolName)
                    .accessibilityIdentifier(AppTab.history.accessibilityIdentifier)
            }
            .tag(AppTab.history)

            NavigationStack {
                HomeView(
                    navigationState: navigationState,
                    activeWorkoutEngine: activeWorkoutEngine,
                    activeSession: activeSession
                )
                .equatable()
            }
            .tabItem {
                Label(AppTab.home.title, systemImage: AppTab.home.symbolName)
                    .accessibilityIdentifier(AppTab.home.accessibilityIdentifier)
            }
            .tag(AppTab.home)

            NavigationStack(path: $navigationState.settingsPath) {
                SettingsTabView()
            }
            .tabItem {
                Label(AppTab.settings.title, systemImage: AppTab.settings.symbolName)
                    .accessibilityIdentifier(AppTab.settings.accessibilityIdentifier)
            }
            .tag(AppTab.settings)
        }
    }

    @ViewBuilder
    private var activeWorkoutAccessory: some View {
        if let activeSession {
            ActiveWorkoutAccessoryView(
                session: activeSession,
                restTimer: activeWorkoutEngine.restTimer,
                showsReturnAction: navigationState.showsActiveWorkoutReturnAction,
                returnToActiveWorkout: { navigationState.presentActiveWorkout() }
            )
            .accessibilityDynamicTypeForUITesting()
        }
    }

    private var activeWorkoutPresentationBinding: Binding<Bool> {
        Binding(
            get: {
                navigationState.isActiveWorkoutPresented && activeSession != nil
            },
            set: { isPresented in
                if isPresented {
                    navigationState.presentActiveWorkout()
                } else {
                    guard !activeWorkoutEngine.hasPendingSetSave else { return }
                    prepareActiveWorkoutForMinimization?()
                    navigationState.minimizeActiveWorkout()
                }
            }
        )
    }

    private func presentLaunchExperienceIfNeeded() {
        guard launchPresentation == nil else {
            return
        }

        let currentAppVersion = AppBuildInfo.current.version
        let currentRelease = AppReleaseCatalog.definition(for: currentAppVersion)
        completeOnboardingSilentlyIfSignedIn()
        let state = firstRunStore.state
        launchPresentation = LaunchExperienceCoordinator.nextPresentation(
            state: state,
            currentRelease: currentRelease
        )

        if launchPresentation == nil, state.hasCompletedOnboarding {
            firstRunStore.markAppVersionProcessed(currentAppVersion)
        }
    }

    private func chooseLaunchExperienceIfReady() {
        guard !hasMadeLaunchExperienceDecision else { return }

        switch LaunchExperienceCoordinator.decision(
            currentOwnerState: currentOwnerCoordinator.state,
            activeWorkoutID: activeSessionID
        ) {
        case .deferUntilOwnerScopeResolves:
            return
        case .skipForActiveWorkout:
            hasMadeLaunchExperienceDecision = true
            completeOnboardingSilentlyIfSignedIn()
        case .evaluateStore:
            hasMadeLaunchExperienceDecision = true
            presentLaunchExperienceIfNeeded()
        }
    }

    private func completeOnboardingSilentlyIfSignedIn() {
        guard LaunchExperienceCoordinator.shouldCompleteOnboardingSilently(
            state: firstRunStore.state,
            currentOwnerState: currentOwnerCoordinator.state
        ) else {
            return
        }

        firstRunStore.markOnboardingCompleted(
            currentRelease: AppReleaseCatalog.definition(for: AppBuildInfo.current.version)
        )
    }

    private func completeLaunchPresentation(_ presentation: LaunchExperiencePresentation) {
        switch presentation {
        case .onboarding:
            firstRunStore.markOnboardingCompleted(
                currentRelease: AppReleaseCatalog.definition(for: AppBuildInfo.current.version)
            )
        case .whatsNew(let release):
            firstRunStore.markWhatsNewSeen(version: release.version)
            firstRunStore.markAppVersionProcessed(AppBuildInfo.current.version)
        }

        launchPresentation = nil
    }

    private func markWhatsNewSeenIfNeeded(_ presentation: LaunchExperiencePresentation) {
        guard case .whatsNew(let release) = presentation else {
            return
        }

        firstRunStore.markWhatsNewSeen(version: release.version)
        firstRunStore.markAppVersionProcessed(AppBuildInfo.current.version)
    }
}

extension AppShellContent: @MainActor Equatable {
    static func == (lhs: AppShellContent, rhs: AppShellContent) -> Bool {
        lhs.navigationState === rhs.navigationState
            && lhs.activeWorkoutEngine === rhs.activeWorkoutEngine
            && lhs.workoutLiveActivityCoordinator === rhs.workoutLiveActivityCoordinator
            && lhs.updateService === rhs.updateService
            && lhs.activeSession === rhs.activeSession
            && lhs.activeSessionID == rhs.activeSessionID
            && lhs.hasUnfinishedWorkout == rhs.hasUnfinishedWorkout
    }
}

private extension View {
    @ViewBuilder
    func accessibilityDynamicTypeForUITesting() -> some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--uitest-accessibility-dynamic-type") {
            dynamicTypeSize(.accessibility3)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

private struct ActiveWorkoutPresentationCompletionObserver: UIViewControllerRepresentable {
    let onPresentationCompleted: () -> Void

    func makeUIViewController(context: Context) -> ObserverViewController {
        ObserverViewController(onPresentationCompleted: onPresentationCompleted)
    }

    func updateUIViewController(_ viewController: ObserverViewController, context: Context) {
        viewController.onPresentationCompleted = onPresentationCompleted
    }

    final class ObserverViewController: UIViewController {
        var onPresentationCompleted: () -> Void
        private var hasReportedAppearance = false

        init(onPresentationCompleted: @escaping () -> Void) {
            self.onPresentationCompleted = onPresentationCompleted
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !hasReportedAppearance else { return }
            hasReportedAppearance = true
            onPresentationCompleted()
        }
    }
}

/// The only view in the shell that reads sync state. That state changes at every step of a sync and
/// every upload saves an outbox entry, so reading either in `AppShellContent` rebuilds every tab.
private struct GlobalSyncFailureNotice: View {
    @Environment(SyncScheduler.self) private var syncScheduler
    @Environment(\.syncRecoveryAction) private var syncRecoveryAction
    let navigationState: AppNavigationState
    @State private var dismissedFailureSignature: String?
    @Query(filter: SyncOutboxEntry.needsAttention) private var failedOutboxEntries: [SyncOutboxEntry]
    private let presentation = SyncFailureNoticePresentation()

    var body: some View {
        let failedEntries = presentation.reportedEntries(
            in: failedOutboxEntries,
            ownerTokenIdentifier: syncScheduler.currentOwnerTokenIdentifier
        )
        let displayState = displayState(failedEntries: failedEntries)
        let failureSignature = presentation.failureSignature(
            lastFailure: syncScheduler.lastFailure,
            failedEntries: failedEntries
        )
        if presentation.shouldShowNotice(
            showsGlobalFailureNotice: displayState.showsGlobalFailureNotice,
            currentFailureSignature: failureSignature,
            dismissedFailureSignature: dismissedFailureSignature
        ) {
            GlobalSyncFailureBanner(
                title: displayState.failureNoticeTitle ?? "Cloud sync failed",
                message: displayState.failureNoticeMessage ?? "Your data is saved on this iPhone.",
                retry: { syncRecoveryAction(.manualRetry) },
                details: { navigationState.openSyncSettings() },
                dismiss: {
                    dismissedFailureSignature = presentation.dismissedSignature(
                        currentFailureSignature: failureSignature,
                        dismissedFailureSignature: dismissedFailureSignature
                    )
                }
            )
            .padding(.horizontal, AppTheme.shellPadding)
            .padding(.bottom, 8)
        }
    }

    private func displayState(failedEntries: [SyncOutboxEntry]) -> SyncStatusDisplayState {
        SyncStatusDisplayState.make(
            ownerTokenIdentifier: syncScheduler.currentOwnerTokenIdentifier,
            isSyncing: syncScheduler.isSyncing,
            networkAvailability: syncScheduler.networkAvailability,
            transientCondition: syncScheduler.lastTransientCondition?.errorCode,
            hasQueuedSyncRequest: syncScheduler.hasQueuedSyncRequest,
            lastSyncedAt: syncScheduler.lastSyncedAt,
            lastFailureMessage: syncScheduler.lastFailure?.message,
            lastFailureReason: syncScheduler.lastFailure?.reason,
            // The banner never shows the waiting count; Settings does.
            pendingCount: 0,
            failedCount: failedEntries.filter { $0.status == .failed }.count,
            blockedEntityKinds: failedEntries.filter { $0.status == .blocked }.compactMap(\.entityKind)
        )
    }
}

private struct GlobalSyncFailureBanner: View {
    let title: String
    let message: String
    let retry: () -> Void
    let details: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.icloud")
                    .foregroundStyle(AppTheme.destructiveForeground)
                    .font(.title3.weight(.semibold))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(AppTheme.textPrimary)
                    Text(message)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(AppTheme.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                Button(action: dismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
                .accessibilityIdentifier("GlobalSyncDismissButton")
            }

            HStack(spacing: 8) {
                Button("Retry", action: retry)
                    .buttonStyle(.glassProminent)
                    .tint(AppTheme.brandAccentFill)
                    .accessibilityIdentifier("GlobalSyncRetryButton")
                Button("Details", action: details)
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("GlobalSyncDetailsButton")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(AppTheme.destructiveForeground)
        )
        .gesture(
            DragGesture(minimumDistance: 20)
                .onEnded { value in
                    if abs(value.translation.width) > 40 || abs(value.translation.height) > 40 {
                        dismiss()
                    }
                }
        )
        .accessibilityAction(.escape, dismiss)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("GlobalSyncFailureBanner")
    }
}
