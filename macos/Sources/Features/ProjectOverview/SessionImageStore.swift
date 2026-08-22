import AppKit
import CryptoKit
import OSLog

/// Custom fork (Slice 2/3): the filesystem side of session images.
///
/// `ProjectNoteStore` owns the JSON; this owns the pixels. Images are **sidecar files**, never
/// inlined into `projects.json` — that file has to stay small enough to `cat`.
///
/// Layout, under `~/Library/Application Support/Ghostty/`:
///
///     ProjectOverview/attachments/<noteKey>/<attachmentID>.png        the image
///     ProjectOverview/attachments/<noteKey>/<attachmentID>.thumb.png  a 320px thumbnail
///     ProjectOverview/surface-config/<noteKey>.ghostty                the watermark overlay config
///
/// Per-session subdirectories keep listings small and make "show me this session's images" a single
/// Reveal in Finder.
///
/// 🔴 **Nothing here ever deletes a user image.** There is no cleanup pass, no TTL, no orphan
/// sweep, and no "reclaim space" button — by decision, see ADR-0004. The only `remove` in this file
/// removes a JSON entry, not a file.
final class SessionImageStore {
    static let shared = SessionImageStore()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: String(describing: SessionImageStore.self))

    /// Longest edge kept for a stored image.
    ///
    /// Upstream warns that background images are **duplicated in VRAM per terminal**
    /// (`Config.zig`, `background-image`), and the renderer uploads at decoded size with no
    /// downscale hook. At RGBA8, `w * h * 4` per surface:
    ///
    ///     source                      per surface   10 tabs   10 tabs, 2 splits
    ///     Retina screen 3024x1964        23.8 MB    238 MB         476 MB
    ///     1600x1040 (this cap)            6.7 MB     67 MB         133 MB
    ///
    /// 1600 keeps the total in the tens of megabytes at his tab counts, and at ~15% opacity
    /// there is no visible detail beyond it.
    static let maxDimension: CGFloat = 1600

    /// Longest edge of the thumbnail-strip sidecar.
    static let thumbDimension: CGFloat = 320

    /// Same directory as `ProjectNoteStore.url` and `StreamColorBridge.bridgeURL`. A fixed path,
    /// not bundle-id derived, so every build of the fork sees the same images.
    static let rootURL: URL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ghostty/ProjectOverview")

    static var attachmentsURL: URL { rootURL.appendingPathComponent("attachments") }
    static var surfaceConfigURL: URL { rootURL.appendingPathComponent("surface-config") }

    /// Decoded images, keyed by path + mtime so a re-saved file is not served stale.
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 120
    }

    // MARK: - Paths

    func url(for attachment: ProjectAttachment) -> URL {
        Self.attachmentsURL.appendingPathComponent(attachment.relativePath)
    }

    func thumbURL(for attachment: ProjectAttachment) -> URL? {
        guard let thumb = attachment.thumbRelativePath else { return nil }
        return Self.attachmentsURL.appendingPathComponent(thumb)
    }

    // MARK: - Loading

    /// Load an image from disk, memoized. Returns nil if the file is missing — a missing sidecar
    /// must degrade to "no picture", never to a crash.
    func image(at url: URL) -> NSImage? {
        let mtime = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        let key = "\(url.path)#\(mtime?.timeIntervalSince1970 ?? 0)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let image = NSImage(contentsOf: url) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }

    func image(for attachment: ProjectAttachment) -> NSImage? {
        image(at: url(for: attachment))
    }

    /// The thumbnail if one was written, otherwise the full image.
    func thumbnail(for attachment: ProjectAttachment) -> NSImage? {
        if let thumb = thumbURL(for: attachment), let image = image(at: thumb) { return image }
        return image(for: attachment)
    }

    // MARK: - Ingest

    /// Pull an image off a pasteboard, normalize it and write the sidecars.
    ///
    /// Types are tried in the order that actually matters on this machine: ⌃⇧⌘4 puts both PNG and
    /// TIFF on the pasteboard, browsers put JPEG, Finder puts a file URL. `.string`/`.html` are
    /// deliberately **not** read — a pasted URL must never trigger a silent network fetch.
    func ingest(from pasteboard: NSPasteboard, noteKey: String) -> ProjectAttachment? {
        guard let image = Self.readImage(from: pasteboard) else { return nil }
        return store(image: image, noteKey: noteKey)
    }

    /// Ingest an image already in hand (drag & drop, file picker).
    func ingest(image: NSImage, noteKey: String) -> ProjectAttachment? {
        store(image: image, noteKey: noteKey)
    }

    static func pasteboardHasImage(_ pasteboard: NSPasteboard) -> Bool {
        readImage(from: pasteboard) != nil
    }

    private static func readImage(from pasteboard: NSPasteboard) -> NSImage? {
        let jpeg = NSPasteboard.PasteboardType("public.jpeg")
        for type in [NSPasteboard.PasteboardType.png, jpeg, NSPasteboard.PasteboardType.tiff] {
            if let data = pasteboard.data(forType: type), let image = NSImage(data: data) {
                return image
            }
        }

        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingContentsConformToTypes: NSImage.imageTypes
        ]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
           let url = urls.first,
           let image = NSImage(contentsOf: url) {
            return image
        }

        // Last resort: an app that only offers a promise.
        return NSImage(pasteboard: pasteboard)
    }

    private func store(image: NSImage, noteKey: String) -> ProjectAttachment? {
        guard let full = Self.pngData(from: image, maxDimension: Self.maxDimension) else {
            Self.logger.error("could not encode pasted image to PNG")
            return nil
        }

        let id = UUID()
        let dir = Self.attachmentsURL.appendingPathComponent(noteKey)
        let relative = "\(noteKey)/\(id.uuidString).png"
        let thumbRelative = "\(noteKey)/\(id.uuidString).thumb.png"

        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // .atomic: a crash mid-write must not leave a truncated PNG behind a valid JSON entry.
            try full.data.write(to: Self.attachmentsURL.appendingPathComponent(relative), options: .atomic)
        } catch {
            Self.logger.error("failed writing session image: \(error, privacy: .public)")
            return nil
        }

        var wroteThumb = false
        if let thumb = Self.pngData(from: image, maxDimension: Self.thumbDimension) {
            do {
                try thumb.data.write(to: Self.attachmentsURL.appendingPathComponent(thumbRelative), options: .atomic)
                wroteThumb = true
            } catch {
                // A missing thumbnail is cosmetic: the card falls back to the full image.
                Self.logger.warning("failed writing thumbnail: \(error, privacy: .public)")
            }
        }

        return ProjectAttachment(
            id: id,
            kind: .image,
            relativePath: relative,
            createdAt: Date(),
            durationMs: nil,
            caption: nil,
            width: full.width,
            height: full.height,
            thumbRelativePath: wroteThumb ? thumbRelative : nil)
    }

    /// Re-encode to PNG, downscaling so the longest edge is at most `maxDimension`.
    ///
    /// Dimensions come from the bitmap rep's `pixelsWide`/`pixelsHigh`, **not** `NSImage.size`,
    /// which is in points and reports half the truth for a Retina screenshot.
    private static func pngData(from image: NSImage, maxDimension: CGFloat) -> (data: Data, width: Int, height: Int)? {
        let reps = image.representations.compactMap { $0 as? NSBitmapImageRep }
        let sourceWidth = CGFloat(reps.map(\.pixelsWide).max() ?? Int(image.size.width))
        let sourceHeight = CGFloat(reps.map(\.pixelsHigh).max() ?? Int(image.size.height))
        guard sourceWidth > 0, sourceHeight > 0 else { return nil }

        let scale = min(1, maxDimension / max(sourceWidth, sourceHeight))
        let width = Int((sourceWidth * scale).rounded())
        let height = Int((sourceHeight * scale).rounded())
        guard width > 0, height > 0 else { return nil }

        guard let target = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0)
        else { return nil }
        target.size = NSSize(width: width, height: height)

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let context = NSGraphicsContext(bitmapImageRep: target) else { return nil }
        NSGraphicsContext.current = context
        // .high, so downscaled UI text degrades gracefully instead of aliasing into mush.
        context.imageInterpolation = .high
        image.draw(
            in: NSRect(x: 0, y: 0, width: width, height: height),
            from: .zero,
            operation: .copy,
            fraction: 1.0)
        context.flushGraphics()

        guard let data = target.representation(using: .png, properties: [:]) else { return nil }
        return (data, width, height)
    }
}
