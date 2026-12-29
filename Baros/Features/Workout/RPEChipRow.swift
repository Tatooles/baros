import BarosCore
import SwiftData
import SwiftUI

struct RPEChipRow: View {
    static let values: [Double] = [6, 6.5, 7, 7.5, 8, 8.5, 9, 9.5, 10]
    let selected: Double?
    let onSelect: (Double?) -> Void
    @State private var acceptsTaps = false

    static func selection(afterTapping value: Double, current: Double?) -> Double? {
        current == value ? nil : value
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.values, id: \.self) { value in
                chip(value: value)
                    .accessibilityIdentifier("RPEChip-\(WorkoutFormatters.number(value))")
            }
        }
        // The numbers open where the RPE button was, and picking one completes
        // the set, so ignore the second tap of a double tap.
        .allowsHitTesting(acceptsTaps)
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            acceptsTaps = true
        }
    }

    private func chip(value: Double) -> some View {
        let isSelected = selected == value

        return Button {
            onSelect(Self.selection(afterTapping: value, current: selected))
        } label: {
            Text(WorkoutFormatters.number(value))
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(isSelected ? AppTheme.onBrandAccent : AppTheme.textPrimary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    isSelected ? AnyShapeStyle(AppTheme.brandAccentFill) : AnyShapeStyle(AppTheme.recessedSurface),
                    in: Capsule()
                )
                .padding(.horizontal, 3)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(isSelected ? "Clears the RPE" : "")
    }
}

@MainActor
enum RPEChipSelectionAction {
    static func apply(
        value: Double?,
        preparedValues: ActiveWorkoutSetInput.Values? = nil,
        to set: LoggedSet,
        engine: ActiveWorkoutEngine,
        context: ModelContext,
        now: Date = .now
    ) throws {
        try engine.applyActiveSetRPESelection(
            set,
            rpe: value,
            preparedValues: preparedValues ?? .init(set),
            context: context,
            now: now
        )
    }
}
