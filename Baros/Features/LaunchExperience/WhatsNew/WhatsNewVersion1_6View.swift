import SwiftUI

struct WhatsNewVersion1_6View: View {
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            LaunchExperiencePage(
                systemImage: "figure.strengthtraining.traditional",
                title: "What's new in Baros 1.6",
                titleIdentifier: "LaunchExperienceTitle"
            ) {
                VStack(alignment: .leading, spacing: 20) {
                    LaunchExperienceFeatureRow(
                        systemImage: "heart.text.square",
                        title: "Save workouts to Apple Health",
                        detail: "Turn this on in Settings to see finished workouts in Health and Fitness."
                    )
                    LaunchExperienceFeatureRow(
                        systemImage: "applewatch",
                        title: "Baros on Apple Watch",
                        detail: "Start on iPhone and see your rest countdown, heart rate, and workout time on your wrist."
                    )
                    LaunchExperienceFeatureRow(
                        systemImage: "timer",
                        title: "Timed exercises",
                        detail: "Log planks, hangs, and carries in minutes and seconds."
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } actions: {
                Button(action: onDismiss) {
                    Text("Continue")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .tint(AppTheme.brandAccentFill)
                .accessibilityIdentifier("LaunchExperiencePrimaryButton")
            }
        }
    }
}
