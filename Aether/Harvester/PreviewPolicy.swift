/// Decides whether a selection change in the results table should start a preview.
enum PreviewPolicy {
    enum Decision: Equatable { case none, play(Int) }

    /// Auto-preview only a single row, and only while the table (not the search field) has focus.
    static func decide(selection: Set<Int>, tableFocused: Bool) -> Decision {
        guard tableFocused, selection.count == 1, let id = selection.first else { return .none }
        return .play(id)
    }
}
