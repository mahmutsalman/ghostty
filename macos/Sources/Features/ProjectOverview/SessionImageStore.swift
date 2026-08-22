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

    /// What the in-flight work actually is, so the badge can say FETCHING… vs PREPARING… instead of
    /// one vague state covering a 30-second download and a 5-second convert.
    private(set) var preparingLabel: [UUID: String] = [:]

    func isPreparing(_ id: UUID) -> Bool { preparing.contains(id) }
    func preparingText(_ id: UUID) -> String { preparingLabel[id] ?? "PREPARING…" }

    private func setPreparing(_ id: UUID, _ label: String) {
        preparing.insert(id)
        preparingLabel[id] = label
    }

    private func clearPreparing(_ id: UUID) {
        preparing.remove(id)
        preparingLabel[id] = nil
    }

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
        /// A YouTube link. Fetched to a local clip so it plays offline, without ads, and rides the
        /// same pipeline as any other video.
        case youtube(id: String, link: String)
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

    /// Video id out of any of YouTube's URL shapes, or nil if this is not a YouTube link.
    ///
    /// Deliberately strict: the id charset is checked, so a random string that happens to mention
    /// youtube.com cannot start a download.
    static func youtubeVideoID(from string: String) -> String? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count < 512, let url = URL(string: trimmed),
              let host = url.host?.lowercased()
        else { return nil }

        let hosts = ["youtube.com", "www.youtube.com", "m.youtube.com",
                     "music.youtube.com", "youtu.be", "www.youtu.be"]
        guard hosts.contains(host) else { return nil }

        var candidate: String?
        let parts = url.pathComponents.filter { $0 != "/" }
        if host.hasSuffix("youtu.be") {
            candidate = parts.first
        } else if url.path == "/watch" {
            candidate = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "v" }?.value
        } else if parts.count >= 2, ["shorts", "embed", "live", "v"].contains(parts[0]) {
            candidate = parts[1]
        }

        guard let id = candidate, id.count == 11,
              id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" })
        else { return nil }
        return id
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

        // 2. A YouTube link.
        //
        // 🔴 This is the ONE case where the pasteboard's text is read. Every other branch avoids
        // `.string` on purpose, so that pasting a URL can never trigger a silent network fetch —
        // here the fetch *is* the intent, it only fires for a strictly-validated YouTube id, and
        // the card announces it as FETCHING… rather than going quiet.
        if let text = pasteboard.string(forType: .string),
           let id = youtubeVideoID(from: text) {
            return .youtube(id: id, link: text.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        // 3. Raw motion bytes, for the apps that put the media itself on the pasteboard instead of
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

        // 4. Still bitmaps, in the order that actually matters on this machine: a screenshot puts both
        //    PNG and TIFF on the pasteboard, browsers put JPEG.
        let jpeg = NSPasteboard.PasteboardType("public.jpeg")
        for type in [NSPasteboard.PasteboardType.png, jpeg, NSPasteboard.PasteboardType.tiff] {
            if let data = pasteboard.data(forType: type), let image = NSImage(data: data) {
                return .still(image)
            }
        }

        // 5. Last resort: an app that only offers a promise.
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
        case .youtube(let id, _):
            // The published thumbnail, so the card has a real picture immediately instead of a
            // blank tile for the length of the download.
            return youtubeThumbnail(id: id)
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

    /// Fetch a video's thumbnail. `hqdefault` exists for every video; `maxresdefault` does not.
    private static func youtubeThumbnail(id: String) -> NSImage? {
        for name in ["maxresdefault", "hqdefault"] {
            guard let url = URL(string: "https://img.youtube.com/vi/\(id)/\(name).jpg") else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            let semaphore = DispatchSemaphore(value: 0)
            var image: NSImage?
            URLSession.shared.dataTask(with: request) { data, response, _ in
                defer { semaphore.signal() }
                guard let data, (response as? HTTPURLResponse)?.statusCode == 200,
                      let decoded = NSImage(data: data), decoded.size.width > 16
                else { return }
                image = decoded
            }.resume()
            _ = semaphore.wait(timeout: .now() + 10)
            if let image { return image }
        }
        // No thumbnail is not fatal: a neutral tile still gives the card something, and the real
        // frame replaces it once the clip lands.
        let placeholder = NSImage(size: NSSize(width: 640, height: 360))
        placeholder.lockFocus()
        NSColor(calibratedWhite: 0.12, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 640, height: 360).fill()
        placeholder.unlockFocus()
        return placeholder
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

        if case .youtube(let videoID, let link) = source {
            motion = .video
            let relative = "\(noteKey)/\(id.uuidString).mp4"
            // Optimistic, same contract as a local video: `motionURL(for:)` existence-checks, so a
            // failed or interrupted download reads as "no clip yet" and the poster stands in.
            sourceRelative = relative
            setPreparing(id, "FETCHING…")
            fetchYouTube(
                videoID: videoID,
                link: link,
                attachment: id,
                to: Self.attachmentsURL.appendingPathComponent(relative),
                noteKey: noteKey)
        }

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

    /// Bitrate budget for a stored clip, in bytes per second of video (~1.6 Mbps).
    ///
    /// Generous for a watermark and roughly a third of what the 960x540 preset picks on its own.
    static let targetBytesPerSecond = 200_000

    /// Hard ceiling on a stored clip regardless of length.
    static let maxTranscodedBytes = 30 * 1024 * 1024

    /// How much of a YouTube video is fetched, in seconds.
    ///
    /// A **segment**, not the whole video, and not a length limit that rejects.
    ///
    /// The first link this was tested with runs 11 hours — ambient video is often livestream
    /// length. Refusing it is unhelpful and downloading it is absurd: a watermark at 15% opacity
    /// behind text is a *loop*, and two minutes of one is indistinguishable from eleven hours of
    /// it. Bounding the fetch also bounds the store, which matters because nothing here is ever
    /// deleted.
    ///
    /// 🔴 The trim is always *reported* on the card. Silently keeping part of someone's content is
    /// the same sin as silently dropping it — which is the bug this session already fixed once.
    static let youTubeLoopSeconds = 120

    /// Locate a command-line tool.
    ///
    /// 🔴 An app launched from Finder inherits a bare `PATH` (`/usr/bin:/bin:/usr/sbin:/sbin`) —
    /// NOT the shell's. `yt-dlp` lives somewhere like `/opt/homebrew/bin` or an Anaconda prefix, so
    /// a plain `Process` with `launchPath: "yt-dlp"` works in every terminal test and then fails
    /// only in the installed app. Known locations are checked first, then a **login** shell is
    /// asked, which is the only thing that sees the user's real profile.
    private static func resolveTool(_ name: String) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/homebrew/bin", "/usr/local/bin", "/opt/anaconda3/bin",
            "\(home)/.local/bin", "\(home)/anaconda3/bin", "/usr/bin", "/bin",
        ]
        for dir in candidates {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }

        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let (status, out) = run(URL(fileURLWithPath: shell), ["-lc", "command -v \(name)"])
        let path = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if status == 0, !path.isEmpty, FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    /// Run a tool, returning its exit status and combined output.
    @discardableResult
    private static func run(_ tool: URL, _ arguments: [String]) -> (Int32, String) {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    /// Fetch a YouTube video to a local clip, then hand it to the normal transcode.
    ///
    /// A **video-only** stream is requested, so there is no audio track to strip and the download
    /// is roughly half the bytes.
    private func fetchYouTube(
        videoID: String, link: String, attachment: UUID, to destination: URL, noteKey: String
    ) {
        DispatchQueue.global(qos: .utility).async {
            guard let ytdlp = Self.resolveTool("yt-dlp") else {
                self.finishFetch(attachment, noteKey,
                                 "yt-dlp isn't installed — run `brew install yt-dlp`")
                return
            }

            let workDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("ghostty-yt-\(attachment.uuidString)")
            try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

            var arguments = [
                "--no-playlist", "--no-warnings", "--no-progress", "--no-update",
                // Fetch only the opening slice; `--print` with `--no-simulate` reports the FULL
                // duration in the same call, so the card can say what was trimmed.
                "--download-sections", "*0-\(Self.youTubeLoopSeconds)",
                "--force-keyframes-at-cuts",
                "--no-simulate", "--print", "GHOSTTY_DURATION=%(duration)s",
                "-f", "bv*[height<=720][ext=mp4]/bv*[height<=720]/b[height<=720][ext=mp4]/b[height<=720]",
                "-o", workDir.appendingPathComponent("clip.%(ext)s").path,
                link,
            ]
            if let ffmpeg = Self.resolveTool("ffmpeg") {
                // Lets yt-dlp remux to mp4; AVFoundation cannot open a .webm at all.
                arguments.insert(contentsOf:
                    ["--ffmpeg-location", ffmpeg.deletingLastPathComponent().path], at: 0)
                arguments.insert(contentsOf: ["--remux-video", "mp4"], at: 0)
            }

            let (status, output) = Self.run(ytdlp, arguments)
            let downloaded = (try? FileManager.default.contentsOfDirectory(
                at: workDir, includingPropertiesForKeys: nil))?.first

            guard let downloaded else {
                try? FileManager.default.removeItem(at: workDir)
                _ = status
                self.finishFetch(
                    attachment, noteKey,
                    Self.firstMeaningfulLine(output) ?? "yt-dlp could not fetch that video.")
                return
            }

            // Say so when only part of the video was taken.
            let full = Self.parseDuration(output)
            let trimmed: String? = (full ?? 0) > Double(Self.youTubeLoopSeconds) + 1
                ? "Looping the first \(Self.youTubeLoopSeconds / 60) minutes of a \(Self.humanDuration(full!)) video."
                : nil

            DispatchQueue.main.async {
                self.preparingLabel[attachment] = "PREPARING…"
                if let trimmed { self.lastSourceSkip = .copyFailed(trimmed) }
                // Reuse the normal path: downscale, drop audio, clean up the working directory.
                self.transcodeVideo(
                    downloaded, to: destination, id: attachment,
                    noteKey: noteKey, cleanUp: workDir)
            }
        }
    }

    /// Report a fetch that never produced a clip. The attachment keeps its poster.
    private func finishFetch(_ attachment: UUID, _ noteKey: String, _ reason: String) {
        DispatchQueue.main.async {
            self.clearPreparing(attachment)
            self.lastSourceSkip = .copyFailed(reason)
            Self.logger.error("youtube fetch failed: \(reason, privacy: .public)")
            NotificationCenter.default.post(name: .sessionMediaReady, object: noteKey)
        }
    }

    private static func parseDuration(_ output: String) -> Double? {
        for line in output.split(separator: "\n") where line.hasPrefix("GHOSTTY_DURATION=") {
            return Double(line.dropFirst("GHOSTTY_DURATION=".count).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    private static func humanDuration(_ seconds: Double) -> String {
        let total = Int(seconds)
        let h = total / 3600, m = (total % 3600) / 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }

    /// yt-dlp is chatty; surface the line that actually says what went wrong.
    private static func firstMeaningfulLine(_ output: String) -> String? {
        for line in output.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            if text.hasPrefix("ERROR:") || text.contains("Video unavailable")
                || text.contains("Private video") || text.contains("Sign in") {
                return String(text.replacingOccurrences(of: "ERROR: ", with: "").prefix(140))
            }
        }
        return nil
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
                self.clearPreparing(id)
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

        // 🔴 Bound the OUTPUT SIZE, not just the resolution.
        //
        // A preset picks dimensions but not bitrate: 960x540 came out at ~4.5 Mbps, so a two-minute
        // clip landed at 68 MB — for a picture shown at 15% opacity behind text, where the detail
        // is invisible. `fileLengthLimit` makes the exporter lower the bitrate until it fits, which
        // is the only bitrate control `AVAssetExportSession` exposes.
        //
        // Scaled by duration so a long loop is not starved and a short one is not bloated, and
        // capped, because nothing in this store is ever deleted.
        let seconds = max(1.0, CMTimeGetSeconds(asset.duration))
        let perSecond = Int64(Self.targetBytesPerSecond)
        session.fileLengthLimit = min(Int64(Self.maxTranscodedBytes), Int64(seconds) * perSecond)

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
