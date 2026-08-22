import AVFoundation
import AppKit
import CryptoKit
import OSLog
import UniformTypeIdentifiers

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
extension Notification.Name {
    /// Posted (object: the note key) when a video finishes transcoding and can finally play.
    static let sessionMediaReady = Notification.Name("com.ghostty.custom.sessionMediaReady")
}

final class SessionImageStore {
    static let shared = SessionImageStore()

    /// Attachment ids whose clip is still being transcoded.
    ///
    /// Read by the card so a video that is still converting says "PREPARING…" rather than
    /// "STILL ONLY" — otherwise the ten seconds after a paste look exactly like the failure mode.
    /// Mutated only on the main queue.
    private(set) var preparing: Set<UUID> = []

    func isPreparing(_ id: UUID) -> Bool { preparing.contains(id) }

    fileprivate static let logger = Logger(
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

    /// Largest original GIF/video copied into the store, in bytes.
    ///
    /// Above this the still frame is kept and the source is dropped. The cap exists because of the
    /// never-delete rule (ADR-0004): a copied file is here forever, so a dragged screen recording
    /// would quietly consume the disk with no way for the app to reclaim it.
    ///
    /// 🔴 It was 64 MB and that was too low: a phone video hit it, the attachment silently became a
    /// still wearing a VIDEO badge, and there was no way to tell from the UI why it would not play.
    /// Raised, and — more importantly — exceeding it is now *reported* rather than swallowed. A cap
    /// that fails silently is worse than no cap.
    static let maxSourceBytes = 512 * 1024 * 1024

    /// File extensions treated as motion. Everything else falls through to the still-image path.
    static let motionExtensions: [String: ProjectAttachment.Motion] = [
        "gif": .gif,
        "mp4": .video,
        "m4v": .video,
        "mov": .video,
    ]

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

    /// The original GIF/video, when one was small enough to keep. `nil` for a still, and for a
    /// source that exceeded `maxSourceBytes`.
    ///
    /// Existence is re-checked here rather than trusted from JSON: the card decides whether to
    /// build a player from this, and a player pointed at a missing file fails visibly.
    func motionURL(for attachment: ProjectAttachment) -> URL? {
        guard attachment.motion != nil, let relative = attachment.sourceRelativePath else { return nil }
        let url = Self.attachmentsURL.appendingPathComponent(relative)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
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

    /// What an ingest is working from, once the pasteboard/drop has been decoded.
    ///
    /// Motion always carries a **URL** rather than raw bytes: `AVAssetImageGenerator` needs a file
    /// on disk, and a GIF arriving as loose pasteboard data is written to a temp file so both cases
    /// converge on one path.
    private enum Source {
        case still(NSImage)
        /// `isTemporary` marks a file *we* spilled from raw pasteboard bytes and therefore own.
        /// Without it every browser-copied GIF would leave a permanent copy in the temp directory.
        case motion(kind: ProjectAttachment.Motion, url: URL, isTemporary: Bool)
    }

    /// Pull media off a pasteboard, normalize it and write the sidecars.
    ///
    /// Order matters. A **file URL is read before the bitmap types**, because copying a GIF in
    /// Finder puts *both* a file URL and a flattened TIFF on the pasteboard — reading the bitmap
    /// first would silently turn every pasted GIF into a still and there would be no symptom
    /// beyond "my GIF doesn't move".
    ///
    /// `.string`/`.html` are still deliberately never read: a pasted URL must not trigger a network
    /// fetch.
    func ingest(from pasteboard: NSPasteboard, noteKey: String) -> ProjectAttachment? {
        guard let source = Self.readSource(from: pasteboard) else { return nil }
        return store(source: source, noteKey: noteKey)
    }

    /// Ingest a file already in hand (drag & drop, file picker). Handles stills and motion alike.
    func ingest(url: URL, noteKey: String) -> ProjectAttachment? {
        guard let source = Self.source(for: url) else { return nil }
        return store(source: source, noteKey: noteKey)
    }

    /// Ingest a bitmap already in hand — a drop that offered no file, only pixels.
    func ingest(image: NSImage, noteKey: String) -> ProjectAttachment? {
        store(source: .still(image), noteKey: noteKey)
    }

    static func pasteboardHasMedia(_ pasteboard: NSPasteboard) -> Bool {
        readSource(from: pasteboard) != nil
    }

    /// Classify a file by extension.
    private static func source(for url: URL) -> Source? {
        if let kind = motionExtensions[url.pathExtension.lowercased()] {
            // Someone else's file: referenced, never deleted.
            return .motion(kind: kind, url: url, isTemporary: false)
        }
        guard let image = NSImage(contentsOf: url) else { return nil }
        return .still(image)
    }

    private static func readSource(from pasteboard: NSPasteboard) -> Source? {
        // 1. A file on disk. Read first, so motion is recognised as motion.
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            for url in urls where url.isFileURL {
                if let source = source(for: url) { return source }
            }
        }

        // 2. Raw motion bytes, for the apps that put the media itself on the pasteboard instead of
        //    a file reference -- a browser's "Copy Image" on a GIF is the common one. Spilled to a
        //    temp file so they rejoin the same path as a copied file: `AVAssetImageGenerator` needs
        //    a real file, and `CGImageSource` is happier with one.
        //
        //    Checked BEFORE the still bitmaps below, for the same reason the file URL is: a GIF on
        //    the pasteboard usually carries a flattened TIFF alongside it, and reading that first
        //    would silently turn every copied GIF into a still.
        let motionData: [(NSPasteboard.PasteboardType, ProjectAttachment.Motion, String)] = [
            (.init("com.compuserve.gif"), .gif, "gif"),
            (.init("public.mpeg-4"), .video, "mp4"),
            (.init("com.apple.quicktime-movie"), .video, "mov"),
        ]
        for (type, kind, ext) in motionData {
            if let data = pasteboard.data(forType: type), let url = spillToTemp(data, ext: ext) {
                return .motion(kind: kind, url: url, isTemporary: true)
            }
        }

        // 3. Still bitmaps, in the order that actually matters on this machine: a screenshot puts both
        //    PNG and TIFF on the pasteboard, browsers put JPEG.
        let jpeg = NSPasteboard.PasteboardType("public.jpeg")
        for type in [NSPasteboard.PasteboardType.png, jpeg, NSPasteboard.PasteboardType.tiff] {
            if let data = pasteboard.data(forType: type), let image = NSImage(data: data) {
                return .still(image)
            }
        }

        // 4. Last resort: an app that only offers a promise.
        if let image = NSImage(pasteboard: pasteboard) { return .still(image) }
        return nil
    }

    /// Write loose pasteboard bytes to a temp file so `AVAsset`/`CGImageSource` can open them.
    private static func spillToTemp(_ data: Data, ext: String) -> URL? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ghostty-paste-\(UUID().uuidString).\(ext)")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            Self.logger.error("failed spilling pasted \(ext, privacy: .public) to temp: \(error, privacy: .public)")
            return nil
        }
    }

    // MARK: - Poster frames

    /// The still frame that becomes the watermark and the card's thumbnail.
    private static func poster(for source: Source) -> NSImage? {
        switch source {
        case .still(let image):
            return image
        case .motion(.gif, let url, _):
            return gifPoster(url: url)
        case .motion(.video, let url, _):
            return videoPoster(url: url)
        }
    }

    /// First frame of a GIF.
    ///
    /// Frame 0 specifically, not an arbitrary index: GIF frames after the first may be *deltas*
    /// against what came before, so pulling frame 12 out of the middle can decode to a
    /// mostly-transparent patch. Frame 0 is always a complete picture.
    private static func gifPoster(url: URL) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(src) > 0,
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else { return NSImage(contentsOf: url) }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// A frame from about half a second in, and demonstrably not a blank one.
    ///
    /// 🔴 Two traps here, both of which produce a **black watermark** — a failure that looks exactly
    /// like the feature being broken, with nothing in the logs.
    ///
    /// 1. Recordings and exported clips very often open on a black or white frame, so frame zero is
    ///    the wrong choice.
    /// 2. `requestedTimeToleranceBefore` must be `.zero`. It was originally set to 1s along with the
    ///    "after" tolerance as a cheap way to snap to a nearby keyframe — which let the generator
    ///    satisfy a request for 0.5s by returning the keyframe at t=0, the very frame we were trying
    ///    to avoid. A generous tolerance silently undid the seek. Caught by a test clip built with a
    ///    deliberately black first 0.4s.
    ///
    /// Even with the seek honoured a clip can open on a long fade, so the frame is *checked* rather
    /// than assumed, and later times are tried until one has something in it.
    private static func videoPoster(url: URL) -> NSImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        // Never earlier than asked. Later is fine and much cheaper than an exact seek.
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)

        var fallback: NSImage?
        for seconds in [0.5, 1.5, 4.0] {
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            guard let cg = try? generator.copyCGImage(at: time, actualTime: nil) else { continue }
            let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            if !isEffectivelyBlank(cg) { return image }
            // Remember it: a clip that really is black throughout should still get a poster.
            if fallback == nil { fallback = image }
        }

        if fallback == nil {
            logger.warning(
                "could not extract a poster frame from \(url.lastPathComponent, privacy: .public)")
        }
        return fallback
    }

    /// True when an image has essentially nothing in it — an all-black or all-white frame.
    ///
    /// Sampled at 16x16 rather than at full size: this runs on the main thread during a paste, and
    /// the question ("is there anything here at all?") survives that much downscaling intact.
    private static func isEffectivelyBlank(_ image: CGImage) -> Bool {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))

        var low = 0
        var high = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let luma = (Int(pixels[i]) * 299 + Int(pixels[i + 1]) * 587 + Int(pixels[i + 2]) * 114) / 1000
            if luma < 12 { low += 1 }
            if luma > 243 { high += 1 }
        }
        let total = side * side
        // 98% rather than 100%: a fade-in frame carrying a couple of stray bright pixels is still
        // useless as a session marker.
        return low >= total * 98 / 100 || high >= total * 98 / 100
    }

    // MARK: - Writing

    private func store(source: Source, noteKey: String) -> ProjectAttachment? {
        guard let image = Self.poster(for: source) else {
            Self.logger.error("no poster frame for pasted media")
            return nil
        }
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

        // Keep the original beside the still, so the card can play the thing that was actually
        // pasted. Failure here is never fatal -- the still is already written and is what the
        // watermark uses, so the attachment degrades to a still rather than being lost.
        var motion: ProjectAttachment.Motion?
        var sourceRelative: String?
        if case .motion(let kind, let url, let isTemporary) = source {
            motion = kind
            switch kind {
            case .video:
                // 🔴 Transcoded, never copied verbatim. The clip that exposed this was 2160x3840 at
                // 60 fps and 93 MB; stored as-is it blew the size cap, and even under the cap it
                // would have meant decoding 4K60 continuously behind a terminal that stays open all
                // day, to show a picture at 15% opacity where no 4K detail is visible anyway.
                // Downscaling makes the source size stop mattering, which removes the whole class
                // of "too big, silently became a still".
                let relative = "\(noteKey)/\(id.uuidString).mp4"
                // Recorded optimistically: the export runs after this returns. `motionURL(for:)`
                // checks the file exists, so an export that fails or is cut short by a quit simply
                // reads as "no clip yet" and the attachment shows its still. Nothing dangles.
                sourceRelative = relative
                preparing.insert(id)
                transcodeVideo(
                    url,
                    to: Self.attachmentsURL.appendingPathComponent(relative),
                    id: id,
                    noteKey: noteKey,
                    cleanUp: isTemporary ? url : nil)

            case .gif:
                // A GIF is already compressed and typically small, and there is no cheap re-encode
                // that keeps the frame timing, so this one is copied as-is under the size cap.
                sourceRelative = copySource(url, id: id, noteKey: noteKey, dir: dir)
                // Only ever a file this class spilled itself. A user's own file is never touched --
                // ADR-0004 is about *their* media, and this is our scratch copy of it.
                if isTemporary { try? FileManager.default.removeItem(at: url) }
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
            thumbRelativePath: wroteThumb ? thumbRelative : nil,
            motion: motion,
            sourceRelativePath: sourceRelative)
    }

    /// Why a motion original could not be kept, so the caller can say so instead of going quiet.
    ///
    /// The attachment still exists and still shows its still frame — this only explains why it
    /// will not animate.
    enum SourceSkip: Equatable {
        case tooLarge(bytes: Int)
        case unreadable(String)
        case copyFailed(String)

        var message: String {
            switch self {
            case .tooLarge(let bytes):
                let mb = bytes / (1024 * 1024)
                return "That clip is \(mb) MB — too big to keep, so it shows as a still."
            case .unreadable(let why):
                return "Couldn't read that file (\(why)), so it shows as a still."
            case .copyFailed(let why):
                return "Couldn't store that clip (\(why)), so it shows as a still."
            }
        }
    }

    /// Set by the last ingest when a motion original was skipped. Read once, then cleared.
    private(set) var lastSourceSkip: SourceSkip?

    func takeLastSourceSkip() -> SourceSkip? {
        defer { lastSourceSkip = nil }
        return lastSourceSkip
    }

    /// Re-encode a video into the store at a size worth showing behind text, with no audio track.
    ///
    /// Audio is dropped by rebuilding the asset as a composition holding only the video track —
    /// playback is muted anyway, so it is pure weight. Runs asynchronously and posts
    /// `.sessionMediaReady` when the clip is finally playable.
    private func transcodeVideo(
        _ url: URL,
        to destination: URL,
        id: UUID,
        noteKey: String,
        cleanUp temporary: URL?
    ) {
        let asset = AVURLAsset(url: url)

        func finish(_ ok: Bool, _ why: String?) {
            DispatchQueue.main.async {
                self.preparing.remove(id)
                if let temporary { try? FileManager.default.removeItem(at: temporary) }
                if ok {
                    NotificationCenter.default.post(name: .sessionMediaReady, object: noteKey)
                } else {
                    Self.logger.error("video transcode failed: \(why ?? "unknown", privacy: .public)")
                    self.lastSourceSkip = .copyFailed(why ?? "could not convert the clip")
                    // Still tell the world: the card has to stop saying "PREPARING…".
                    NotificationCenter.default.post(name: .sessionMediaReady, object: noteKey)
                }
            }
        }

        guard let track = asset.tracks(withMediaType: .video).first else {
            finish(false, "no video track"); return
        }

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { finish(false, "could not build the composition"); return }

        do {
            try videoTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: asset.duration), of: track, at: .zero)
            // Carry the rotation, or a portrait phone clip comes out on its side.
            videoTrack.preferredTransform = track.preferredTransform
        } catch {
            finish(false, error.localizedDescription); return
        }

        guard let session = AVAssetExportSession(
            asset: composition, presetName: AVAssetExportPreset960x540)
        else { finish(false, "no exporter for this clip"); return }

        try? FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: destination)

        session.outputURL = destination
        session.outputFileType = .mp4
        session.exportAsynchronously {
            switch session.status {
            case .completed:
                let bytes = (try? FileManager.default.attributesOfItem(
                    atPath: destination.path))?[.size] as? Int ?? 0
                Self.logger.info("transcoded session clip to \(bytes / 1024) KB")
                finish(true, nil)
            default:
                finish(false, session.error?.localizedDescription ?? "export did not complete")
            }
        }
    }

    /// Copy the original GIF/video next to the still. Returns nil when it was skipped.
    private func copySource(_ url: URL, id: UUID, noteKey: String, dir: URL) -> String? {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            // Previously this collapsed to `?? 0` and then tripped the `size > 0` guard, so an
            // unreadable file was indistinguishable from an oversized one -- and neither was
            // reported anywhere.
            Self.logger.error(
                "cannot stat \(url.lastPathComponent, privacy: .public): \(error, privacy: .public)")
            lastSourceSkip = .unreadable(error.localizedDescription)
            return nil
        }

        let size = attributes[.size] as? Int ?? 0
        guard size <= Self.maxSourceBytes else {
            Self.logger.warning(
                "not copying \(url.lastPathComponent, privacy: .public): \(size) bytes exceeds the \(Self.maxSourceBytes) byte cap")
            lastSourceSkip = .tooLarge(bytes: size)
            return nil
        }
        guard size > 0 else {
            Self.logger.warning("not copying \(url.lastPathComponent, privacy: .public): zero bytes")
            lastSourceSkip = .unreadable("the file is empty")
            return nil
        }

        let ext = url.pathExtension.lowercased()
        let relative = "\(noteKey)/\(id.uuidString).\(ext)"
        let destination = Self.attachmentsURL.appendingPathComponent(relative)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: url, to: destination)
            return relative
        } catch {
            Self.logger.warning("failed copying motion source: \(error, privacy: .public)")
            lastSourceSkip = .copyFailed(error.localizedDescription)
            return nil
        }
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
