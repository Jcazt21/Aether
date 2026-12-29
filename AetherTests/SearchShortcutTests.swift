import Testing
@testable import Aether

@MainActor
@Suite struct SearchShortcutTests {
    @Test func findRegistersAFocusRequest() throws {
        let env = try TestEnvironment()
        let store = HarvesterStore(preferences: env.preferences, paths: env.paths)
        let before = store.focusRequests

        store.requestSearchFocus()

        #expect(store.focusRequests == before + 1)
    }
}
