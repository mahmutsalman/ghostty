import SwiftUI

/// Custom fork (Slice 6): the Project Overview grid.
///
/// Two columns of very large cards, scrolling vertically. The cards stay big as the tab count grows
/// rather than shrinking to fit — the whole point is that each one holds a readable note.
struct ProjectOverviewView: View {
    @EnvironmentObject private var viewModel: ProjectOverviewViewModel

    /// Mirrors `viewModel.focusedCard`. Focus is driven from the view model because the keyboard
    /// handling that sets it lives in `ProjectOverviewWindow` (AppKit).
    @FocusState private var focusedCard: UUID?

    /// Rebuilt from the measured column count, so the layout and the arrow keys can never disagree
    /// about how many cards make a row.
    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 14), count: viewModel.columnCount)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if viewModel.cards.isEmpty {
                empty
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(viewModel.cards) { card in
                                ProjectCardView(
                                    card: card,
                                    note: viewModel.noteBinding(for: card),
                                    isSelected: viewModel.selection == card.id,
                                    focus: $focusedCard,
                                    attachments: viewModel.attachments(for: card),
                                    activeAttachment: viewModel.activeAttachment(for: card),
                                    onActivate: { viewModel.jump(to: card) },
                                    onSelect: { viewModel.selection = card.id },
                                    onPick: { viewModel.setActive($0, for: card) },
                                    onRemove: { viewModel.removeImage($0, from: card) },
                                    onReveal: { viewModel.revealInFinder($0) },
                                    onDropImage: { viewModel.addImage($0, to: card) },
                                    onAddFiles: { viewModel.addFiles($0, to: card) })
                                    .id(card.id)
                            }
                        }
                        .padding(18)

                        if !viewModel.unattached.isEmpty {
                            unattachedSection
                        }
                    }
                    // Measure the grid and pick a column count from it. In a background
                    // GeometryReader so measuring can't feed back into layout, and the assignment is
                    // deferred off the current update to avoid mutating published state mid-body.
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { updateColumns(geo.size.width) }
                                .onChange(of: geo.size.width) { updateColumns($0) }
                        })
                    // onReceive rather than onChange: the two-parameter onChange is macOS 14+ and
                    // this app deploys to 13.0.
                    .onReceive(viewModel.$selection) { new in
                        guard let new else { return }
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(new, anchor: .center)
                        }
                    }
                }
            }
        }
        // maxWidth/maxHeight, not minWidth: a minimum here lets the content demand more room than
        // the window has and overflow it. The floor belongs on the window (`window.minSize`).
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        // Focus is owned by the view model (the key handler is in AppKit), so mirror it in both
        // directions: model -> FocusState to honour Tab, and back so clicking into an editor
        // updates what ⌘Return will act on.
        .onReceive(viewModel.$focusedCard) { focusedCard = $0 }
        // And back, so clicking straight into an editor (rather than tabbing into it) still tells
        // the model which note ⌘Return should act on. The single-parameter onChange is deprecated
        // in macOS 14 but is the only form available at this app's 13.0 deployment target.
        .onChange(of: focusedCard) { newValue in
            if viewModel.focusedCard != newValue { viewModel.focusedCard = newValue }
        }
    }

    private func updateColumns(_ width: CGFloat) {
        guard width > 0 else { return }
        let count = ProjectOverviewViewModel.columns(fittingWidth: width)
        guard viewModel.columnCount != count else { return }
        DispatchQueue.main.async { viewModel.columnCount = count }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Project Overview")
                .font(.system(size: 15, weight: .semibold))

            Text("\(viewModel.cards.count) terminal\(viewModel.cards.count == 1 ? "" : "s")")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            Spacer()

            // A paste that half-worked (a clip too large to keep, an unreadable file) reports here.
            // It used to fail silently, which left a VIDEO badge on something that never moved.
            if let pasteError = viewModel.pasteError {
                Label(pasteError, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            } else {
                Text("⌘V paste · ⌥←→ switch image · ⌫ remove · esc to close")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 20)
        // Leave room for the traffic lights: the titlebar is transparent and the title hidden, so
        // this row sits underneath them.
        .padding(.top, 30)
        .padding(.bottom, 12)
    }

    /// Sessions with no live tab: closed tabs, and anything stored before keys carried a project.
    ///
    /// Exists because notes and images are never deleted, so without a way back they would sit on
    /// disk forever, invisible. Clicking one adopts it into the selected tab.
    private var unattachedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
                .padding(.horizontal, 24)

            HStack(spacing: 8) {
                Text("Unattached sessions")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("\(viewModel.unattached.count)")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                Text("click to attach to the selected tab")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 24)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(viewModel.unattached) { session in
                        unattachedCard(session)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
            }
        }
    }

    private func unattachedCard(_ session: ProjectOverviewViewModel.UnattachedSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                if let attachment = session.active,
                   let image = SessionImageStore.shared.thumbnail(for: attachment) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "doc.text")
                        .font(.system(size: 18))
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: 132, height: 76)
            .clipped()
            .background(Color.black.opacity(0.18))
            .clipShape(RoundedRectangle(cornerRadius: 7))

            Text(session.label)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.head)
                .foregroundStyle(.secondary)

            HStack(spacing: 5) {
                if !session.attachments.isEmpty {
                    Text("\(session.attachments.count) img")
                }
                if !session.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("note")
                }
                Text(session.updatedAt, style: .date)
            }
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
            .lineLimit(1)
        }
        .frame(width: 132)
        .contentShape(Rectangle())
        .onTapGesture { viewModel.adopt(session) }
        .help("Attach this session's note and images to the selected tab")
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "macwindow.on.rectangle")
                .font(.system(size: 32))
                .foregroundStyle(.tertiary)
            Text("No open terminals")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
