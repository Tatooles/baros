import SwiftUI

/// Shown above the tab bar, in the slot the active workout uses while one is running.
struct AppUpdateBar: View {
    @Environment(\.openURL) private var openURL
    let offer: AppUpdateOffer
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle")
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppTheme.brandAccentForeground)
                .accessibilityHidden(true)

            Text("Update available")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityLabel("Update available, Baros \(offer.version)")

            Spacer(minLength: 4)

            Button {
                openURL(offer.url)
            } label: {
                Text("Update")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.onBrandAccent)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 34)
                    .background(AppTheme.brandAccentFill, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityHint("Opens the App Store")
            .accessibilityShowsLargeContentViewer()
            .accessibilityIdentifier("AppUpdateButton")

            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(AppTheme.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
            .accessibilityShowsLargeContentViewer {
                Label("Dismiss", systemImage: "xmark")
            }
            .accessibilityIdentifier("AppUpdateDismissButton")
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .frame(maxWidth: .infinity)
        // The system fixes this slot's height, so larger text would be cut off.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}
