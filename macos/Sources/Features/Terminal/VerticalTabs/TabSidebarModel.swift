import AppKit
import Combine

/// Custom fork: vertical tabs, like Chrome's or Arc's sidebar.
///
/// ## Why
///
/// Past 8–10 tabs the native tab bar squeezes every title to "Jobh…" and the tabs get hard to hit.
/// A list on the left gives every tab a full row.
///
/// ## How (and why not a tab model of our own)
///
/// Ghostty tabs ARE native `NSWindow` tab groups: window restoration, ⌘1–9, drag-to-reorder, the
/// colour store and Bring My Last Tabs all hang off that. So nothing about tabs changes. The native
/// bar's titlebar accessory is hidden and this list is drawn from `tabGroup.windows` instead. Turning
/// the sidebar off shows the native bar again.
///
/// Every tab is its own window with its own content view, so every tab has its own sidebar; they
/// all read the same group, so switching tabs does not make the list jump.
enum TabSidebar {
    static let enabledKey = "VerticalTabsEnabled"
    static let width: CGFloat = 230

    /// On by default: it is what he asked for.
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            setNeedsRefresh()
        }
    }

    static let refreshNotification = Notification.Name("com.ghostty.custom.tabSidebarRefresh")

    /// Something about the tabs changed (added, closed, reordered, retitled, recoloured, selected).
    static func setNeedsRefresh() {
        NotificationCenter.default.post(name: refreshNotification, object: nil)
    }
}

/// One row of the list. Pure data, so the grouping is tested without a window.
struct TabSidebarRow: Equatable, Identifiable {
    var id: ObjectIdentifier
    var title: String
    var color: TerminalTabColor
    /// "⌘3" for the first nine tabs, like the native bar.
    var shortcut: String?
    var isSelected: Bool
    /// Position in the native tab order.
    var index: Int
}

/// A colour group (or the uncoloured tabs, `color == .none`).
struct TabSidebarSection: Equatable, Identifiable {
    var color: TerminalTabColor
    var rows: [TabSidebarRow]
    var id: Int { color.rawValue }
}

enum TabSidebarGrouping {
    /// Coloured groups first, in the order their first tab appears; each group keeps the tab order.
    /// Uncoloured tabs last, as one plain list.
    static func sections(_ rows: [TabSidebarRow]) -> [TabSidebarSection] {
        var sections: [TabSidebarSection] = []
        for row in rows.sorted(by: { $0.index < $1.index }) where row.color != .none {
            if let i = sections.firstIndex(where: { $0.color == row.color }) {
                sections[i].rows.append(row)
            } else {
                sections.append(TabSidebarSection(color: row.color, rows: [row]))
            }
        }
        let plain = rows.filter { $0.color == .none }.sorted { $0.index < $1.index }
        if !plain.isEmpty { sections.append(TabSidebarSection(color: .none, rows: plain)) }
        return sections
    }
}

@MainActor
final class TabSidebarModel: ObservableObject {
    @Published private(set) var sections: [TabSidebarSection] = []
    @Published private(set) var restorable: Int = 0
    @Published private(set) var restorableTooltip: String = ""
    @Published var collapsed: Set<Int> = Set(UserDefaults.standard.array(forKey: "VerticalTabsCollapsed") as? [Int] ?? []) {
        didSet { UserDefaults.standard.set(Array(collapsed), forKey: "VerticalTabsCollapsed") }
    }

    weak var window: TerminalWindow?
    private var windowsByID: [ObjectIdentifier: TerminalWindow] = [:]
    private var observer: NSObjectProtocol?
    private var timer: Timer?

    init(window: TerminalWindow) {
        self.window = window
        observer = NotificationCenter.default.addObserver(
            forName: TabSidebar.refreshNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Next tick: the tab group is only consistent after AppKit finishes its own work.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refresh() } }
        }
        // Titles change with no event we can hook cheaply (a Claude spinner, a `cd`).
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshIfShown() }
        }
        refresh()
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        timer?.invalidate()
    }

    /// Only the tab he is looking at needs a live list.
    private func refreshIfShown() {
        guard let window, window.isVisible,
              window.tabGroup?.selectedWindow == nil || window.tabGroup?.selectedWindow === window
        else { return }
        refresh()
    }

    func refresh() {
        guard let window else { return }
        let group = (window.tabGroup?.windows ?? [window]).compactMap { $0 as? TerminalWindow }
        let selected = window.tabGroup?.selectedWindow ?? window
        windowsByID = Dictionary(group.map { (ObjectIdentifier($0), $0) }, uniquingKeysWith: { a, _ in a })

        let rows = group.enumerated().map { index, tab in
            TabSidebarRow(
                id: ObjectIdentifier(tab),
                title: Self.title(of: tab),
                color: tab.tabColor,
                shortcut: tab.keyEquivalent.flatMap { $0.isEmpty ? nil : $0 },
                isSelected: tab === selected,
                index: index)
        }
        let next = TabSidebarGrouping.sections(rows)
        if next != sections { sections = next }

        let count = ClaudeTabSnapshot.shared.restorableCount
        if count != restorable { restorable = count }
        let tooltip = count == 0 ? "" : ClaudeTabSnapshot.shared.restorableTitles.joined(separator: "\n")
        if tooltip != restorableTooltip { restorableTooltip = tooltip }

        syncNativeTabBar()
    }

    /// Hide the native bar while the sidebar is on; give it back when it is off.
    private func syncNativeTabBar() {
        guard let window, let group = window.tabGroup else { return }
        for case let tab as TerminalWindow in group.windows { tab.applyNativeTabBarVisibility() }
        // An earlier build hid the bar with `toggleTabBar`; give it back when the sidebar is off.
        guard group.selectedWindow == nil || group.selectedWindow === window else { return }
        if !TabSidebar.isEnabled, !group.isTabBarVisible, group.windows.count > 1 {
            window.toggleTabBar(nil)
        }
    }

    private static func title(of window: TerminalWindow) -> String {
        let controller = window.windowController as? BaseTerminalController
        let title = (controller?.titleOverride ?? window.title).trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "Terminal" : title
    }

    // MARK: - Actions

    func select(_ id: ObjectIdentifier) {
        guard let tab = windowsByID[id] else { return }
        tab.tabGroup?.selectedWindow = tab
        tab.makeKeyAndOrderFront(nil)
    }

    /// The normal close path, so "a process is still running" still asks first.
    func close(_ id: ObjectIdentifier) {
        guard let tab = windowsByID[id] else { return }
        (tab.windowController as? TerminalController)?.closeTab(nil)
    }

    func setColor(_ color: TerminalTabColor, of id: ObjectIdentifier) {
        guard let tab = windowsByID[id] else { return }
        tab.setUserTabColor(color)
        ClaudeSessionRegistry.shared.recordColor(for: tab)
        TabSidebar.setNeedsRefresh()
    }

    func moveToNewWindow(_ id: ObjectIdentifier) {
        guard let tab = windowsByID[id] else { return }
        tab.moveTabToNewWindow(nil)
        TabSidebar.setNeedsRefresh()
    }

    func newTab() {
        guard let window, let ghostty = (NSApp.delegate as? AppDelegate)?.ghostty else { return }
        let last = window.tabGroup?.windows.last ?? window
        _ = TerminalController.newTab(ghostty, from: last)
    }

    func bringLastTabs() {
        ClaudeTabSnapshot.shared.restoreAll()
        TabSidebar.setNeedsRefresh()
    }

    func bringLastTabsAsWindows() {
        ClaudeTabSnapshot.shared.restoreAll(separateWindows: true)
        TabSidebar.setNeedsRefresh()
    }

    func forgetLastTabs() {
        ClaudeTabSnapshot.shared.forgetAll()
        TabSidebar.setNeedsRefresh()
    }

    func toggleCollapsed(_ section: TabSidebarSection) {
        if collapsed.contains(section.id) { collapsed.remove(section.id) } else { collapsed.insert(section.id) }
    }
}
