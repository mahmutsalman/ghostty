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

    // MARK: - Bring My Last Tabs

    private var bringBackButton: some View {
        Button(action: model.bringLastTabs) {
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
        .disabled(model.restorable == 0)
        .help(model.restorable == 0 ? "Nothing to bring back: every tab is open" : model.restorableTooltip)
        .contextMenu {
            Button("Bring Back Into One Window", action: model.bringLastTabs)
            let windows = ClaudeTabSnapshot.shared.restorableWindowCount
            if windows > 1 {
                Button("Bring Back as \(windows) Windows", action: model.bringLastTabsAsWindows)
            }
            Divider()
            Button("Forget Last Tabs", action: model.forgetLastTabs)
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
                        Circle().fill(tint).frame(width: 8, height: 8)
                        Text("\(section.color.localizedName) · \(section.rows.count)")
                            .font(.system(size: 11, weight: .bold))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: 6).fill(tint.opacity(0.35)))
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
    let row: TabSidebarRow
    @ObservedObject var model: TabSidebarModel
    @State private var hovering = false

    var body: some View {
        let tint = Color(nsColor: row.color.displayColor ?? .clear)
        HStack(spacing: 6) {
            Text(row.title)
                .font(.system(size: 12, weight: row.isSelected ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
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
                Text(shortcut).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 26)
        .background(
            RoundedRectangle(cornerRadius: 6).fill(
                row.isSelected ? Color.primary.opacity(0.16)
                    : hovering ? Color.primary.opacity(0.07)
                    : (row.color == .none ? Color.clear : tint.opacity(0.10)))
        )
        .contentShape(Rectangle())
        .onTapGesture { model.select(row.id) }
        .onHover { hovering = $0 }
        .help(row.title)
        .contextMenu {
            Menu("Tab Colour") {
                ForEach(TerminalTabColor.allCases, id: \.self) { color in
                    Button(color.localizedName) { model.setColor(color, of: row.id) }
                }
            }
            Button("Move Tab to New Window") { model.moveToNewWindow(row.id) }
            Divider()
            Button("Close Tab") { model.close(row.id) }
        }
    }
}
