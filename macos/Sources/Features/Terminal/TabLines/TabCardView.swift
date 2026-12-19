import AppKit
import SwiftUI

/// Custom fork: what the first line's card shows. Made new each time it opens; all three parts are filled at once, so
/// the card keeps ONE height and the parts at the top never move under the mouse.
@MainActor
final class TabCardModel: ObservableObject {
    enum Part: String, CaseIterable { case recent, mostUsed, starred }
    struct Row: Identifiable {
        enum Target { case tab(TerminalWindow), closed(String, String?), elsewhere }
        var id: String
        var title: String
        var detail: String
        var color: TerminalTabColor
        var starred: Bool
        var current: Bool
        var target: Target
    }

    private static let partKey = "TabCardPart"
    @Published var part = Part(rawValue: UserDefaults.standard.string(forKey: partKey) ?? "") ?? .recent {
        didSet { UserDefaults.standard.set(part.rawValue, forKey: Self.partKey) }
    }
    private(set) var rows: [Part: [Row]] = [:]
    private(set) var hasStars = false
    private weak var window: TerminalWindow?

    var height: CGFloat {
        TabCardView.partsHeight + CGFloat(max(1, rows.values.map(\.count).max() ?? 1)) * TabCardView.rowHeight + 8
    }

    init(window: TerminalWindow) {
        self.window = window
        let use = TabUseStore.shared, tabs = TabLines.tabs(of: window)
        let keys = Dictionary(tabs.map { (ObjectIdentifier($0.id), $0.key) }, uniquingKeysWith: { a, _ in a })
        func row(_ tab: TerminalWindow, _ key: String) -> Row {
            let folder = (tab.windowController as? BaseTerminalController)?.focusedSurface?.pwd
                .map { ($0 as NSString).abbreviatingWithTildeInPath }
            return Row(id: key, title: TabSidebarModel.title(of: tab),
                       detail: ClaudeSessionNames.shared.descriptions[key] ?? folder ?? "",
                       color: tab.tabColor, starred: use.isStarred(key), current: tab === window, target: .tab(tab))
        }
        let recent = Array(TabRecency.recent(tabs, uses: use.uses).prefix(3))
        let most = Array(TabRecency.mostUsed(tabs, uses: use.uses, now: Date()).prefix(3))
        rows[.recent] = recent.map { row($0, keys[ObjectIdentifier($0)]!) }
        rows[.mostUsed] = most.map { row($0, keys[ObjectIdentifier($0)]!) }

        // ⭐: the favourites not already shown in the other two parts. One in another window is gone to; a closed one is
        // reopened; one running in another app is only shown, because two `claude` must never write one conversation.
        let shown = Set((recent + most).map { keys[ObjectIdentifier($0)]! })
        let open = Dictionary(NSApp.windows.compactMap { $0 as? TerminalWindow }.filter { $0.windowController is TerminalController }
            .map { (use.currentKey(of: $0), $0) }, uniquingKeysWith: { a, _ in a })
        let stars = ClaudeFavorites.shared.starred.merging(use.plainStars) { a, _ in a }.sorted { $0.value < $1.value }.map(\.key)
        let running = ClaudeSessionRegistry.shared.runningSessionIDs()
        let stored = Dictionary(ClaudeTranscriptIndex.shared.sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        hasStars = !stars.isEmpty
        rows[.starred] = Array(stars.filter { !shown.contains($0) }.compactMap { key -> Row? in
            if let tab = open[key] { return row(tab, key) }
            guard let session = stored[key] else { return nil }                // a closed plain tab cannot come back
            let live = running.contains(key)
            return Row(id: key, title: ClaudeSessionNames.shared.name(key) ?? session.title,
                       detail: live ? "open in another app" : "closed, click to reopen",
                       color: ClaudeSessionColorStore.shared.color(for: key) ?? .none, starred: true, current: false,
                       target: live ? .elsewhere : .closed(key, session.resumeDirectory))
        }.prefix(6))
    }

    func open(_ row: Row) {
        switch row.target {
        case .tab(let tab): TabSidebar.show(tab)
        case .elsewhere: NSSound.beep()
        case .closed(let id, let folder):
            guard let window else { return }
            if ClaudeSessionResume.resumeInTab(sessionID: id, workingDirectory: folder, in: .tabAfter(window)) == nil { NSSound.beep() }
        }
    }
}

struct TabCardView: View {
    static let width: CGFloat = 290, rowHeight: CGFloat = 38, partsHeight: CGFloat = 32

    @ObservedObject var model: TabCardModel
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                part(.recent, "clock", "Recent")
                part(.mostUsed, "flame", "Most used")
                part(.starred, "star", "Favourites")
            }
            .padding(.horizontal, 5)
            .frame(height: Self.partsHeight)

            let rows = model.rows[model.part] ?? []
            ForEach(rows) { row in
                TabCardRow(row: row) {
                    close()
                    model.open(row)
                }
            }
            if rows.isEmpty {
                Text(empty).font(.system(size: 10.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: Self.rowHeight)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(white: 0.09)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }

    private var empty: String {
        switch model.part {
        case .recent: return "No tabs here"
        case .mostUsed: return "Fills as you use your tabs"
        case .starred: return model.hasStars ? "All your favourites are in Recent and Most used" : "Right-click a tab → ⭐ Add to Favourites"
        }
    }

    /// Touching is enough, no click (as in WindowDeck).
    private func part(_ part: TabCardModel.Part, _ symbol: String, _ name: String) -> some View {
        let on = model.part == part
        return HStack(spacing: 4) {
            Image(systemName: on ? symbol + ".fill" : symbol).font(.system(size: 9.5))
                .foregroundStyle(part == .starred && on ? Color.yellow : Color.primary)
            Text(name).font(.system(size: 10.5, weight: on ? .semibold : .regular)).lineLimit(1)
        }
        .opacity(on ? 1 : 0.6)
        .frame(maxWidth: .infinity, minHeight: 22)
        .background(Capsule().fill(on ? Color(red: 0.45, green: 0.72, blue: 1).opacity(0.45) : .clear))
        .contentShape(Rectangle())
        .onHover { if $0, model.part != part { model.part = part } }
        .onTapGesture { model.part = part }
    }
}

private struct TabCardRow: View {
    let row: TabCardModel.Row
    let open: () -> Void
    @State private var hovering = false

    private var isOpen: Bool { if case .tab = row.target { return true } else { return false } }

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(nsColor: row.color.displayColor ?? .tertiaryLabelColor))
                .frame(width: 4, height: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(.system(size: 12, weight: row.current ? .bold : .medium)).lineLimit(1)
                if !row.detail.isEmpty { Text(row.detail).font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if row.starred { Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow) }
        }
        .opacity(isOpen ? 1 : 0.6)
        .padding(.horizontal, 10)
        .frame(height: TabCardView.rowHeight)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(hovering ? 0.12 : 0)).padding(.horizontal, 5).padding(.vertical, 2))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
    }
}
