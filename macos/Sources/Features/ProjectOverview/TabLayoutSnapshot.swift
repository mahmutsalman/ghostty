import Foundation

/// Custom fork: which WINDOW every tab lived in, so "Bring My Last Tabs" rebuilds two windows as
/// two windows.
///
/// ## Why this exists
///
/// `ClaudeTabSnapshot` knew which conversations were open but not where. Its restore put every one
/// of them into the window in front, so a morning after three windows of tabs became one window of
/// twenty. And it only knew tabs running `claude`: his second window of coloured `~` tabs did not
/// come back at all.
///
/// ## What is kept (every terminal tab, `claude` or not)
///
/// Its window, its place in that window, its folder, its title and the colour HE gave it.
///
/// ## Window identity
///
/// A window has no id that survives a restart, so a window is named by the `tabKey` of its FIRST
/// tab at the moment it was recorded. `tabKey` does survive a restart, which is the point. When that
/// tab moves or closes the name changes, and `update` carries the remembered-but-not-open tabs of
/// the old name over to the new one, so they still come back into the window they belong to.
struct TabLayoutModel: Codable, Equatable {
    struct Tab: Codable, Equatable {
        var tabKey: String
        /// The `tabKey` of the first tab of its window when recorded. See "Window identity".
        var windowID: String
        /// `NSStringFromRect` of the window's frame, so a rebuilt window opens where it was.
        var windowFrame: String?
        /// Window by window, tab by tab.
        var order: Int
        var cwd: String?
        var title: String?
        /// `TerminalTabColor.rawValue` of the colour he gave the tab; `nil` = none.
        var color: Int?
        var lastSeenOpen: Date
        /// The launch it was last seen open in (`ClaudeTabSnapshotModel.launch`). `nil` = unknown.
        var launch: Int? = nil
    }

    /// A window from last week he never brought back stops being offered.
    static let maxAge: TimeInterval = 7 * 24 * 3600

    var tabs: [Tab] = []

    /// Fold in what is open now.
    ///
    /// - `live`: every open tab, in order, as just read from the windows.
    /// - `seenThisLaunch`: tab keys this process has itself seen open. Only those can be judged
    ///   "closed" — right after a power cut nothing is open yet, and that must not read as "he
    ///   closed every tab".
    /// - `launch`: this launch's number. A tab last open two or more launches ago is not one of his
    ///   last tabs any more: he already had a whole launch to bring it back.
    mutating func update(live: [Tab], seenThisLaunch: Set<String>, launch: Int? = nil, now: Date) {
        let liveByKey = Dictionary(live.map { ($0.tabKey, $0) }, uniquingKeysWith: { a, _ in a })

        // Old window name → the name that window has now, learned from its tabs that are open.
        var renamed: [String: String] = [:]
        for old in tabs {
            guard let current = liveByKey[old.tabKey], renamed[old.windowID] == nil else { continue }
            renamed[old.windowID] = current.windowID
        }

        var result = live
        if let launch { for index in result.indices { result[index].launch = launch } }
        for var tab in tabs where liveByKey[tab.tabKey] == nil {
            if seenThisLaunch.contains(tab.tabKey) { continue }          // closed by him, this launch
            if now.timeIntervalSince(tab.lastSeenOpen) > Self.maxAge { continue }
            if let current = launch, (tab.launch ?? 0) < current - 1 { continue }
            if let name = renamed[tab.windowID] { tab.windowID = name }
            tab.order += live.count                                      // after the open ones
            result.append(tab)
        }

        result.sort { $0.order < $1.order }
        for index in result.indices { result[index].order = index }     // stable between refreshes
        tabs = result
    }

    /// He asked for these back: they belong to this launch from now on, even if the app dies before they are all open.
    mutating func markRestored(_ keys: Set<String>, launch: Int) {
        for index in tabs.indices where keys.contains(tabs[index].tabKey) { tabs[index].launch = launch }
    }

    /// Tabs that a restore just opened again under a new key: never offer them twice.
    mutating func forget(_ keys: Set<String>) {
        tabs.removeAll { keys.contains($0.tabKey) }
    }
}

/// What one click of "Bring My Last Tabs" will open, window by window. Pure, so it is tested
/// without a single window on screen.
enum TabRestorePlan {
    struct Item: Equatable {
        var tabKey: String
        /// `nil` = a plain shell tab: open the folder, resume nothing.
        var sessionID: String?
        var cwd: String?
        var title: String?
        var color: Int?
    }

    struct Window: Equatable {
        /// `""` = the conversation was saved by a build that did not record windows: it goes where
        /// it always went, the window in front.
        var windowID: String
        var frame: String?
        var items: [Item]
    }

    /// - `claude`: conversations to bring back (already filtered: none of them is running).
    /// - `layout`: every remembered tab.
    /// - `openTabKeys`: tabs that exist right now. A shell tab that is open needs nothing; a
    ///   conversation whose tab is open still needs its `claude` back.
    static func make(
        claude: [ClaudeTabSnapshotModel.Tab],
        layout: [TabLayoutModel.Tab],
        openTabKeys: Set<String>
    ) -> [Window] {
        let layoutByKey = Dictionary(layout.map { ($0.tabKey, $0) }, uniquingKeysWith: { a, _ in a })

        struct Entry { var windowID: String; var frame: String?; var order: Int; var item: Item }
        var entries: [Entry] = []
        var covered = Set<String>()
        var planned = Set<String>()

        for tab in claude {
            let placed = layoutByKey[tab.tabKey]
            covered.insert(tab.tabKey)
            // 🔴 One conversation, one tab. Two tabs had the same one open (2026-12-19) and both came back with it: two
            // `claude` writing into one transcript.
            guard planned.insert(tab.sessionID).inserted else { continue }
            // A tab he CLOSED comes back into the window in front, never as a window of its own:
            // closing a whole window is a decision, not something a power cut did (2026-12-16).
            let closed = tab.closedAt != nil
            entries.append(Entry(
                windowID: closed ? "" : (placed?.windowID ?? tab.windowID ?? ""),
                frame: placed?.windowFrame ?? tab.windowFrame,
                // A closed coloured tab is no longer in the layout: after everything that is.
                order: placed?.order ?? (layout.count + tab.order),
                item: Item(tabKey: tab.tabKey, sessionID: tab.sessionID,
                           cwd: tab.cwd, title: tab.title, color: placed?.color)))
        }

        for tab in layout where !openTabKeys.contains(tab.tabKey) && !covered.contains(tab.tabKey) {
            entries.append(Entry(
                windowID: tab.windowID, frame: tab.windowFrame, order: tab.order,
                item: Item(tabKey: tab.tabKey, sessionID: nil,
                           cwd: tab.cwd, title: tab.title, color: tab.color)))
        }

        // Windows in the order their first tab appears; tabs in their old order inside each.
        var windows: [Window] = []
        for entry in entries.sorted(by: { $0.order < $1.order }) {
            if let index = windows.firstIndex(where: { $0.windowID == entry.windowID }) {
                windows[index].items.append(entry.item)
                if windows[index].frame == nil { windows[index].frame = entry.frame }
            } else {
                windows.append(Window(windowID: entry.windowID, frame: entry.frame, items: [entry.item]))
            }
        }
        return windows
    }
}
