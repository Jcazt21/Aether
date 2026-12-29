import Foundation
@testable import Aether

/// Everything a store under test reads or writes lives in one throwaway folder: never the real library or Application Support.
@MainActor
struct TestEnvironment {
    let root: URL
    let paths: AppPaths
    let preferences: Preferences
    let defaults: UserDefaults

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "aether-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        paths = AppPaths(support: root.appending(path: "support", directoryHint: .isDirectory))
        defaults = UserDefaults(suiteName: "aether-tests-\(UUID().uuidString)")!
        preferences = Preferences(defaults: defaults)
        preferences.masterFolder = root.appending(path: "Master", directoryHint: .isDirectory)
        preferences.hifiBaseURL = URL(string: "http://127.0.0.1:9")!   // closed port: no real downloads
        preferences.rekordboxXMLURL = root.appending(path: "rekordbox.xml")
    }
}
