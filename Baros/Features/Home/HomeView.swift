import BarosCore
import SwiftData
import SwiftUI

struct HomeView: View {
    @Environment(CurrentOwnerCoordinator.self) private var currentOwnerCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var navigationState: AppNavigationState
    @Bindable var activeWorkoutEngine: ActiveWorkoutEngine
    let activeSession: WorkoutSession?
    @Query(filter: WorkoutSession.completedRows, sort: \.startedAt, order: .reverse)
    private var sessions: [WorkoutSession]
    @Query(filter: WorkoutSession.activeRows) private var activeSessions: [WorkoutSession]
    @Environment(\.modelContext) private var modelContext
    @State private var contentCache = HomeContentCache()
    @State private var savedHistoryChangeCount = 0
    @State private var startSheetPresentation: HomeStartSheetPresentation?
    @State private var quickStartSelection: HomeQuickStartSelection?
    @State private var presentsWorkoutAfterStart = false
    @State private var sessionIDHiddenDuringLaunchHandoff: UUID?
    @State private var now = Date.now
    @State private var replayID = 0
    @State private var ring = HomeRingModel(workouts: [], now: .now, calendar: .current)
    @State private var openedWorkoutID: UUID?
    @State private var ringWorkoutChoice: HomeRingWorkoutChoice?
    @AppStorage(HomeRingPeriod.storageKey) private var periodRaw = HomeRingPeriod.month.rawValue
    #if DEBUG
    private let fixture = HomeRingFixture.launchFixture
    #endif

    var body: some View {
        let snapshotNow = Date.now
        let derived = contentCache.value(
            sessions: sessions,
            ownerTokenIdentifier: currentOwnerCoordinator.localDataOwnerTokenIdentifier,
            savedHistoryChangeCount: savedHistoryChangeCount,
            now: snapshotNow,
            ringWorkouts: { ringWorkouts(content: $0, now: snapshotNow) }
        )
        let content = derived.content
        let ringInput = HomeRingInput(workouts: derived.ringWorkouts,
                                      day: Calendar.current.startOfDay(for: snapshotNow), calendar: .current)
        let primary = HomePrimaryWorkoutPresentation(
            activeSession: activeSession,
            sessionIDHiddenDuringLaunchHandoff: sessionIDHiddenDuringLaunchHandoff,
            now: now
        )

        GeometryReader { geometry in
            let layout = HomeLayout(size: geometry.size, safeAreaInsets: geometry.safeAreaInsets,
                                    foldMidX: Self.foldMidX(in: geometry))
            let arrangement = layout.isWide
                ? AnyLayout(HStackLayout(alignment: .center, spacing: HomeLayout.columnSpacing))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            ScrollView(showsIndicators: false) {
                arrangement {
                    VStack(alignment: .leading, spacing: 0) {
                        header
                        WorkoutRecoveryNotice()
                        Spacer(minLength: layout.isWide ? 16 : 20)
                        ringSection(diameter: layout.ringDiameter, content: content)
                        Spacer(minLength: layout.isWide ? 0 : 28)
                    }
                    .frame(width: layout.isWide ? layout.leadingColumnWidth : nil)
                    actions(content: content, primaryPresentation: primary, hasHistory: ring.totalWorkouts > 0,
                            bleedsPills: !layout.isWide)
                        .frame(maxWidth: layout.isWide ? HomeLayout.actionsMaxWidth : .infinity)
                        .frame(maxWidth: .infinity)
                        .accessibilitySortPriority(-1)
                }
                .padding(.horizontal, HomeLayout.horizontalPadding)
                .padding(.top, 14)
                .padding(.bottom, 24)
                .frame(minHeight: geometry.size.height, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("HomeScrollView")
        }
        .background(AppTheme.canvasBackground.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(item: $openedWorkoutID) { id in
            WorkoutHistoryDestinationView(sessionID: id)
        }
        .confirmationDialog("Open a workout", isPresented: Binding(
            get: { ringWorkoutChoice != nil }, set: { if !$0 { ringWorkoutChoice = nil } }
        ), titleVisibility: .hidden, presenting: ringWorkoutChoice) { choice in
            ForEach(choice.options) { option in
                Button(option.label) { openedWorkoutID = option.id }
            }
        }
        .sheet(item: $startSheetPresentation, onDismiss: presentStartedWorkoutIfNeeded) { _ in
            HomeStartWorkoutSheet(content: content, activeWorkoutEngine: activeWorkoutEngine,
                                  onWorkoutStarted: handOffStartedWorkout)
        }
        .sheet(item: $quickStartSelection, onDismiss: presentStartedWorkoutIfNeeded) { selection in
            HomeQuickStartReviewSheet(
                session: content.completedSessions.first { $0.id == selection.id },
                history: content.completedSessions,
                activeWorkoutEngine: activeWorkoutEngine,
                onWorkoutStarted: handOffStartedWorkout
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { notification in
            let changes = ExerciseHistorySaveChanges(PreviousSetsCacheSaveChanges(notification: notification))
            if changes.affectsCompletedHistory(in: modelContext) { savedHistoryChangeCount += 1 }
        }
        .onChange(of: ringInput, initial: true) { previousInput, input in
            now = .now
            ring = HomeRingModel(workouts: input.workouts, now: now, calendar: input.calendar)
            if previousInput != input { replaySweep() }
        }
        .onAppear { now = .now; replaySweep() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, navigationState.selectedTab == .home { now = .now; replaySweep() }
        }
        .onChange(of: periodRaw) { _, _ in replaySweep() }
        .onChange(of: currentOwnerCoordinator.localDataOwnerTokenIdentifier) { _, _ in replaySweep() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in now = .now }
        .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in now = .now }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in now = .now }
        .onChange(of: navigationState.fullyPresentedActiveWorkoutID) { _, presentedSessionID in
            if presentedSessionID == sessionIDHiddenDuringLaunchHandoff {
                sessionIDHiddenDuringLaunchHandoff = nil
            }
        }
        .onChange(of: activeSession?.id) { _, activeSessionID in
            guard let sessionIDHiddenDuringLaunchHandoff else { return }
            if activeSessionID != sessionIDHiddenDuringLaunchHandoff {
                self.sessionIDHiddenDuringLaunchHandoff = nil
            }
        }
    }

    private var period: HomeRingPeriod { HomeRingPeriod(rawValue: periodRaw) ?? .month }
    private var effectivePeriod: HomeRingPeriod { ring.showsPeriodToggle ? period : .month }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(now.formatted(.dateTime.weekday(.wide)))
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(AppTheme.textPrimary)
                .accessibilityIdentifier("HomeTitle")
            Text(now.formatted(.dateTime.month(.wide).day()))
                .font(.headline.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
            if WorkoutRecovery.hiddenSessions(in: activeSessions,
                owner: currentOwnerCoordinator.localDataOwnerTokenIdentifier).isEmpty {
                SignedOutReminderBanner(bottomSpacing: 0)
                    .padding(.top, 12)
            }
        }
    }

    private func ringSection(diameter: CGFloat, content: HomeContent) -> some View {
        VStack(spacing: 12) {
            HomeYearRingView(model: ring, period: effectivePeriod,
                             diameter: diameter,
                             replayID: replayID,
                             exerciseCount: { id in
                                 content.completedSessions.first { $0.id == id }?.sortedLoggedExercises.count
                             },
                             open: { ids in openRingWorkouts(ids, content: content) },
                             holdsSelection: ringWorkoutChoice != nil)
            Picker("History period", selection: $periodRaw) {
                ForEach(HomeRingPeriod.allCases, id: \.rawValue) { period in
                    Text(period.title).tag(period.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 164)
            .accessibilityLabel("Ring history period")
            .accessibilityIdentifier("HomeRingPeriodPicker")
            .opacity(ring.showsPeriodToggle ? 1 : 0)
            .disabled(!ring.showsPeriodToggle)
            .accessibilityHidden(!ring.showsPeriodToggle)
        }
        .frame(maxWidth: .infinity)
    }

    private func openRingWorkouts(_ ids: [UUID], content: HomeContent) -> Bool {
        let sessions = ids.compactMap { id in content.completedSessions.first { $0.id == id } }
        guard sessions.count > 1 else {
            openedWorkoutID = sessions.first?.id
            return false
        }
        let sameDay = sessions.allSatisfy { Calendar.current.isDate($0.startedAt, inSameDayAs: sessions[0].startedAt) }
        ringWorkoutChoice = HomeRingWorkoutChoice(options: sessions.map { session in
            let when = sameDay ? session.startedAt.formatted(date: .omitted, time: .shortened)
                : session.startedAt.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            return HomeRingWorkoutChoice.Option(id: session.id, label: "\(session.title) · \(when)")
        })
        return true
    }

    private func replaySweep() {
        replayID += 1
    }

    private static func foldMidX(in geometry: GeometryProxy) -> CGFloat? {
        // The fold API ships in newer SDKs (it is in the iOS 27.2 SDK's SwiftUI, 8.1.13);
        // builds with older Xcode versions, such as CI's, use the window midpoint.
        #if canImport(SwiftUICore, _version: 8.1.13)
        guard #available(iOS 27.1, *) else { return nil }
        let regions = geometry.reservedRegions(kind: .division, options: .includeInactive)
        return HomeLayout.foldMidX(divisionFrames: regions.map(\.frame), width: geometry.size.width)
        #else
        return nil
        #endif
    }

    private func ringWorkouts(content: HomeContent, now: Date) -> [RingWorkout] {
        #if DEBUG
        if fixture != .live { return fixture.workouts(now: now, calendar: .current) }
        #endif
        return RingWorkout.ringWorkouts(from: content.completedSessions, now: now)
    }

    private func actions(content: HomeContent, primaryPresentation: HomePrimaryWorkoutPresentation, hasHistory: Bool,
                         bleedsPills: Bool) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if hasHistory, !primaryPresentation.isActive {
                let quickStartWorkouts = content.quickStartWorkouts
                if !quickStartWorkouts.isEmpty { livePills(quickStartWorkouts, bleeds: bleedsPills) }
            }
            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                let presentation = HomePrimaryWorkoutPresentation(
                    activeSession: activeSession,
                    sessionIDHiddenDuringLaunchHandoff: sessionIDHiddenDuringLaunchHandoff,
                    now: timeline.date
                )
                HomePrimaryWorkoutButton(presentation: presentation, action: primaryWorkoutAction)
            }
        }
    }

    private func livePills(_ quickStartWorkouts: [HomeQuickStartWorkout], bleeds: Bool) -> some View {
        HomeStartFromPills(pills: quickStartWorkouts.map { ($0.name, $0.lastDoneText(now: now)) },
                           bleedsToScreenEdges: bleeds) { index in
            quickStartSelection = HomeQuickStartSelection(id: quickStartWorkouts[index].id)
        }
    }

    private func primaryWorkoutAction() {
        if activeSession != nil {
            navigationState.presentActiveWorkout()
        } else {
            startSheetPresentation = HomeStartSheetPresentation()
        }
    }

    private func handOffStartedWorkout(_ session: WorkoutSession) {
        sessionIDHiddenDuringLaunchHandoff = session.id
        presentsWorkoutAfterStart = true
    }

    private func presentStartedWorkoutIfNeeded() {
        guard presentsWorkoutAfterStart else { return }
        presentsWorkoutAfterStart = false
        navigationState.selectedTab = .home
        navigationState.presentActiveWorkout()
    }
}

/// Without this, every redraw of the shell redraws Home, which reads every workout. It compares all
/// that the shell passes in, so compare any property added to that. The rest is Home's own state,
/// query and environment, whose changes still redraw it, as do changes inside these three objects.
/// A workout that ends, or changes account, is no longer the shell's `activeSession`.
extension HomeView: @MainActor Equatable {
    static func == (lhs: HomeView, rhs: HomeView) -> Bool {
        lhs.navigationState === rhs.navigationState
            && lhs.activeWorkoutEngine === rhs.activeWorkoutEngine
            && lhs.activeSession === rhs.activeSession
    }
}

struct HomeLayout {
    static let columnSpacing: CGFloat = 48
    static let actionsMaxWidth: CGFloat = 420
    static let horizontalPadding: CGFloat = 24
    static let minimumWideWidth: CGFloat = 600
    static let wideVerticalChrome: CGFloat = 200
    static let maxRingDiameter: CGFloat = 350
    static let ringWidthFraction: CGFloat = 0.8

    let isWide: Bool
    let ringDiameter: CGFloat
    let leadingColumnWidth: CGFloat

    init(size: CGSize, safeAreaInsets: EdgeInsets = EdgeInsets(), foldMidX: CGFloat? = nil) {
        isWide = size.width > size.height && size.width >= Self.minimumWideWidth
        if isWide {
            let fold = foldMidX
                ?? (size.width + safeAreaInsets.leading + safeAreaInsets.trailing) / 2 - safeAreaInsets.leading
            let contentWidth = size.width - Self.horizontalPadding * 2
            leadingColumnWidth = min(max(0, fold - Self.horizontalPadding - Self.columnSpacing / 2),
                                     contentWidth - Self.columnSpacing)
            ringDiameter = max(0, min(leadingColumnWidth * Self.ringWidthFraction,
                                      size.height - Self.wideVerticalChrome, Self.maxRingDiameter))
        } else {
            leadingColumnWidth = size.width
            ringDiameter = min(size.width * Self.ringWidthFraction, Self.maxRingDiameter)
        }
    }

    static func foldMidX(divisionFrames: [CGRect], width: CGFloat) -> CGFloat? {
        divisionFrames.first { frame in
            frame.height > frame.width && frame.midX > 0 && frame.midX < width
        }?.midX
    }
}

private struct HomeStartSheetPresentation: Identifiable {
    let id = UUID()
}

private struct HomeRingWorkoutChoice {
    struct Option: Identifiable {
        let id: UUID
        let label: String
    }

    let options: [Option]
}

private struct HomeQuickStartSelection: Identifiable {
    let id: UUID
}

private struct HomePrimaryWorkoutButton: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title3) private var scaledMinHeight: CGFloat = 60

    let presentation: HomePrimaryWorkoutPresentation
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if !dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: presentation.isActive ? "figure.strengthtraining.traditional" : "plus")
                        .font(.title3.weight(.bold))
                        .accessibilityHidden(true)
                }

                VStack(spacing: 2) {
                    Text(presentation.title)
                        .font(.title3.weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)

                    if let detail = presentation.detail {
                        Text(detail)
                            .font(.subheadline.weight(.semibold))
                            .opacity(0.85)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .multilineTextAlignment(.center)
            }
            .foregroundStyle(AppTheme.onBrandAccent)
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: min(scaledMinHeight, 120))
            .background(AppTheme.brandAccentGradient, in: Capsule())
            .contentShape(Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(presentation.title)
            .accessibilityValue(presentation.detail ?? "")
            .accessibilityIdentifier(presentation.accessibilityIdentifier)
        }
        .buttonStyle(.plain)
    }
}

private struct HomeStartFromPills: View {
    let pills: [(name: String, lastDone: String)]
    let bleedsToScreenEdges: Bool
    let select: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Start from")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(pills.enumerated()), id: \.offset) { index, pill in
                        Button { select(index) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(pill.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.textPrimary)
                                Text(pill.lastDone)
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            .lineLimit(1)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(AppTheme.groupedSurface, in: Capsule())
                            .overlay { Capsule().strokeBorder(AppTheme.subtleBorder, lineWidth: 0.6) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(pill.name)
                        .accessibilityValue(pill.lastDone)
                        .accessibilityHint("Review and start this workout")
                        .accessibilityIdentifier("HomeQuickStartButton-\(index)")
                    }
                }
            }
            .contentMargins(.horizontal, bleedsToScreenEdges ? HomeLayout.horizontalPadding : 0, for: .scrollContent)
            .padding(.horizontal, bleedsToScreenEdges ? -HomeLayout.horizontalPadding : 0)
        }
    }
}


private struct HomeRingInput: Equatable {
    let workouts: [RingWorkout]
    let day: Date
    let calendar: Calendar
}
