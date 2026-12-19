import AppKit
import OSLog

/// Custom fork: remembers which tabs were used, for the two lines and their card. See `TabRecency`.
///
/// Keyed like names and stars: by the Claude conversation when one runs in the tab, else by the tab itself, so
/// "Recent" and "Most used" are still right after a restart. On disk within a few seconds (`DurableFile`).
@MainActor
final class TabUseStore {
    static let shared = TabUseStore()
    static let url = KinesinFiles.file("tab-use.json")

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "TabUseStore")

    /// Stars of plain tabs. A tab running `claude` is starred in `ClaudeFavorites`, the list ⌘⇧L opens.
    private struct File: Codable { var uses: [String: TabUse]; var plainStars: [String: Date]? }

    private(set) var visits = TabVisits()
    private(set) var plainStars: [String: Date] = [:]
    private var saving: DispatchWorkItem?
    /// Which key each tab had, to notice `claude` starting in a plain tab.
    private var lastKey: [String: String] = [:]

    private init() {
        guard let (file, _) = DurableFile.read(Self.url, decode: { try JSONDecoder().decode(File.self, from: $0) }) else { return }
        visits = TabVisits(uses: file.uses)
        visits.prune(now: Date())
        plainStars = file.plainStars ?? [:]
    }

    var uses: [String: TabUse] { visits.uses }

    static func key(of window: TerminalWindow) -> String {
        ClaudeSessionRegistry.shared.runningEntry(in: window)?.sessionID ?? ClaudeTabSnapshot.tabKey(of: window)
    }

    /// The key, after moving a plain tab's history (and star) to the conversation that now runs in it.
    func currentKey(of window: TerminalWindow) -> String {
        let key = Self.key(of: window), tab = ClaudeTabSnapshot.tabKey(of: window)
        if let old = lastKey[tab], old != key, old == tab {
            visits.rename(old, to: key)
            if plainStars.removeValue(forKey: old) != nil, !ClaudeFavorites.shared.contains(key) {
                ClaudeFavorites.shared.toggle(key)
            }
            saveSoon()
        }
        lastKey[tab] = key
        return key
    }

    /// This tab is in front now, however it got there.
    func arrived(_ window: TerminalWindow, chosen: Bool) {
        visits.arrive(currentKey(of: window), now: Date(), chosen: chosen)
        saveSoon()
        DispatchQueue.main.asyncAfter(deadline: .now() + TabVisits.passing + 0.05) { [weak self] in
            guard let self, self.visits.settle(now: Date()) else { return }
            self.saveSoon()
            TabSidebar.setNeedsRefresh()
        }
    }

    // MARK: Stars

    func isStarred(_ key: String) -> Bool { ClaudeFavorites.shared.contains(key) || plainStars[key] != nil }

    func starredAt(_ key: String) -> Date? { ClaudeFavorites.shared.starred[key] ?? plainStars[key] }

    func toggleStar(_ key: String) {
        if UUID(uuidString: key) != nil {
            ClaudeFavorites.shared.toggle(key)
        } else {
            plainStars[key] = plainStars[key] == nil ? Date() : nil
            save()
        }
        TabSidebar.setNeedsRefresh()
    }

    // MARK: Disk

    private func saveSoon() {
        guard saving == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.save() }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    func save() {
        saving?.cancel()
        saving = nil
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try DurableFile.write(encoder.encode(File(uses: uses, plainStars: plainStars)), to: Self.url)
        } catch { Self.logger.error("could not save tab-use.json: \(error.localizedDescription, privacy: .public)") }
    }
}
