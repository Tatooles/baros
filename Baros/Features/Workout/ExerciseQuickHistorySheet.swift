import BarosCore
import SwiftData
import SwiftUI

struct ExerciseQuickHistorySheet: View {
    let loggedExercise: LoggedExercise
    let openFullHistory: (ExerciseHistoryRoute) -> Void
    @State private var historyState = ExerciseQuickHistoryState()
    @State private var selectedWorkoutID: UUID?
    @AccessibilityFocusState private var focusedWorkoutID: UUID?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(CurrentOwnerCoordinator.self) private var currentOwnerCoordinator
    @Query(sort: \UserSettings.createdAt) private var settingsRecords: [UserSettings]

    private var weightUnit: MeasurementUnit {
        UserSettings.visibleSettingsRecords(
            from: settingsRecords,
            ownerTokenIdentifier: currentOwnerCoordinator.localDataOwnerTokenIdentifier
        ).first?.weightUnit ?? .pounds
    }

    private var route: ExerciseHistoryRoute {
        ExerciseHistoryRoute(loggedExercise: loggedExercise)
    }

    var body: some View {
        let historyRoute = route
        let history = historyState.history(
            for: historyRoute,
            ownerTokenIdentifier: currentOwnerCoordinator.localDataOwnerTokenIdentifier,
            in: modelContext
        )
        let summary = history?.summary
        let recentGroups = Array((history?.performances.groups ?? []).prefix(3))
        let records = history?.performances.records

        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    ExerciseHistoryHeading(
                        name: loggedExercise.exerciseSnapshotName,
                        metadata: loggedExercise.metadataDisplayText,
                        performanceSummary: summary?.exerciseHistoryHeadingLabel,
                        isCompact: true
                    )
                    .accessibilityIdentifier("QuickExerciseHistoryHeading")

                    if recentGroups.isEmpty {
                        EmptyStateView(
                            title: "No History Yet",
                            message: "Completed workouts for this exercise will appear here."
                        )
                    } else {
                        Text(HistorySetTable.valueCaption(
                            for: recentGroups.flatMap { $0.setEntries.map(\.set) }, unit: weightUnit
                        ))
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(AppTheme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.horizontal, 4)
                            .padding(.bottom, -6)
                            .accessibilityHidden(true)

                        SurfaceCard(padding: 0) {
                            VStack(spacing: 0) {
                                ForEach(Array(recentGroups.enumerated()), id: \.element.id) { index, group in
                                    ExerciseHistoryPerformanceRow(
                                        group: group,
                                        headingIdentity: ExerciseHistoryDisplayIdentity(
                                            loggedExercise: loggedExercise
                                        ),
                                        weightUnit: weightUnit,
                                        records: records,
                                        showsDivider: index < recentGroups.count - 1,
                                        accessibilityFocus: $focusedWorkoutID,
                                        openWorkout: { selectedWorkoutID = group.session.id }
                                    )
                                }
                            }
                        }

                        if let summary, summary.performanceCount > recentGroups.count {
                            HStack(spacing: 6) {
                                Text("Showing \(recentGroups.count) of \(summary.performanceCount) workouts")
                                    .foregroundStyle(AppTheme.textSecondary)
                                    .accessibilityIdentifier("QuickHistoryLimitFooter")

                                Text("·")
                                    .foregroundStyle(AppTheme.textTertiary)

                                Button("View all") {
                                    showFullHistory(historyRoute)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(AppTheme.brandAccentForeground)
                                .accessibilityIdentifier("QuickHistoryViewAllButton")
                            }
                            .font(.footnote.weight(.medium))
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
                .padding(.horizontal, AppTheme.shellPadding)
                .padding(.vertical, 16)
            }
            .background(AppTheme.canvasBackground.ignoresSafeArea())
            .navigationDestination(item: $selectedWorkoutID) { sessionID in
                WorkoutHistoryDestinationView(sessionID: sessionID)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }

                if summary != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Full History") {
                            showFullHistory(historyRoute)
                        }
                        .accessibilityIdentifier("FullExerciseHistoryButton")
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { notification in
            historyState.recordSave(notification, in: modelContext)
        }
    }

    private func showFullHistory(_ historyRoute: ExerciseHistoryRoute) {
        dismiss()
        openFullHistory(historyRoute)
    }
}

/// Keeps the sheet's history between renders, and drops it when a save changes completed history.
@MainActor
@Observable
final class ExerciseQuickHistoryState {
    typealias History = (summary: ExerciseHistorySummary, performances: ExerciseHistoryPerformances)
    typealias FetchHistory = (ExerciseHistoryRoute, String?, ModelContext) throws -> History?

    private struct Key: Equatable {
        let route: ExerciseHistoryRoute
        let ownerTokenIdentifier: String?
        let savedHistoryChangeCount: Int
    }

    @ObservationIgnored private let fetchHistory: FetchHistory
    @ObservationIgnored private var loaded: (key: Key, history: History?)?
    private var savedHistoryChangeCount = 0

    init(fetchHistory: @escaping FetchHistory = ExerciseHistoryPerformances.fetch(for:ownerTokenIdentifier:in:)) {
        self.fetchHistory = fetchHistory
    }

    func history(
        for route: ExerciseHistoryRoute,
        ownerTokenIdentifier: String?,
        in context: ModelContext
    ) -> History? {
        let key = Key(
            route: route,
            ownerTokenIdentifier: ownerTokenIdentifier,
            savedHistoryChangeCount: savedHistoryChangeCount
        )
        if let loaded, loaded.key == key {
            return loaded.history
        }
        do {
            let history = try fetchHistory(route, ownerTokenIdentifier, context)
            loaded = (key, history)
            return history
        } catch {
            return nil
        }
    }

    func recordSave(_ notification: Notification, in context: ModelContext) {
        if let savedContext = notification.object as? ModelContext,
           savedContext.container !== context.container {
            return
        }
        let changes = ExerciseHistorySaveChanges(PreviousSetsCacheSaveChanges(notification: notification))
        guard changes.affectsCompletedHistory(in: context, includingInserts: true) else { return }
        savedHistoryChangeCount &+= 1
    }
}
