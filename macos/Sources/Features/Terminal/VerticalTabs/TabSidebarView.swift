import AppKit
import SwiftUI

/// The vertical tab list. See `TabSidebar` for why it is drawn over the native tab group.
struct TabSidebarView: View {
    @ObservedObject var model: TabSidebarModel

    var body: some View {
        VStack(spacing: 0) {
            bringBackButton
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .padding(.bottom, 4)
            focusSwitch
                .padding(.horizontal, 8)
                .padding(.bottom, 8)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.sections) { section in
                        sectionView(section)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }

            Button(action: model.newTab) {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .medium))
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.07)))
            .padding(8)
            .help("New Tab")
        }
        .frame(width: TabSidebar.width)
        .frame(maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.92))
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color.primary.opacity(0.10)).frame(width: 1)
        }
    }

    // MARK: - 🎯 Focus (his ask 2026-12-16)

    private var focusSwitch: some View {
        let on = model.focusOn
        return Button { model.setFocusOn(!on) } label: {
            HStack(spacing: 6) {
                Image(systemName: on ? "scope" : "circle.dashed")
                Text(on ? "Focus ON" : "Focus")
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(on && model.hiddenByFocus > 0 ? "\(model.hiddenByFocus) hidden" : "\(model.focusCount) 🎯")
                    .font(.system(size: 10)).foregroundStyle(on ? Color.white.opacity(0.85) : Color.secondary)
            }
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(on ? Color.white : Color.secondary)
        .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.orange.opacity(0.85) : Color.primary.opacity(0.06)))
        .help(model.focusCount == 0
              ? "Right-click tabs → Add to Focus, then click here: only those stay in the list"
              : on ? "Only your 🎯 tabs are shown (\(model.hiddenByFocus) hidden, still open). Click to show all."
                   : "Show only your \(model.focusCount) 🎯 tabs")
        .contextMenu {
            Button("Clear Focus List", action: model.clearFocus)
        }
    }

    // MARK: - Bring My Last Tabs

    private var bringBackButton: some View {
        // .disabled would also block the right-click menu, and "Save These Tabs Now" matters most when
        // everything is open (nothing to bring back): so the click itself checks instead.
        Button(action: { if model.restorable > 0 { model.bringLastTabs() } else { NSSound.beep() } }) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.counterclockwise")
                Text(model.restorable == 0 ? "Bring My Last Tabs" : "Bring My Last Tabs (\(model.restorable))")
                    .lineLimit(1)
                Spacer(minLength: 0)
                if model.restorable == 0 {
                    Text("⌘⇧R").foregroundStyle(.secondary).font(.system(size: 10))
                } else {
                    Color.clear.frame(width: 16)    // room for the ✕ on top
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(model.restorable == 0 ? Color.secondary : Color.white)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(model.restorable == 0 ? Color.primary.opacity(0.06) : Color.accentColor)
        )
        .help(model.restorable == 0 ? "Nothing to bring back: every tab is open. Tabs save by themselves every 5 seconds." : model.restorableTooltip)
        .contextMenu {
            BringLastTabsMenu(model: model)
        }
        .overlay(alignment: .trailing) {
            // The reset he asked for (2026-12-16): one click, and the offer is gone.
            if model.restorable > 0 {
                Button(action: model.forgetLastTabs) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .buttonStyle(.plain)
                .padding(.trailing, 10)
                .help("Forget Last Tabs: keep only what is open now")
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private func sectionView(_ section: TabSidebarSection) -> some View {
        let isCollapsed = model.collapsed.contains(section.id)
        let tint = Color(nsColor: section.color.displayColor ?? .secondaryLabelColor)

        VStack(alignment: .leading, spacing: 2) {
            if section.color != .none {
                Button { model.toggleCollapsed(section) } label: {
                    HStack(spacing: 6) {
                        // 12-16 his ask: no colour NAMES on the bars, the colour itself says it (name on hover)
                        Spacer(minLength: 0)
                        if isCollapsed {
                            Text("\(section.rows.count)")
                                .font(.system(size: 10, weight: .bold))
                        }
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: 6).fill(tint.opacity(0.75)))
                .contextMenu {
                    Button("🎯 Add This Colour to Focus") { model.focusColor(section.color) }
                }
                .help("\(section.color.localizedName) · \(section.rows.count) tab\(section.rows.count == 1 ? "" : "s") · click to fold")
            }

            if !isCollapsed {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(section.rows) { row in
                        TabSidebarRowView(row: row, model: model)
                    }
                }
                .padding(.leading, section.color == .none ? 0 : 6)
                .overlay(alignment: .leading) {
                    if section.color != .none {
                        Rectangle().fill(tint).frame(width: 2)
                    }
                }
            }
        }
    }
}

private struct TabSidebarRowView: View {
    /// A menu item's colour bar (not a template image, so the menu keeps its colour). None = an empty outline.
    static func swatch(_ color: TerminalTabColor, current: Bool) -> NSImage {
        let size = NSSize(width: 34, height: 16)
        let img = NSImage(size: size, flipped: false) { rect in
            let r = rect.insetBy(dx: 1.5, dy: 2)
            let path = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
            if let c = color.displayColor { c.setFill(); path.fill() }
            else { NSColor.secondaryLabelColor.setStroke(); path.lineWidth = 1; path.stroke()
                   let x = NSBezierPath(); x.move(to: NSPoint(x: r.minX + 4, y: r.minY + 2)); x.line(to: NSPoint(x: r.maxX - 4, y: r.maxY - 2)); x.stroke() }
            if current { NSColor.white.setStroke(); path.lineWidth = 2.5; path.stroke() }
            return true
        }
        img.isTemplate = false
        img.accessibilityDescription = color.localizedName
        return img
    }

    let row: TabSidebarRow
    @ObservedObject var model: TabSidebarModel
    @State private var hovering = false

    var body: some View {
        let tint = Color(nsColor: row.color.displayColor ?? .clear)
        let active = ActiveTabLook(row.color)
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if row.starred != nil { Image(systemName: "star.fill").font(.system(size: 8)).foregroundStyle(row.isSelected ? active.text : .yellow) }
                    if row.focused { Text("🎯").font(.system(size: 9)) }
                    TabResumeMark(phase: row.resuming)
                    Text(row.title)
                        .font(.system(size: 12, weight: row.isSelected ? .bold : .regular))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                if let note = row.note {
                    Text(note)
                        .font(.system(size: 10))
                        .foregroundStyle(row.isSelected ? active.text.opacity(0.75) : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 0)
            if hovering {
                Button { model.close(row.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close Tab")
            } else if let shortcut = row.shortcut {
                Text(shortcut).font(.system(size: 10)).foregroundStyle(row.isSelected ? active.text.opacity(0.7) : .secondary)
            }
        }
        .foregroundStyle(row.isSelected ? active.text : .primary)
        .padding(.horizontal, 8)
        .frame(minHeight: 26)
        .background(
            RoundedRectangle(cornerRadius: 6).fill(
                row.isSelected ? active.fill
                    : hovering ? Color.primary.opacity(0.07)
                    : (row.color == .none ? Color.clear : tint.opacity(0.10)))
        )
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(row.isSelected ? 1 : 0), lineWidth: 2))
        .contentShape(Rectangle())
        .onTapGesture { model.select(row.id) }
        .onHover { hovering = $0 }
        .help(row.note.map { "\(row.title)\n\($0)" } ?? row.title)
        .contextMenu {
            TabRowMenu(row: row, model: model)
        }
    }
}

/// The tab he is in (his ask 2026-12-19: "sometimes I don't understand which tab I am in"): the only SOLID one, in its own
/// colour at full strength, white (black in light mode) when it has none, with a ring that no other tab has.
struct ActiveTabLook {
    let fill: Color
    let text: Color

    init(_ color: TerminalTabColor) {
        guard let solid = color.displayColor?.usingColorSpace(.sRGB) else {
            fill = .primary
            text = Color(nsColor: .windowBackgroundColor)
            return
        }
        fill = Color(nsColor: solid)
        // Black or white, whichever reads better on it (WCAG relative luminance).
        func linear(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let light = 0.2126 * linear(solid.redComponent) + 0.7152 * linear(solid.greenComponent) + 0.0722 * linear(solid.blueComponent)
        text = light > 0.179 ? .black : .white
    }
}

/// Where a tab's conversation is on its way back. Nothing is shown once it runs.
struct TabResumeMark: View {
    let phase: ClaudeResumeSteps.Phase?

    @ViewBuilder var body: some View {
        switch phase {
        case nil: EmptyView()
        case .queued: mark("hourglass", .secondary, "Waiting for its turn to come back")
        case .typed, .started: mark("arrow.clockwise", .blue, "Its conversation is starting")
        case .needsYou: mark("exclamationmark.circle.fill", .orange, "Claude asks something here: click the tab and answer")
        case .failed: mark("exclamationmark.triangle.fill", .red, "Its conversation did not start: the tab shows why")
        }
    }

    private func mark(_ symbol: String, _ color: Color, _ text: String) -> some View {
        Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(color)
            .help(text).accessibilityLabel(text)
    }
}

/// Right-click on a tab, in the sidebar and in the banner.
struct TabRowMenu: View {
    let row: TabSidebarRow
    let model: TabSidebarModel

    @ViewBuilder var body: some View {
        Button("Rename Tab…") { model.rename(row.id) }
        Button("Describe Tab…") { model.describe(row.id) }
        Button(row.starred != nil ? "Remove from Favourites" : "⭐ Add to Favourites") { model.toggleStar(row.id) }
        Button(row.focused ? "Remove from Focus" : "🎯 Add to Focus") { model.toggleFocus(row.id) }
        Divider()
        // 🎨 the colours themselves: an AppKit palette (SwiftUI menus strip icon colours, 12-16)
        Button("Tab Colour…") { model.showColorPalette(row.id) }
        Button("Move Tab to New Window") { model.moveToNewWindow(row.id) }
        TabOrderMenu()
        Divider()
        Button("Close Tab") { model.close(row.id) }
    }
}

/// Right-click on Bring My Last Tabs, in the sidebar and in the banner.
struct BringLastTabsMenu: View {
    let model: TabSidebarModel

    @ViewBuilder var body: some View {
        Text(model.autosaveLine)
        Button("📌 Save These Tabs Now", action: model.saveTabsNow)
        Divider()
        Button("Bring Back Into One Window", action: model.bringLastTabs)
        let windows = ClaudeTabSnapshot.shared.restorableWindowCount
        if windows > 1 {
            Button("Bring Back as \(windows) Windows", action: model.bringLastTabsAsWindows)
        }
        Divider()
        Button("Forget Last Tabs", action: model.forgetLastTabs)
    }
}

/// His own order (dragged) or the automatic one. Choosing one never forgets the other.
struct TabOrderMenu: View {
    @ViewBuilder var body: some View {
        let mine = TabOrderStore.shared.order.manual
        Button((mine ? "" : "✓ ") + "Sort: ⭐, Then Colours") { TabOrderStore.shared.setManual(false) }
        Button((mine ? "✓ " : "") + "Sort: My Own Order (Drag Tabs)") { TabOrderStore.shared.setManual(true) }
    }
}

/// Where the tabs are listed: right-click on an empty place of the banner or on its ＋.
struct TabStyleMenu: View {
    @ViewBuilder var body: some View {
        Button("Tabs at the Top") { TabSidebar.style = .banner }
        Button("Tabs on the Left (⌘⇧E)") { TabSidebar.style = .sidebar }
        Button("Ghostty's Own Tab Bar") { TabSidebar.style = .native }
        Divider()
        TabOrderMenu()
    }
}
