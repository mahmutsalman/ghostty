import AppKit
import SwiftUI

/// Custom fork: all tabs in a banner at the top, in one or two rows (his ask 2026-12-19). Same list and same actions as
/// the sidebar, see `TabSidebar`; where each chip goes is decided by `TabBannerLayout`.
struct TabBannerView: View {
    @ObservedObject var model: TabSidebarModel

    /// The tab he is dragging: where he took hold of it, where the mouse is, and the place it would get.
    private struct Drag { var id: ObjectIdentifier; var grab: CGSize; var mouse: CGPoint; var place: Int }
    @State private var drag: Drag?

    private static let leading: CGFloat = 72, trailing: CGFloat = 36
    /// What is left for the tabs beside the buttons.
    static func room(in width: CGFloat) -> CGFloat { width - leading - trailing }

    var body: some View {
        GeometryReader { geo in
            let layout = TabBannerLayout(count: model.chips.count, available: Self.room(in: geo.size.width))
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: TabBannerLayout.gap) {
                    HStack(spacing: 4) {
                        bringBack
                        focus
                    }
                    .frame(height: TabBannerLayout.rowHeight)
                    // More than two rows: without this, tabs below the second row just look gone.
                    if layout.rows > TabBannerLayout.visibleRows {
                        let more = model.chips.count - layout.perRow * TabBannerLayout.visibleRows
                        Text("+\(more) ↕").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(height: TabBannerLayout.rowHeight)
                            .help("\(more) more tabs: scroll the tabs up or down")
                    }
                }
                .frame(width: Self.leading - 8)
                .padding(.horizontal, 4)

                ScrollViewReader { scroll in
                    ScrollView(.vertical, showsIndicators: layout.rows > TabBannerLayout.visibleRows) {
                        ZStack(alignment: .topLeading) {
                            Color.clear
                            let places = self.places
                            // Always in the model's order: only the places change while he drags, so no tab is rebuilt under
                            // the mouse.
                            ForEach(model.chips) { row in
                                let f = layout.frame(places[row.id] ?? 0)
                                let held = drag.flatMap { $0.id == row.id ? $0 : nil }
                                TabChipView(row: row, model: model, held: held != nil)
                                    .frame(width: f.width, height: f.height)
                                    .id(row.id)
                                    .offset(x: held.map { $0.mouse.x - $0.grab.width } ?? f.minX,
                                            y: held.map { $0.mouse.y - $0.grab.height } ?? f.minY)
                                    .animation(held == nil ? .easeOut(duration: 0.14) : nil, value: places[row.id])
                                    .zIndex(held == nil ? 0 : 1)
                                    .gesture(dragging(row.id, layout, scroll))
                            }
                            // `.offset` does not move what scrollTo aims at, so each ROW has an anchor of its own.
                            VStack(spacing: TabBannerLayout.gap) {
                                ForEach(0..<layout.rows, id: \.self) { r in
                                    Color.clear.frame(height: TabBannerLayout.rowHeight).id("row\(r)")
                                }
                            }
                            .allowsHitTesting(false)
                        }
                        .frame(height: layout.contentHeight)
                        .coordinateSpace(name: "tabs")
                    }
                    .scrollDisabled(layout.rows <= TabBannerLayout.visibleRows)
                    .onAppear { keepInView(scroll, layout) }
                    .onChange(of: model.chips.firstIndex(where: \.isSelected)) { _ in keepInView(scroll, layout) }
                }

                Button(action: model.newTab) {
                    Image(systemName: "plus").font(.system(size: 12, weight: .medium))
                        .frame(width: 26, height: TabBannerLayout.rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.07)))
                .padding(.horizontal, 5)
                .help("New Tab")
                .contextMenu { TabStyleMenu() }
            }
            .padding(.vertical, TabBannerLayout.padding)
        }
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.92).contextMenu { TabStyleMenu() })
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 1) }
        .clipped()
    }

    /// Where every tab is now, the dragged one already at the place it would get.
    private var places: [ObjectIdentifier: Int] {
        Dictionary(shownOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private var shownOrder: [ObjectIdentifier] {
        var ids = model.chips.map(\.id)
        if let drag, let from = ids.firstIndex(of: drag.id) {
            ids.remove(at: from)
            ids.insert(drag.id, at: min(drag.place, ids.count))
        }
        return ids
    }

    /// Like a browser: the tab follows the mouse, the others make room, and it stays where he lets go.
    private func dragging(_ id: ObjectIdentifier, _ layout: TabBannerLayout, _ scroll: ScrollViewProxy) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("tabs"))
            .onChanged { value in
                if drag?.id != id {
                    guard let i = model.chips.firstIndex(where: { $0.id == id }) else { return }
                    let f = layout.frame(i)
                    drag = Drag(id: id, grab: CGSize(width: value.startLocation.x - f.minX, height: value.startLocation.y - f.minY),
                                mouse: value.location, place: i)
                }
                drag?.mouse = value.location
                let place = layout.index(at: value.location, count: model.chips.count)
                if drag?.place != place {
                    drag?.place = place
                    // More than two rows: the row under the mouse comes into view.
                    if layout.rows > TabBannerLayout.visibleRows { scroll.scrollTo("row\(place / layout.perRow)") }
                }
            }
            .onEnded { _ in
                let order = shownOrder, moved = order != model.chips.map(\.id)
                if moved { model.place(order) }
                drag = nil
            }
    }

    private func keepInView(_ scroll: ScrollViewProxy, _ layout: TabBannerLayout) {
        guard layout.rows > TabBannerLayout.visibleRows, let i = model.chips.firstIndex(where: \.isSelected) else { return }
        scroll.scrollTo("row\(i / layout.perRow)")
    }

    private var bringBack: some View {
        Button { if model.restorable > 0 { model.bringLastTabs() } else { NSSound.beep() } } label: {
            HStack(spacing: 2) {
                if let going = model.progress { Text(going).lineLimit(1).minimumScaleFactor(0.7) }
                else { Image(systemName: "arrow.counterclockwise") }
                if model.progress == nil, model.restorable > 0 { Text("\(model.restorable)") }
            }
            .font(.system(size: 11, weight: .semibold))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(model.restorable == 0 ? Color.secondary : Color.white)
        .background(RoundedRectangle(cornerRadius: 6).fill(model.restorable == 0 ? Color.primary.opacity(0.06) : Color.accentColor))
        .help(model.restorable == 0 ? "Bring My Last Tabs (⌘⇧R): every tab is open. Tabs save by themselves every 5 seconds."
                                    : "Bring My Last Tabs (⌘⇧R)\n" + model.restorableTooltip)
        .contextMenu { BringLastTabsMenu(model: model) }
    }

    private var focus: some View {
        let on = model.focusOn
        return Button { model.setFocusOn(!on) } label: {
            HStack(spacing: 2) {
                Image(systemName: on ? "scope" : "circle.dashed")
                if on && model.hiddenByFocus > 0 { Text("\(model.hiddenByFocus)") }
            }
            .font(.system(size: 11, weight: .semibold))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(on ? Color.white : Color.secondary)
        .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.orange.opacity(0.85) : Color.primary.opacity(0.06)))
        .help(on ? "Focus is ON: only your 🎯 tabs are shown (\(model.hiddenByFocus) hidden, still open). Click to show all."
                 : "Focus: show only your \(model.focusCount) 🎯 tabs. Right-click a tab → Add to Focus.")
        .contextMenu { Button("Clear Focus List", action: model.clearFocus) }
    }
}

private struct TabChipView: View {
    let row: TabSidebarRow
    let model: TabSidebarModel
    /// He is dragging it.
    var held = false
    @State private var hovering = false

    var body: some View {
        let tint = Color(nsColor: row.color.displayColor ?? .clear)
        let active = ActiveTabLook(row.color)
        HStack(spacing: 4) {
            if row.color != .none, !row.isSelected { RoundedRectangle(cornerRadius: 1.5).fill(tint).frame(width: 3, height: 14) }
            if row.starred != nil { Image(systemName: "star.fill").font(.system(size: 8)).foregroundStyle(row.isSelected ? active.text : .yellow) }
            if row.focused { Text("🎯").font(.system(size: 8)) }
            TabResumeMark(phase: row.resuming)
            Text(row.title)
                .font(.system(size: 11.5, weight: row.isSelected ? .bold : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            if hovering && !held {
                Button { model.close(row.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                        .frame(width: 15, height: 15)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close Tab")
            } else if let shortcut = row.shortcut {
                Text(shortcut).font(.system(size: 9, weight: row.isSelected ? .bold : .regular))
                    .foregroundStyle(row.isSelected ? active.text.opacity(0.7) : .secondary)
            }
        }
        .foregroundStyle(row.isSelected ? active.text : .primary)
        .padding(.horizontal, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 6).fill(
                row.isSelected ? active.fill
                    : row.color == .none ? Color.primary.opacity(hovering ? 0.12 : 0.05)
                    : tint.opacity(hovering ? 0.34 : 0.20)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(row.isSelected ? 1 : 0), lineWidth: 2))
        // The others show through a tab that is only tinted: while it floats it needs a ground of its own.
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .windowBackgroundColor).opacity(held ? 1 : 0)))
        .shadow(color: .black.opacity(held ? 0.5 : 0), radius: 5, y: 2)
        .contentShape(Rectangle())
        .onTapGesture { model.select(row.id) }
        .onHover { hovering = $0 }
        .help(row.note.map { "\(row.title)\n\($0)" } ?? row.title)
        .contextMenu { TabRowMenu(row: row, model: model) }
    }
}
