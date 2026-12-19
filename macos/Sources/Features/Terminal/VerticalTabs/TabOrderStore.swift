import AppKit

/// Custom fork: his tab order on disk (`tab-order.json`). The rules are in `TabOrder`.
@MainActor
final class TabOrderStore {
    static let shared = TabOrderStore()
    private static let url = KinesinFiles.file("tab-order.json")

    private(set) var order: TabOrder

    private init() {
        order = DurableFile.read(Self.url, decode: { try JSONDecoder().decode(TabOrder.self, from: $0) })?.value ?? TabOrder()
    }

    /// His order counts in our own lists only: Ghostty's native bar shows its own.
    var isOn: Bool { order.manual && TabSidebar.isEnabled }

    func arranged(_ tabs: [TerminalWindow]) -> [TerminalWindow] {
        isOn ? order.arranged(tabs, key: ClaudeTabSnapshot.tabKey(of:)) : tabs
    }

    func place(_ shown: [TerminalWindow]) {
        startFromWhatHeSees()
        order.place(shown.map(ClaudeTabSnapshot.tabKey(of:)))
        changed()
    }

    func setManual(_ on: Bool) {
        if on { startFromWhatHeSees() } else { order.manual = false }
        changed()
    }

    /// Nothing but the tab he drags may move: the automatic order of every window becomes the start of his own.
    private func startFromWhatHeSees() {
        guard !order.manual else { return }
        var seen = Set<ObjectIdentifier>()
        for tab in ClaudeTabSnapshot.orderedTabs() where !seen.contains(ObjectIdentifier(tab)) {
            let group = (tab.tabGroup?.windows ?? [tab]).compactMap { $0 as? TerminalWindow }
            seen.formUnion(group.map(ObjectIdentifier.init))
            order.place(TabSidebarModel.automatic(group).map(ClaudeTabSnapshot.tabKey(of:)))
        }
        order.manual = true
    }

    private func changed() {
        do { try DurableFile.write(JSONEncoder().encode(order), to: Self.url) } catch {
            ClaudeTabSnapshot.shared.trace("🔴 could not write tab-order.json: \(error.localizedDescription)")
        }
        // ⌘1–9 are printed on the tabs: number them again, once per window.
        var seen = Set<ObjectIdentifier>()
        for tab in ClaudeTabSnapshot.orderedTabs() where !seen.contains(ObjectIdentifier(tab)) {
            seen.formUnion((tab.tabGroup?.windows ?? [tab]).map(ObjectIdentifier.init))
            (tab.windowController as? TerminalController)?.relabelTabs()
        }
        TabSidebar.setNeedsRefresh()
    }
}
