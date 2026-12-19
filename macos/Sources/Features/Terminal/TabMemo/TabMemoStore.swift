import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Custom fork: the memos on disk, `TabNotes/<day name id>/` with `card.json`, the pictures and the recordings side by side.
/// Which tab shows which folder is decided by `TabMemoIndex`.
@MainActor
final class TabMemoStore {
    static let shared = TabMemoStore()
    static let root = KinesinFiles.file("TabNotes")
    static let changed = Notification.Name("com.ghostty.custom.tabMemoChanged")

    private(set) var index = TabMemoIndex()
    /// Said in the panel until it is solved: what he typed is not on the disk yet.
    var problem: String? { refused ?? unsaved }
    private var unsaved: String?
    /// A picture that could not be written. Stays until the next one works.
    private var refused: String?

    private var dirty = Set<String>()
    private var saving: DispatchWorkItem?
    private let disk = DispatchQueue(label: "com.ghostty.custom.tabMemo")
    private let thumbnails = NSCache<NSString, NSImage>()

    private init() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            let card = folder.appendingPathComponent("card.json")
            guard DurableFile.exists(card) else { continue }
            if let (memo, _) = DurableFile.read(card, decode: { try Self.decoder.decode(TabMemo.self, from: $0) }) {
                index.memos[folder.lastPathComponent] = memo
            } else {
                // Left alone: never written over, so it can still be repaired by hand.
                ClaudeTabSnapshot.shared.trace("🔴 tab notes: \(folder.lastPathComponent)/card.json is unreadable")
            }
        }
    }

    // MARK: Whose

    static func owner(of window: TerminalWindow) -> TabMemoOwner {
        let tab = ClaudeTabSnapshot.tabKey(of: window), queue = ClaudeResumeQueue.shared
        let running = ClaudeSessionRegistry.shared.runningEntry(in: window)?.sessionID
        let coming = queue.conversation(for: window)
        let last = running == nil && coming == nil ? ProjectNoteStore.shared.note(for: tab).claudeSessions.first?.id : nil
        let elsewhere = last.map { id in
            ClaudeSessionRegistry.shared.runningSessionIDs().contains(id) || queue.window(bringing: id).map { $0 !== window } ?? false
        } ?? false
        return TabMemoOwner(tab: tab, running: running, coming: coming, last: last, lastIsElsewhere: elsewhere)
    }

    /// The folder of this tab, if it has one. A conversation that started in a tab with notes gets them here.
    func folder(for owner: TabMemoOwner) -> String? {
        if let adopted = index.adopt(owner) { touched(adopted, edited: false) }
        return index.folder(for: owner)
    }

    /// The notes of the conversation this tab had before the one it has now (`/clear`), when the new one has none.
    func previousFolder(for owner: TabMemoOwner) -> String? {
        guard let now = owner.conversation, index.folder(for: owner) == nil else { return nil }
        return ProjectNoteStore.shared.note(for: owner.tab).claudeSessions.lazy.filter { $0.id != now }.compactMap { before in
            self.index.memos.first { $0.value.conversations.contains(before.id) && !$0.value.isEmpty }?.key
        }.first
    }

    func carry(_ folder: String, to owner: TabMemoOwner) {
        index.carry(folder, to: owner)
        touched(folder)
    }

    func url(_ folder: String, _ file: String = "") -> URL {
        let folder = Self.root.appendingPathComponent(folder, isDirectory: true)
        return file.isEmpty ? folder : folder.appendingPathComponent(file)
    }

    // MARK: Changing

    /// The folder appears with the first thing he puts in, never for a tab he only looked at.
    private func make(for owner: TabMemoOwner, title: String?) -> String {
        if let folder = folder(for: owner) { return folder }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let name = TabMemoIndex.folderName(title: title, owner: owner, day: day.string(from: Date())) {
            index.memos[$0] != nil || FileManager.default.fileExists(atPath: url($0).path)
        }
        index.memos[name] = TabMemo(
            conversations: owner.conversation.map { [$0] } ?? [], tab: owner.tab, title: title, createdAt: Date(), updatedAt: Date())
        return name
    }

    func setText(_ text: String, for owner: TabMemoOwner, title: String?) {
        let old = folder(for: owner).flatMap { index.memos[$0]?.text } ?? ""
        guard text != old else { return }
        let folder = make(for: owner, title: title)
        index.memos[folder]?.text = text
        touched(folder)
    }

    /// Returns false when there is no picture on this pasteboard.
    @discardableResult
    func addImages(from pasteboard: NSPasteboard, for owner: TabMemoOwner, title: String?) -> Bool {
        let images = Self.images(on: pasteboard)
        guard !images.isEmpty else { return false }
        let folder = make(for: owner, title: title)
        refused = nil
        for (data, ending) in images {
            let id = UUID(), file = "image-\(id.uuidString.prefix(8)).\(ending)"
            do {
                try DurableFile.write(data, to: url(folder, file))           // the picture first, then the line that names it
                index.memos[folder]?.items.append(.init(id: id, kind: .image, file: file, addedAt: Date()))
            } catch { refused = "The picture was not saved: \(error.localizedDescription)" }
        }
        touched(folder)
        saveNow()
        return true
    }

    /// A recording is named in the card before it starts, so a crash in the middle leaves it findable.
    func beginVoice(for owner: TabMemoOwner, title: String?) throws -> (folder: String, item: TabMemo.Item) {
        let folder = make(for: owner, title: title), id = UUID()
        try FileManager.default.createDirectory(at: url(folder), withIntermediateDirectories: true)
        let item = TabMemo.Item(id: id, kind: .voice, file: "voice-\(id.uuidString.prefix(8)).caf", addedAt: Date())
        index.memos[folder]?.items.append(item)
        touched(folder)
        saveNow()
        return (folder, item)
    }

    func endVoice(_ folder: String, _ id: UUID, seconds: Double) {
        change(folder, id) { $0.seconds = seconds }
    }

    func remove(_ folder: String, _ id: UUID) { change(folder, id) { $0.removedAt = Date() } }

    func bringBackRemoved(_ folder: String) {
        for item in index.memos[folder]?.items ?? [] where item.removedAt != nil { change(folder, item.id) { $0.removedAt = nil } }
    }

    private func change(_ folder: String, _ id: UUID, _ edit: (inout TabMemo.Item) -> Void) {
        guard let i = index.memos[folder]?.items.firstIndex(where: { $0.id == id }) else { return }
        edit(&index.memos[folder]!.items[i])
        touched(folder)
        saveNow()
    }

    // MARK: Pictures

    private static func images(on pasteboard: NSPasteboard) -> [(Data, String)] {
        let files = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let pictures = files.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
        if !files.isEmpty {
            return pictures.compactMap { file in (try? Data(contentsOf: file)).map { ($0, file.pathExtension.lowercased()) } }
        }
        // Text with a picture of itself beside it (Word, Excel): he means the text.
        if pasteboard.string(forType: .string)?.isEmpty == false { return [] }
        if let png = pasteboard.data(forType: .png) { return [(png, "png")] }
        if let jpeg = pasteboard.data(forType: .init("public.jpeg")) { return [(jpeg, "jpg")] }
        if let tiff = pasteboard.data(forType: .tiff), let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            return [(png, "png")]
        }
        return []
    }

    static func hasImages(_ pasteboard: NSPasteboard) -> Bool {
        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
            return files.contains { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
        }
        return pasteboard.string(forType: .string)?.isEmpty != false && pasteboard.availableType(from: [.png, .tiff, .init("public.jpeg")]) != nil
    }

    /// Decoded small: a full screenshot for each of 15 tabs would be hundreds of megabytes.
    func thumbnail(_ folder: String, _ item: TabMemo.Item) -> NSImage? {
        let url = url(folder, item.file), key = url.path as NSString
        if let hit = thumbnails.object(forKey: key) { return hit }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 520,
              ] as CFDictionary) else { return nil }
        let image = NSImage(cgImage: small, size: .zero)
        thumbnails.setObject(image, forKey: key)
        return image
    }

    // MARK: Disk

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func touched(_ folder: String, edited: Bool = true) {
        if edited { index.memos[folder]?.updatedAt = Date() }
        dirty.insert(folder)
        saveSoon(0.5)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private func saveSoon(_ delay: TimeInterval) {
        guard saving == nil else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.saveNow() } }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Written beside the main thread: waiting for the disk must not be felt while he types.
    private func saveNow() {
        saving?.cancel()
        saving = nil
        let batch = dirty.compactMap { folder in index.memos[folder].map { (folder, $0) } }
        dirty = []
        for (folder, memo) in batch {
            let card = url(folder, "card.json")
            disk.async {
                let result = Result { try DurableFile.write(Self.encoder.encode(memo), to: card) }
                DispatchQueue.main.async { MainActor.assumeIsolated { self.written(folder, result) } }
            }
        }
    }

    private func written(_ folder: String, _ result: Result<Void, Error>) {
        switch result {
        case .success:
            guard unsaved != nil, dirty.isEmpty else { return }
            unsaved = nil
            NotificationCenter.default.post(name: Self.changed, object: nil)
        case .failure(let error):
            dirty.insert(folder)
            fail(error)
            saveSoon(5)
        }
    }

    private func fail(_ error: Error) {
        unsaved = "Not saved yet: \(error.localizedDescription)"
        ClaudeTabSnapshot.shared.trace("🔴 tab notes: \(error.localizedDescription)")
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// Quitting: on the disk before the app is gone.
    func flush() {
        saveNow()
        disk.sync {}
    }
}
