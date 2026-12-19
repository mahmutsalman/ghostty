import AppKit
import SwiftUI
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

    /// Where the tabs are listed. The banner at the top is his choice of 2026-12-19 ("bring a top banner showing
    /// all of our tabs"); ⌘⇧E swaps it with the list on the left.
    enum Style: String { case banner, sidebar, native }
    static let styleKey = "TabListStyle"

    static var style: Style {
        get {
            if let raw = UserDefaults.standard.string(forKey: styleKey), let style = Style(rawValue: raw) { return style }
            // He had turned the sidebar off before the banner existed: leave him Ghostty's own bar.
            return UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true ? .banner : .native
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: styleKey)
            setNeedsRefresh()
        }
    }

    /// One of our own lists is shown, so the native tab bar is hidden.
    static var isEnabled: Bool { style != .native }

    /// Bring a tab to the front because he touched or clicked it. The terminal in it gets the keyboard.
    @MainActor
    static func show(_ tab: TerminalWindow) {
        tab.tabGroup?.selectedWindow = tab
        tab.makeKeyAndOrderFront(nil)
        if let surface = (tab.windowController as? BaseTerminalController)?.focusedSurface, tab.firstResponder !== surface {
            tab.makeFirstResponder(surface)
        }
        TabUseStore.shared.arrived(tab, chosen: true)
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
    /// His one-line description (Describe Tab…), shown dim under the title.
    var note: String? = nil
    /// In his Focus list (🎯).
    var focused: Bool = false
    /// When he starred it (⭐), else nil.
    var starred: Date? = nil
    /// Its conversation is on its way back, or could not come back by itself. `nil` = nothing to say.
    var resuming: ClaudeResumeSteps.Phase? = nil
}

enum TabSidebarFocus {
    /// 🎯 Focus ON keeps only the focused rows. ON with nothing focused shows everything: a sidebar that
    /// suddenly goes empty reads as "my tabs are gone". The tabs themselves are never touched.
    static func visibleRows(_ rows: [TabSidebarRow], focusOn: Bool) -> [TabSidebarRow] {
        guard focusOn, rows.contains(where: \.focused) else { return rows }
        return rows.filter(\.focused)
    }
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
    /// The same tabs for the banner: ⭐ first, then by colour, then plain.
    @Published private(set) var chips: [TabSidebarRow] = []
    @Published private(set) var restorable: Int = 0
    /// "7/13" while conversations are coming back.
    @Published private(set) var progress: String?
    /// 🎯 tabs hidden by Focus right now, and how many are in the focus list (for the switch's label)
    @Published private(set) var hiddenByFocus: Int = 0
    @Published private(set) var focusCount: Int = 0
    var focusOn: Bool { ClaudeSessionNames.shared.focusOn }
    @Published private(set) var restorableTooltip: String = ""
    @Published private(set) var autosaveLine: String = ""
    @Published var collapsed: Set<Int> = Set(UserDefaults.standard.array(forKey: "VerticalTabsCollapsed") as? [Int] ?? []) {
        didSet { UserDefaults.standard.set(Array(collapsed), forKey: "VerticalTabsCollapsed") }
    }

    weak var window: TerminalWindow?
    /// The number of tabs shown changed: the banner may need another row.
    var onCountChange: () -> Void = {}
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

        let store = ClaudeSessionNames.shared
        let all = group.enumerated().map { index, tab in
            let key = TabUseStore.shared.currentKey(of: tab)
            return TabSidebarRow(
                id: ObjectIdentifier(tab),
                title: Self.title(of: tab),
                color: tab.tabColor,
                shortcut: tab.keyEquivalent.flatMap { $0.isEmpty ? nil : $0 },
                isSelected: tab === selected,
                index: index,
                note: store.descriptions[key],
                focused: store.focus.contains(key),
                starred: TabUseStore.shared.starredAt(key),
                resuming: ClaudeResumeQueue.shared.phase(of: tab))
        }
        let rows = TabSidebarFocus.visibleRows(all, focusOn: store.focusOn)
        if all.count - rows.count != hiddenByFocus { hiddenByFocus = all.count - rows.count }
        let fc = all.filter(\.focused).count
        if fc != focusCount { focusCount = fc }
        // His own order: one list, as he put it. Grouping by colour would move his tabs again.
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let mine = TabOrderStore.shared.isOn ? TabOrderStore.shared.arranged(group).compactMap { byID[ObjectIdentifier($0)] } : nil
        let next = mine.map { [TabSidebarSection(color: .none, rows: $0)] } ?? TabSidebarGrouping.sections(rows)
        if next != sections { sections = next }
        let order = TabBannerLayout.order(rows.map { (id: $0.id, starred: $0.starred, color: $0.color.rawValue, index: $0.index) })
        let nextChips = mine ?? order.compactMap { byID[$0] }
        if nextChips != chips {
            let resized = nextChips.count != chips.count
            chips = nextChips
            if resized { onCountChange() }
        }

        let going = ClaudeResumeQueue.shared.progress
        if going != progress { progress = going }
        let count = ClaudeTabSnapshot.shared.restorableCount
        if count != restorable { restorable = count }
        let tooltip = count == 0 ? "" : ClaudeTabSnapshot.shared.restorableTitles.joined(separator: "\n")
        if tooltip != restorableTooltip { restorableTooltip = tooltip }
        let saved = ClaudeTabSnapshot.shared.autosaveLine
        if saved != autosaveLine { autosaveLine = saved }

        syncNativeTabBar()
    }

    /// ⭐, then colours, then plain: the order of the banner until he drags a tab.
    static func automatic(_ group: [TerminalWindow]) -> [TerminalWindow] {
        TabBannerLayout.order(group.enumerated().map { index, tab in
            (id: ObjectIdentifier(tab), starred: TabUseStore.shared.starredAt(TabUseStore.shared.currentKey(of: tab)),
             color: tab.tabColor.rawValue, index: index)
        }).compactMap { id in group.first { ObjectIdentifier($0) == id } }
    }

    /// He dropped a tab: the ones he sees are now in this order.
    func place(_ ids: [ObjectIdentifier]) {
        TabOrderStore.shared.place(ids.compactMap { windowsByID[$0] })
        refresh()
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

    /// What descriptions and Focus are keyed by: the conversation (tab running claude) or the tab itself.
    private static func key(of window: TerminalWindow) -> String { TabUseStore.key(of: window) }

    func toggleStar(_ id: ObjectIdentifier) {
        guard let tab = windowsByID[id] else { return }
        TabUseStore.shared.toggleStar(Self.key(of: tab))
    }

    func describe(_ id: ObjectIdentifier) {
        guard let tab = windowsByID[id] else { return }
        let key = Self.key(of: tab)
        let alert = NSAlert()
        alert.messageText = "Describe this tab in one sentence"
        alert.informativeText = "Shown under its name in the sidebar, so same-colour tabs are easy to tell apart. Empty removes it."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.stringValue = ClaudeSessionNames.shared.descriptions[key] ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Save"); alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        ClaudeSessionNames.shared.describe(key, as: field.stringValue)
    }

    func toggleFocus(_ id: ObjectIdentifier) {
        guard let tab = windowsByID[id] else { return }
        ClaudeSessionNames.shared.toggleFocus(Self.key(of: tab))
    }

    /// "same colours": every tab of this colour joins the focus list.
    func focusColor(_ color: TerminalTabColor) {
        let keys = windowsByID.values.filter { $0.tabColor == color }.map(Self.key(of:))
        ClaudeSessionNames.shared.setFocus(ClaudeSessionNames.shared.focus.union(keys))
    }

    func setFocusOn(_ on: Bool) { ClaudeSessionNames.shared.setFocusOn(on) }
    func clearFocus() { ClaudeSessionNames.shared.setFocus([]) }

    static func title(of window: TerminalWindow) -> String {
        // His own name for the conversation in this tab (Rename…, shared with ⌘⇧C) wins over Claude's title.
        if let id = ClaudeSessionRegistry.shared.runningEntry(in: window)?.sessionID,
           let name = ClaudeSessionNames.shared.name(id) { return name }
        // Still on its way: the name he knows, not "claude --resume 3a25…".
        if let id = ClaudeResumeQueue.shared.conversation(for: window),
           let name = ClaudeSessionNames.shared.name(id) ?? ClaudeTabSnapshot.shared.savedTitle(id) { return name }
        let controller = window.windowController as? BaseTerminalController
        let title = (controller?.titleOverride ?? window.title).trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "Terminal" : title
    }

    // MARK: - Actions

    func select(_ id: ObjectIdentifier) {
        guard let tab = windowsByID[id] else { return }
        TabSidebar.show(tab)
    }

    /// The normal close path, so "a process is still running" still asks first.
    func close(_ id: ObjectIdentifier) {
        guard let tab = windowsByID[id] else { return }
        (tab.windowController as? TerminalController)?.closeTab(nil)
    }

    /// 🎨 12-16 his ask "show the colours here": a SwiftUI right-click menu strips the colour from every icon,
    /// so "Tab Colour…" opens a real AppKit menu holding the native tab bar's own palette (TabColorMenuView:
    /// a grid of coloured dots, the current one ticked), at the mouse.
    func showColorPalette(_ id: ObjectIdentifier) {
        guard let tab = windowsByID[id] else { return }
        DispatchQueue.main.async { [weak self] in          // after the SwiftUI menu has closed
            guard let self else { return }
            let menu = NSMenu()
            let item = NSMenuItem()
            let host = NSHostingView(rootView: TabColorMenuView(selectedColor: tab.tabColor) { [weak self, weak menu] color in
                self?.setColor(color, of: id)
                menu?.cancelTracking()
            })
            host.frame.size = host.intrinsicContentSize
            item.view = host
            menu.addItem(item)
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }

    func setColor(_ color: TerminalTabColor, of id: ObjectIdentifier) {
        guard let tab = windowsByID[id] else { return }
        tab.setUserTabColor(color)
        ClaudeSessionRegistry.shared.recordColor(for: tab)
        TabSidebar.setNeedsRefresh()
    }

    /// Right-click → Rename Tab… (his ask 2026-12-16). A tab running `claude` gets the CONVERSATION's name (the same
    /// name ⌘⇧C shows, saved on disk, follows the conversation into any tab after a restart). A plain tab gets
    /// Ghostty's own tab title override; empty puts the automatic title back.
    func rename(_ id: ObjectIdentifier) {
        guard let tab = windowsByID[id] else { return }
        if let entry = ClaudeSessionRegistry.shared.runningEntry(in: tab) {
            ClaudeSessionNames.shared.promptRename(entry.sessionID, current: Self.title(of: tab))
        } else {
            let controller = tab.windowController as? BaseTerminalController
            let alert = NSAlert()
            alert.messageText = "Name this tab"
            alert.informativeText = "Leave it empty to go back to the automatic title."
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
            field.stringValue = controller?.titleOverride ?? ""
            alert.accessoryView = field
            alert.addButton(withTitle: "Save"); alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let clean = ClaudeSessionNames.clean(field.stringValue)
            controller?.titleOverride = clean.isEmpty ? nil : clean
        }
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

    func saveTabsNow() {
        let n = ClaudeTabSnapshot.shared.saveNow()
        let alert = NSAlert()
        alert.messageText = "Saved \(n) tab\(n == 1 ? "" : "s") as your last tabs"
        alert.informativeText = "If Ghostty closes or restarts, Bring My Last Tabs brings these back. Open conversations are pinned until you save again or press Forget."
        alert.runModal()
    }

    func forgetLastTabs() {
        ClaudeTabSnapshot.shared.forgetAll()
        TabSidebar.setNeedsRefresh()
    }

    func toggleCollapsed(_ section: TabSidebarSection) {
        if collapsed.contains(section.id) { collapsed.remove(section.id) } else { collapsed.insert(section.id) }
    }
}
