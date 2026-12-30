public enum SetKind: String, CaseIterable, Codable, Identifiable {
    case working
    case warmup
    case drop
    case failure

    public var id: String { rawValue }
}
