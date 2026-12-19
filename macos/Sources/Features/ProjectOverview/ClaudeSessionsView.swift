import SwiftUI

/// Custom fork (Slice 8): the Claude Sessions list. A search field, then one section per day,
/// newest first, each row carrying enough of the conversation to recognise it without opening it.
struct ClaudeSessionsView: View {
    @EnvironmentObject private var viewModel: ClaudeSessionsViewModel

    var body: some View {
        VStack(spacing: 0) {
            header
            if let notice = viewModel.notice {
                Text(notice)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            Divider()
            ClaudeSessionsQuery(query: $viewModel.query) { event in
                switch event {
                case .exit: ClaudeSessionsController.shared.hide()
                case .submit: viewModel.resumeSelected(in: .newTab)
                case .move(.up): viewModel.moveSelection(by: -1)
                case .move(.down): viewModel.moveSelection(by: 1)
                case .move: break
                }
            }
            Divider()
            list
            Divider()
            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { viewModel.refresh() }
    }

    // MARK: - Chrome

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Claude Sessions")
                .font(.system(size: 15, weight: .semibold))
            Text(countLabel)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer()
            openFavoritesButton
            filterPicker
        }
        // Leaves room for the traffic lights, which sit over the content with .fullSizeContentView.
        .padding(.leading, 78)
        .padding(.trailing, 16)
        .padding(.vertical, 12)
    }

    /// One click: every starred conversation that is not already running, each in its own tab,
    /// already resumed. Same as ⌘⇧L from anywhere in the app.
    @ViewBuilder
    private var openFavoritesButton: some View {
        let count = viewModel.favoritesToOpenCount
        if !viewModel.favorites.isEmpty {
            Button {
                viewModel.openFavorites()
            } label: {
                Text(count == 0 ? "★ All favourites open" : "★ Open \(count) favourite\(count == 1 ? "" : "s")")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.yellow)
            .controlSize(.small)
            .disabled(count == 0)
            .help("Open every starred conversation in its own tab, ready to type into (⌘⇧L). Running ones are skipped.")
        }
    }

    /// Mine = coloured or recent. The coloured conversations are the ones he marked as important,
    /// the recent ones are what he was just doing; the other hundred are archive.
    private var filterPicker: some View {
        Picker("Show", selection: $viewModel.filter) {
            ForEach(ClaudeSessionsViewModel.Filter.allCases) { filter in
                Text(filter.title).tag(filter)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .controlSize(.small)
        .help("Mine: coloured, or used in the last 3 days. Search always looks through all of them.")
    }

    private var countLabel: String {
        let shown = viewModel.visibleSessions.count
        if shown == viewModel.totalCount {
            return shown == 1 ? "1 conversation" : "\(shown) conversations"
        }
        return "\(shown) of \(viewModel.totalCount)"
    }

    private var footer: some View {
        HStack(spacing: 14) {
            hint("↩", "new tab")
            hint("⌘↩", "new window")
            hint("⌥↩", "this tab")
            hint("⌘C", "copy command")
            hint("⌘S", "star")
            hint("esc", "close")
            Spacer()
            openCheckedButton
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    /// Opens every ticked conversation as a tab of one new window. Only shown once something is
    /// ticked, so the footer stays quiet for the usual one-at-a-time resume.
    @ViewBuilder
    private var openCheckedButton: some View {
        if !viewModel.checkedIDs.isEmpty {
            let count = viewModel.checkedToOpen.count
            Button("Clear") { viewModel.checkedIDs = [] }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
            Button {
                viewModel.openCheckedInNewWindow()
            } label: {
                Text(count == 1 ? "Open 1 in new window" : "Open \(count) in new window")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(count == 0)
            .help("Each ticked conversation becomes a tab of one new window. LIVE ones are skipped.")
        }
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(nsColor: .quaternaryLabelColor)))
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - The list

    @ViewBuilder
    private var list: some View {
        if viewModel.sections.isEmpty {
            VStack(spacing: 6) {
                Text(viewModel.totalCount == 0
                     ? "No Claude Code conversations on disk"
                     : viewModel.filter == .colored && viewModel.query.isEmpty
                     ? "No coloured conversations yet. Colour a tab running claude."
                     : viewModel.query.isEmpty
                     ? "Nothing recent or coloured. Switch to All."
                     : "No conversation matches “\(viewModel.query)”")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                if viewModel.totalCount == 0 {
                    Text("Transcripts live in ~/.claude/projects")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(viewModel.sections) { section in
                            SwiftUI.Section {
                                ForEach(section.sessions) { session in
                                    ClaudeSessionRow(
                                        session: session,
                                        isSelected: viewModel.selectedID == session.id,
                                        isLive: viewModel.liveIDs.contains(session.id),
                                        liveWhere: viewModel.liveLocations[session.id]?.label,
                                        isChecked: viewModel.checkedIDs.contains(session.id),
                                        tabColor: viewModel.colors[session.id],
                                        onToggleCheck: { viewModel.toggleChecked(session.id) },
                                        isFavorite: viewModel.favorites.contains(session.id),
                                        customName: viewModel.names[session.id],
                                        onToggleFavorite: { viewModel.toggleFavorite(session.id) })
                                    .id(session.id)
                                    .contextMenu {
                                        Button("Rename…") {
                                            ClaudeSessionNames.shared.promptRename(session.id, current: session.title)
                                        }
                                        if viewModel.names[session.id] != nil {
                                            Button("Remove My Name") { ClaudeSessionNames.shared.set(session.id, to: "") }
                                        }
                                        Divider()
                                        Button(viewModel.favorites.contains(session.id)
                                               ? "Remove from Favourites" : "Add to Favourites") {
                                            viewModel.toggleFavorite(session.id)
                                        }
                                    }
                                    .onTapGesture(count: 2) {
                                        viewModel.selectedID = session.id
                                        viewModel.resumeSelected(in: .newTab)
                                    }
                                    .onTapGesture {
                                        viewModel.selectedID = session.id
                                    }
                                }
                            } header: {
                                sectionHeader(section.title)
                            }
                        }
                    }
                    .padding(.bottom, 8)
                }
                .onChange(of: viewModel.selectedID) { id in
                    guard let id else { return }
                    withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(id) }
                }
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .windowBackgroundColor))
    }
}

// MARK: - A row

/// One conversation: what it was called, when it was last touched, where it ran, and the last thing
/// each side said. The last two lines are what make a row recognisable — a title alone is often
/// ambiguous between two sessions on the same subject.
struct ClaudeSessionRow: View {
    let session: ClaudeTranscriptSummary
    let isSelected: Bool
    let isLive: Bool
    /// "Terminal · ttys000" — LIVE alone does not say where, and "where" is usually another app.
    var liveWhere: String?
    var isChecked: Bool = false
    /// Custom fork (Slice 9): the colour of the tab this conversation last ran in, if he gave it one.
    var tabColor: TerminalTabColor?
    var onToggleCheck: (() -> Void)?
    var isFavorite: Bool = false
    /// His own name for it (right-click → Rename…); Claude's title then shows dimmed after it.
    var customName: String?
    var onToggleFavorite: (() -> Void)?

    private var swatch: Color? { tabColor?.displayColor.map { Color(nsColor: $0) } }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if let onToggleCheck {
                Button(action: onToggleCheck) {
                    Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15))
                        .foregroundStyle(isChecked ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .disabled(isLive)
                .opacity(isLive ? 0.3 : 1)
                .help(isLive ? "Running in \(liveWhere ?? "another terminal")" : "Tick to open with others in a new window")
            }
            details
            if let onToggleFavorite {
                Button(action: onToggleFavorite) {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .font(.system(size: 14))
                        .foregroundStyle(isFavorite ? Color.yellow : Color.secondary.opacity(0.5))
                }
                .buttonStyle(.plain)
                .help(isFavorite ? "Favourite: opens with ⌘⇧L. Click to remove." : "Star: open it with ⌘⇧L")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack(alignment: .leading) {
                // The tab's colour, as a soft wash plus a solid bar on the left — the same two marks
                // the tab bar itself uses, so the row reads as "that tab".
                if let swatch {
                    RoundedRectangle(cornerRadius: 6).fill(swatch.opacity(0.12))
                    RoundedRectangle(cornerRadius: 2).fill(swatch).frame(width: 4)
                }
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? Color.accentColor.opacity(0.18) : .clear)
            }
            .padding(.horizontal, 8))
        .contentShape(Rectangle())
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                if let swatch {
                    Circle().fill(swatch).frame(width: 8, height: 8)
                }
                Text(customName ?? session.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .help(customName == nil ? "Right-click → Rename… to give it your own name" : "Claude's title: \(session.title)")
                if customName != nil {
                    Text(session.title)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if isLive {
                    livePill
                    if let liveWhere {
                        Text(liveWhere)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text(Self.time(of: session.lastActivity))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Text(ClaudeSessionsViewModel.relativeTime(from: session.lastActivity, to: Date()))
                dot
                Text((session.resumeDirectory ?? "unknown folder").abbreviatedPath)
                    .lineLimit(1)
                    .truncationMode(.head)
                if let branch = session.gitBranch, !branch.isEmpty, branch != "HEAD" {
                    dot
                    Text(branch)
                }
                if let cost = session.costUSD {
                    dot
                    Text(String(format: "$%.2f", cost))
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)

            if let prompt = session.lastPrompt {
                exchange(speaker: "You", text: prompt, emphasis: .secondary)
            }
            if let reply = session.lastAssistantText {
                exchange(speaker: "Claude", text: reply, emphasis: .tertiary)
            }
        }
    }

    private var livePill: some View {
        Text("LIVE")
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.green))
    }

    private var dot: some View {
        Text("·").foregroundStyle(.quaternary)
    }

    private func exchange(speaker: String, text: String, emphasis: HierarchicalShapeStyle) -> some View {
        HStack(alignment: .top, spacing: 5) {
            Text("\(speaker):")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
            Text(Self.oneLine(text))
                .font(.system(size: 11))
                .foregroundStyle(emphasis)
                .lineLimit(1)
        }
    }

    /// Prompts and replies are multi-line markdown; a row has one line for each.
    static func oneLine(_ text: String) -> String {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.count > 160 ? String(collapsed.prefix(159)) + "\u{2026}" : collapsed
    }

    /// 🔴 Transcripts record UTC (`…Z`); this renders in his own timezone. Without that every row
    /// would read three hours early.
    static func time(of date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - The search field

/// The query field, modelled on `CommandPaletteQuery`: arrow keys and Return have to work *while
/// the caret is in the field*, which is the hard case, and this is the pattern already proven to do
/// it at this app's deployment target.
private struct ClaudeSessionsQuery: View {
    @Binding var query: String
    var onEvent: (KeyboardEvent) -> Void
    @FocusState private var isFocused: Bool

    enum KeyboardEvent {
        case exit
        case submit
        case move(MoveCommandDirection)
    }

    var body: some View {
        ZStack {
            // Zero-sized buttons so ⌃P/⌃N move the selection too, exactly as the command palette
            // does it — a `TextField` consumes those before any handler sees them.
            Group {
                Button { onEvent(.move(.up)) } label: { Color.clear }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.init("p"), modifiers: [.control])
                Button { onEvent(.move(.down)) } label: { Color.clear }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.init("n"), modifiers: [.control])
            }
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.tertiary)
                TextField("Search titles, prompts, replies, folders…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($isFocused)
                    .onExitCommand { onEvent(.exit) }
                    .onMoveCommand { onEvent(.move($0)) }
                    .onSubmit { onEvent(.submit) }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
        }
        .onAppear {
            // The hop to the next loop is load-bearing; see the same comment in CommandPalette.
            DispatchQueue.main.async { isFocused = true }
        }
    }
}
