public enum WorkoutSessionStatus: String, CaseIterable, Codable, Identifiable, Sendable {
    case active
    case completed
    case discarded

    public var id: String { rawValue }
}
