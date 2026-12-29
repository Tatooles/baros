public struct WorkoutNumberInputText {
    public init() {}

    private(set) var draftText: String?

    public mutating func updateDraft(_ value: String, isFocused: Bool = true) {
        guard !(value.isEmpty && !isFocused) else { return }
        draftText = value
    }

    public mutating func endEditing() {
        draftText = nil
    }

    public func displayText(fallback: @autoclosure () -> String) -> String {
        draftText ?? fallback()
    }

    public func displayText(for value: Double?) -> String {
        displayText(fallback: value.map(WorkoutFormatters.number) ?? "")
    }
}
