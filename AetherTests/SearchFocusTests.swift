import AppKit
import SwiftUI
import Testing
@testable import Aether

/// Hosts the real search screen in a window, toolbar included, to see where the keyboard actually goes.
@MainActor
@Suite(.serialized) struct SearchFocusTests {
    @Test func findPutsTheCursorInTheSearchField() async throws {
        try await expectCursorInSearchField { $0.requestSearchFocus() }
    }

    @Test func clearingTheSearchPutsTheCursorThereToo() async throws {
        try await expectCursorInSearchField { $0.resetSearch() }
    }

    private func expectCursorInSearchField(after action: (HarvesterStore) -> Void) async throws {
        let env = try TestEnvironment()
        let model = AppModel(preferences: env.preferences, paths: env.paths)
        let screen = HarvesterSearchView()
            .environment(model).environment(model.preferences).environment(model.harvester)
            .environment(model.cosmos).environment(model.player)
        let controller = NSHostingController(rootView: screen)
        controller.sceneBridgingOptions = [.toolbars]
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1100, height: 600))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(500))
        window.makeFirstResponder(nil)   // the keyboard is somewhere else, as after clicking a result

        action(model.harvester)
        try await Task.sleep(for: .milliseconds(500))

        let editor = window.firstResponder as? NSTextView
        #expect((editor?.delegate as? NSTextField)?.placeholderString == "Search Tidal")
    }
}
