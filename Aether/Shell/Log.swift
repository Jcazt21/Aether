import OSLog

/// Where failures leave a trace. Paths and names are logged as private.
nonisolated enum Log {
    static let harvester = Logger(subsystem: "com.jazar.Aether", category: "harvester")
    static let cosmos = Logger(subsystem: "com.jazar.Aether", category: "cosmos")
    static let player = Logger(subsystem: "com.jazar.Aether", category: "player")
}
