public struct WhatsNewRelease: Equatable, Sendable {
    public struct Highlight: Equatable, Sendable {
        public let systemImage: String
        public let title: String
        public let detail: String
    }

    public let version: String
    public let highlights: [Highlight]

    /// The newest release with highlights. Shown once after updating to exactly
    /// this version, and from Settings until a later release replaces it.
    public static let latest = Self(version: "1.6", highlights: [
        Highlight(
            systemImage: "heart.text.square",
            title: "Save workouts to Apple Health",
            detail: "Turn it on in Settings, and with your permission, workouts you finish show up in Health and Fitness."
        ),
        Highlight(
            systemImage: "applewatch",
            title: "Baros on Apple Watch",
            detail: "With Apple Health on, the Baros Watch app, and your Watch nearby, start a workout on your iPhone and see live heart rate and time on your wrist."
        ),
        Highlight(
            systemImage: "heart.fill",
            title: "Live heart rate",
            detail: "See your heart rate in the workout header from your Apple Watch, AirPods Pro 3, or a Bluetooth strap."
        ),
    ])
}
