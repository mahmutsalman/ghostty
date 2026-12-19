import AppKit
import GhosttyKit
import SwiftUI

/// Custom fork: the panel on the right of every tab with its notes, pictures and voice. See `TabMemo`.
enum TabMemoPanel {
    static let openWidth: CGFloat = 260, stripWidth: CGFloat = 22
    /// Narrower than this the terminal needs the room itself: only the strip stays.
    static let roomNeeded: CGFloat = 760
    private static let key = "TabNotesOpen"

    @MainActor static var isOpen: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            TabSidebar.setNeedsRefresh()
        }
    }

    @MainActor static func width(in window: CGFloat) -> CGFloat { isOpen && window >= roomNeeded ? openWidth : stripWidth }

    @MainActor static func focusTerminal(of window: NSWindow?) {
        guard let surface = (window?.windowController as? BaseTerminalController)?.focusedSurface else { return }
        window?.makeFirstResponder(surface)
    }
}

@MainActor
final class TabMemoModel: ObservableObject {
    @Published private(set) var owner: TabMemoOwner
    @Published private(set) var folder: String?
    @Published private(set) var memo: TabMemo?
    @Published private(set) var previous: String?
    @Published private(set) var title = ""
    @Published private(set) var problem: String?

    private(set) weak var window: TerminalWindow?
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?

    init(window: TerminalWindow) {
        self.window = window
        owner = TabMemoStore.owner(of: window)
        for name in [TabSidebar.refreshNotification, TabMemoStore.changed] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.refresh() } }
            })
        }
        // `claude` starting or ending in the tab he looks at has no event of its own.
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let window = self.window, window.isVisible else { return }
                self.refresh()
            }
        }
        refresh()
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        timer?.invalidate()
    }

    func refresh() {
        guard let window else { return }
        let store = TabMemoStore.shared
        let owner = TabMemoStore.owner(of: window), folder = store.folder(for: owner)
        if owner != self.owner { self.owner = owner }
        if folder != self.folder { self.folder = folder }
        let memo = folder.flatMap { store.index.memos[$0] }
        if memo != self.memo { self.memo = memo }
        let previous = store.previousFolder(for: owner)
        if previous != self.previous { self.previous = previous }
        let title = TabSidebarModel.title(of: window)
        if title != self.title { self.title = title }
        if store.problem != problem { problem = store.problem }
    }

    /// 🔴 Everything goes to the owner he SEES, not to whoever is in the tab a moment later.
    func type(_ text: String) {
        TabMemoStore.shared.setText(text, for: owner, title: title)
        refresh()
    }

    @discardableResult
    func addImages(from pasteboard: NSPasteboard) -> Bool {
        defer { refresh() }
        return TabMemoStore.shared.addImages(from: pasteboard, for: owner, title: title)
    }

    func record() { TabMemoVoice.shared.record(for: owner, title: title) }

    func takeAlong() {
        guard let previous else { return }
        TabMemoStore.shared.carry(previous, to: owner)
    }

    func showInFinder() {
        guard let folder else { return }
        NSWorkspace.shared.activateFileViewerSelecting([TabMemoStore.shared.url(folder, "card.json")])
    }
}

struct TabMemoView: View {
    @ObservedObject var model: TabMemoModel
    @ObservedObject private var voice = TabMemoVoice.shared

    var body: some View {
        GeometryReader { geo in
            if geo.size.width < 60 { strip } else { panel(geo.size.height) }
        }
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.92))
        .overlay(alignment: .leading) { Color.primary.opacity(0.12).frame(width: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("TabNotes")
    }

    private var strip: some View {
        Button { TabMemoPanel.isOpen = true } label: {
            VStack(spacing: 6) {
                Image(systemName: "note.text").font(.system(size: 12))
                if model.memo?.isEmpty == false { Circle().fill(Color.accentColor).frame(width: 6, height: 6) }
                if voice.recording != nil { Circle().fill(Color.red).frame(width: 6, height: 6) }
                Spacer()
            }
            .padding(.top, 9).frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show this tab's notes (⌘⇧N). They need a window at least \(Int(TabMemoPanel.roomNeeded)) points wide.")
    }

    private func panel(_ height: CGFloat) -> some View {
        let items = model.memo?.shown ?? []
        let pictures = items.filter { $0.kind == .image }, voices = items.filter { $0.kind == .voice }
        return VStack(alignment: .leading, spacing: 8) {
            header
            if let text = model.problem ?? voice.problem { warning(text) }
            if model.previous != nil {
                Button("Use the notes from before this conversation", action: model.takeAlong)
                    .controlSize(.small).help("This tab has a new conversation. Both will show the same notes.")
            }
            TabMemoText(text: model.memo?.text ?? "", card: model.folder ?? "", onType: model.type, onImages: model.addImages)
                .overlay(alignment: .topLeading) {
                    if (model.memo?.text ?? "").isEmpty {
                        Text("What is this tab about?\nType, or paste a picture (⌘V).")
                            .font(.system(size: 13)).foregroundStyle(.tertiary).padding(.leading, 9).padding(.top, 7).allowsHitTesting(false)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.05)))
            if let folder = model.folder, !items.isEmpty {
                let rows = CGFloat((pictures.count + 1) / 2) * 90 + CGFloat(voices.count) * 34
                ScrollView(.vertical) {
                    VStack(spacing: 6) {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], spacing: 6) {
                            ForEach(pictures) { TabMemoPicture(folder: folder, item: $0) }
                        }
                        ForEach(voices) { voiceRow(folder, $0) }
                    }
                }
                .frame(height: min(rows, height * 0.55))
            }
            footer
        }
        .padding(10)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(model.title).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.tail).help(model.title)
            Spacer(minLength: 0)
            Menu {
                Button("Show in Finder", action: model.showInFinder).disabled(model.folder == nil)
                let hidden = (model.memo?.items.count ?? 0) - (model.memo?.shown.count ?? 0)
                Button("Bring Back Removed (\(hidden))") { model.folder.map(TabMemoStore.shared.bringBackRemoved) }.disabled(hidden == 0)
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            Button { TabMemoPanel.isOpen = false } label: { Image(systemName: "sidebar.right") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Hide the notes of all tabs (⌘⇧N)")
        }
    }

    private func warning(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            if voice.microphoneIsOff { Button("Open Microphone Settings", action: voice.openMicrophoneSettings).controlSize(.small) }
        }
    }

    private func voiceRow(_ folder: String, _ item: TabMemo.Item) -> some View {
        let now = voice.recording?.item == item.id, playing = voice.playing == item.id
        return HStack(spacing: 8) {
            Button { voice.togglePlaying(folder, item, in: model.window) } label: {
                Image(systemName: playing ? "stop.fill" : "play.fill").frame(width: 16)
            }
            .buttonStyle(.plain).disabled(now).accessibilityLabel(playing ? "Stop voice note" : "Play voice note")
            Text(now ? "Recording…" : Self.length(item.seconds)).font(.system(size: 12, weight: .medium)).monospacedDigit()
            Spacer(minLength: 0)
            Text(item.addedAt.formatted(.dateTime.day().month(.abbreviated).hour().minute())).font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 9).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6).fill(playing ? Color.accentColor.opacity(0.3) : Color.primary.opacity(0.07)))
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([TabMemoStore.shared.url(folder, item.file)]) }
            Button("Remove From Notes") { TabMemoStore.shared.remove(folder, item.id) }.disabled(now)
        }
    }

    @ViewBuilder private var footer: some View {
        if let recording = voice.recording {
            Button(action: voice.stopRecording) {
                HStack(spacing: 8) {
                    Image(systemName: "stop.circle.fill").foregroundStyle(.red)
                    Text(recording.folder == model.folder ? "Stop" : "Stop (another tab's note)").font(.system(size: 12, weight: .medium))
                    Text(Self.length(voice.seconds)).monospacedDigit().font(.system(size: 12))
                    GeometryReader { g in
                        Capsule().fill(Color.red.opacity(0.7)).frame(width: max(3, g.size.width * voice.level), height: 5).frame(maxHeight: .infinity)
                    }
                }
                .padding(.horizontal, 9).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.red.opacity(0.15))).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            HStack(spacing: 6) {
                button("mic.fill", "Record", model.record)
                button("photo", "Paste Picture") { if !model.addImages(from: .general) { NSSound.beep() } }
            }
        }
    }

    private func button(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(name, systemImage: symbol).font(.system(size: 11, weight: .medium)).lineLimit(1)
                .frame(maxWidth: .infinity).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.08))).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func length(_ seconds: Double?) -> String {
        guard let seconds else { return "Voice note" }
        return String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }
}

/// A small picture; a click shows it big.
private struct TabMemoPicture: View {
    let folder: String
    let item: TabMemo.Item
    @State private var big = false

    var body: some View {
        let url = TabMemoStore.shared.url(folder, item.file)
        Button { big = true } label: {
            Color.primary.opacity(0.06)
                .overlay {
                    if let image = TabMemoStore.shared.thumbnail(folder, item) {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary).help("The file is missing: \(item.file)")
                    }
                }
                .frame(height: 84).clipShape(RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("Picture")
        .popover(isPresented: $big, arrowEdge: .leading) {
            if let image = NSImage(contentsOf: url), image.size.width > 0 {
                let scale = min(1, 900 / image.size.width, 640 / image.size.height)
                Image(nsImage: image).resizable().frame(width: image.size.width * scale, height: image.size.height * scale)
                    .onTapGesture { big = false }
            }
        }
        .contextMenu {
            Button("Copy Picture") {
                guard let image = NSImage(contentsOf: url) else { return NSSound.beep() }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([image])
            }
            Button("Open in Preview") { NSWorkspace.shared.open(url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Divider()
            Button("Remove From Notes") { TabMemoStore.shared.remove(folder, item.id) }
        }
    }
}

/// Plain text that also takes pictures (⌘V). Esc gives the keyboard back to the terminal.
private struct TabMemoText: NSViewRepresentable {
    let text: String
    /// Whose text this is: another card replaces everything, the same card never moves his cursor.
    let card: String
    let onType: (String) -> Void
    let onImages: (NSPasteboard) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let view = TabMemoTextView(usingTextLayoutManager: false)
        view.isRichText = false
        view.allowsUndo = true
        view.font = .systemFont(ofSize: 13)
        view.textColor = .labelColor
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 4, height: 7)
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.delegate = context.coordinator
        view.setAccessibilityIdentifier("TabNotesText")
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? TabMemoTextView else { return }
        context.coordinator.onType = onType
        view.onImages = onImages
        guard view.string != text, !view.hasMarkedText() else { return }
        view.string = text
        view.undoManager?.removeAllActions(withTarget: view)          // ⌘Z must not bring another tab's text here
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var onType: (String) -> Void = { _ in }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, !view.hasMarkedText() else { return }
            onType(view.string)
        }
    }
}

final class TabMemoTextView: NSTextView {
    var onImages: (NSPasteboard) -> Bool = { _ in false }

    override func paste(_ sender: Any?) {
        if !onImages(.general) { pasteAsPlainText(sender) }
    }

    /// AppKit switches Paste off when there is only a picture to paste.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), TabMemoStore.hasImages(.general) { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "v" {
            paste(nil)
            return true
        }
        if window?.firstResponder === self, switchesTab(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// The terminal only hears its own shortcuts while it has the keyboard. Going to another tab must work from here too:
    /// ⌘1–9, ⌘⇧← →, ⌘⇧[ ] and ⌃Tab, as they are set in his config. Only these: ⌘K here must not clear the terminal.
    private static let digits: Set<UInt16> = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    private static let sideways: Set<UInt16> = [123, 124, 33, 30]

    private func switchesTab(_ event: NSEvent) -> Bool {
        let held = event.modifierFlags.intersection([.command, .shift, .control, .option])
        guard held == .command && Self.digits.contains(event.keyCode)
                || held == [.command, .shift] && Self.sideways.contains(event.keyCode)
                || held.subtracting(.shift) == .control && event.keyCode == 48,
              let surface = (window?.windowController as? BaseTerminalController)?.focusedSurface,
              let model = surface.surfaceModel, let core = surface.surface else { return false }
        var key = event.ghosttyKeyEvent(GHOSTTY_ACTION_PRESS)
        // 🔴 Not `surface.keyDown`: that goes through AppKit's text input, which typed the ⌃Tab into his notes.
        return (event.characters ?? "").withCString { text in
            key.text = text
            guard model.keyIsBinding(key) != nil else { return false }
            return ghostty_surface_key(core, key)
        }
    }

    override func keyDown(with event: NSEvent) {
        if switchesTab(event) { return }                              // ⌃Tab comes here, not as a key equivalent
        if event.keyCode == 53, !hasMarkedText() { TabMemoPanel.focusTerminal(of: window) } else { super.keyDown(with: event) }
    }

    // A picture dropped on the text goes to the panel around it, instead of its path landing in the text.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        TabMemoStore.hasImages(sender.draggingPasteboard) ? .copy : super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        TabMemoStore.hasImages(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onImages(sender.draggingPasteboard) || super.performDragOperation(sender)
    }
}

/// Takes pictures dropped anywhere on the panel.
final class TabMemoHost: NSHostingView<TabMemoView> {
    private let model: TabMemoModel

    init(model: TabMemoModel) {
        self.model = model
        super.init(rootView: TabMemoView(model: model))
        registerForDraggedTypes([.fileURL, .png, .tiff])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @available(*, unavailable) required init(rootView: TabMemoView) { fatalError("init(rootView:) has not been implemented") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        TabMemoStore.hasImages(sender.draggingPasteboard) ? .copy : []
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { model.addImages(from: sender.draggingPasteboard) }
}
