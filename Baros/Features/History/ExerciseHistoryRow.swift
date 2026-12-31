import BarosCore
import SwiftUI

struct ExerciseHistoryRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let summary: ExerciseHistorySummary
    let showsDivider: Bool

    var body: some View {
        HistoryOverviewRow(showsDivider: showsDivider) {
            if !dynamicTypeSize.isAccessibilitySize {
                ExerciseEquipmentIconTile(equipmentRaw: summary.equipmentRaw)
            }
        } content: {
            VStack(alignment: .leading, spacing: 4) {
                Text(summary.name)
                    .font(.headline)
                    .foregroundStyle(AppTheme.textPrimary)
                if let metadataDisplayText = summary.metadataDisplayText {
                    Text(metadataDisplayText)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.textSecondary)
                }
                Text(summary.exerciseHistoryHeadingLabel)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
