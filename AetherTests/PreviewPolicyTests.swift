import Testing
@testable import Aether

@MainActor
@Suite struct PreviewPolicyTests {
    @Test func singleSelectionWithTableFocusPlays() {
        #expect(PreviewPolicy.decide(selection: [42], tableFocused: true) == .play(42))
    }

    @Test func emptySelectionDoesNothing() {
        #expect(PreviewPolicy.decide(selection: [], tableFocused: true) == .none)
    }

    @Test func multipleSelectionDoesNothing() {
        #expect(PreviewPolicy.decide(selection: [1, 2], tableFocused: true) == .none)
    }

    @Test func searchFieldFocusDoesNothing() {
        #expect(PreviewPolicy.decide(selection: [42], tableFocused: false) == .none)
    }
}
