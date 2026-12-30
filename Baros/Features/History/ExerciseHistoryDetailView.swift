import BarosCore
import SwiftData
import SwiftUI

struct ExerciseHistoryDetailView: View {
    let summary: ExerciseHistorySummary
    let performances: ExerciseHistoryPerformances
    @State private var workoutSelection: WorkoutHistorySelection?
    @State private var highlight = ExerciseHistoryHighlight()
    @AccessibilityFocusState private var focusedWorkoutID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(CurrentOwnerCoordinator.self) private var currentOwnerCoordinator
    @Query(sort: \UserSettings.createdAt) private var settingsRecords: [UserSettings]

    private var weightUnit: MeasurementUnit {
        UserSettings.visibleSettingsRecords(
            from: settingsRecords,
            ownerTokenIdentifier: currentOwnerCoordinator.localDataOwnerTokenIdentifier
        ).first?.weightUnit ?? .pounds
    }

    var body: some View {
        let groups = performances.groups
        let records = performances.records
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    ExerciseHistoryHeading(
                        name: summary.name,
                        metadata: summary.metadataDisplayText,
                        performanceSummary: summary.exerciseHistoryHeadingLabel,
                        isCompact: false
                    )
                    .accessibilityIdentifier("ExerciseHistoryHeading")

                    if let records {
                        ExerciseHistoryRecordsCard(
                            records: records,
                            weightUnit: weightUnit,
                            showSource: { record in reveal(record.workoutID, with: proxy) }
                        )
                    }

                    workouts(groups, records: records)
                }
                .padding(AppTheme.shellPadding)
                .readableContentWidth()
            }
            .onScrollPhaseChange { _, phase in finishJump(phase, with: proxy) }
        }
        .background(AppTheme.canvasBackground.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $workoutSelection) { selection in
            WorkoutHistoryDestinationView(sessionID: selection.id, linksExercises: true)
        }
    }

    private func workouts(_ groups: [ExerciseHistorySessionGroup], records: ExerciseHistoryRecords?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            let headerLayout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            headerLayout {
                Text("Workouts")
                    .font(.title3.bold())
                    .foregroundStyle(AppTheme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }
                Text(HistorySetTable.valueCaption(for: groups.flatMap { $0.setEntries.map(\.set) }, unit: weightUnit))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(AppTheme.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 4)

            SurfaceCard(padding: 0) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                        ExerciseHistoryPerformanceRow(
                            group: group,
                            headingIdentity: ExerciseHistoryDisplayIdentity(
                                name: summary.name,
                                metadataDisplayText: summary.metadataDisplayText
                            ),
                            weightUnit: weightUnit,
                            records: records,
                            highlight: highlight,
                            showsDivider: index < groups.count - 1,
                            accessibilityFocus: $focusedWorkoutID,
                            openWorkout: {
                                workoutSelection = WorkoutHistorySelection(id: group.session.id)
                            }
                        )
                    }
                }
            }
        }
    }

    private func reveal(_ workoutID: UUID, with proxy: ScrollViewProxy) {
        if highlight.workoutID != workoutID { highlight.isRowInView = false }
        highlight.isJumping = true
        scroll(to: workoutID, with: proxy)
        withAnimation(.easeOut(duration: 0.2)) {
            highlight.workoutID = workoutID
        }
        focusedWorkoutID = workoutID
        if reduceMotion {
            // A scroll without animation reports no phases, so check once it has been laid out.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(100))
                finishJump(.idle, with: proxy)
            }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            guard highlight.workoutID == workoutID else { return }
            withAnimation(.easeOut(duration: 0.6)) {
                highlight.workoutID = nil
            }
        }
    }

    private func scroll(to workoutID: UUID, with proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.45)) {
            proxy.scrollTo(workoutID, anchor: .center)
        }
    }

    /// The lazy list estimates the height of rows it hasn't laid out, so a long jump can stop short and leave
    /// the workout behind the tab bar. Its row is laid out by then, so a second scroll reaches it.
    private func finishJump(_ phase: ScrollPhase, with proxy: ScrollViewProxy) {
        guard phase != .animating, highlight.isJumping else { return }
        highlight.isJumping = false
        guard phase == .idle, !highlight.isRowInView, let workoutID = highlight.workoutID else { return }
        scroll(to: workoutID, with: proxy)
    }
}

private struct WorkoutHistorySelection: Identifiable, Hashable {
    let id: UUID
}
