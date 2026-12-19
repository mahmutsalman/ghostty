import Foundation

/// Custom fork: the one folder for everything this fork remembers (open tabs, names, stars, colours, notes, images).
///
/// 🔴 A test copy of the app MUST run with `KINESIN_DATA=<some folder>`. Without it, it autosaves ITS tabs over the list
/// "Bring My Last Tabs" depends on, within five seconds. A fixed path otherwise, not derived from the bundle id, so every
/// real build sees the same data.
enum KinesinFiles {
    static let folder: URL = folder(environment: ProcessInfo.processInfo.environment)

    static let isTest = ProcessInfo.processInfo.environment["KINESIN_DATA"]?.hasPrefix("/") == true

    static func folder(environment: [String: String]) -> URL {
        if let path = environment["KINESIN_DATA"], path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Ghostty")
    }

    static func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
}
