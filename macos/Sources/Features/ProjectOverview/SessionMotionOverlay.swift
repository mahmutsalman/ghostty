import AVFoundation
import AppKit
import OSLog

/// Custom fork: plays a session's GIF or video **behind** that tab's terminal text.
///
/// ## Why this exists at all
///
/// The still watermark goes through Ghostty's own GPU `background-image` renderer, which decodes
/// PNG and JPEG only (`renderer/generic.zig:prepBackgroundImage` → `pkg/wuffs`, built with just the
/// PNG and JPEG modules). So motion cannot go down that path without a new decoder in Zig plus a
/// per-frame texture upload.
///
/// ## Why it ends up behind the glyphs anyway
///
/// The obvious workaround — a translucent view laid *over* the terminal — is what this fork already
/// does for the tab-colour wash, and it veils the text: the glyphs get tinted by whatever colour the
/// video happens to be. Since the existing still watermark renders *under* the text, that would also
/// make a GIF tab look different from a still tab.
///
/// The window's content view is a `TerminalViewContainer` holding two layers:
///
///     TerminalViewContainer
///     ├── glassEffectView     the terminal background colour, opaque
///     ├── [this view]         ← inserted here
///     └── terminalView        the surface; Metal draws the cells and glyphs
///
/// Slotting in between them, and then asking *only this surface* to draw its background slightly
/// translucent (via the per-tab overlay config that already exists for the watermark), puts the
/// animation under the glyphs while the opaque glass layer below guarantees the desktop can never
/// show through. Metal still draws the text at full opacity, so it stays sharp.
///
/// Zero Zig changes.
@MainActor
final class SessionMotionView: NSView {
    static let identifier = NSUserInterfaceItemIdentifier("com.ghostty.custom.sessionMotion")

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: "SessionMotion")

    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var imageView: NSImageView?
    private(set) var sourceURL: URL?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
        wantsLayer = true
        // Black rather than clear: the glass layer underneath is the terminal's own background
        // colour, and letting it blend through would wash the video out before the surface above
        // has had its say.
        layer?.backgroundColor = NSColor.black.cgColor
        // The GIF view is deliberately sized LARGER than this view to aspect-fill, so it has to be
        // clipped here or it would paint over the window's rounded corners.
        layer?.masksToBounds = true
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Never take a click. Selection, focus and links all belong to the terminal.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // MARK: - Content

    func show(url: URL, kind: ProjectAttachment.Motion) {
        guard sourceURL != url else { return }
        teardown()
        sourceURL = url

        switch kind {
        case .gif:
            let view = NSImageView(frame: bounds)
            view.animates = true
            // The view is resized to an aspect-FILL rect in `layout()`, and this makes the image
            // fill that rect exactly. Together they reproduce `background-image-fit = cover`, which
            // is what the still watermark uses -- letterbox bars behind text read as a rendering
            // fault, and stretching visibly distorts the picture.
            view.imageScaling = .scaleAxesIndependently
            view.image = NSImage(contentsOf: url)
            addSubview(view)
            imageView = view
            needsLayout = true

        case .video:
            let item = AVPlayerItem(url: url)
            let player = AVQueuePlayer()
            player.isMuted = true          // never make noise from a terminal background
            player.actionAtItemEnd = .advance
            looper = AVPlayerLooper(player: player, templateItem: item)
            self.player = player

            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspectFill
            layer.frame = bounds
            layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            self.layer?.addSublayer(layer)
            playIfVisible()
        }
    }

    /// Size the GIF view to cover this view, preserving its aspect ratio.
    ///
    /// `AVPlayerLayer` gets this free via `.resizeAspectFill`; `NSImageView` has no aspect-fill
    /// mode, so the fill is done by making the view bigger than its parent and clipping.
    override func layout() {
        super.layout()
        guard let imageView, let size = imageView.image?.size, size.width > 0, size.height > 0
        else { return }
        let scale = max(bounds.width / size.width, bounds.height / size.height)
        let filled = NSSize(width: size.width * scale, height: size.height * scale)
        imageView.frame = NSRect(
            x: (bounds.width - filled.width) / 2,
            y: (bounds.height - filled.height) / 2,
            width: filled.width,
            height: filled.height)
    }

    /// Playback follows the *focused* window.
    ///
    /// Ten tabs each holding a video would otherwise mean ten decoders running forever on a laptop.
    /// A background tab you cannot see does not need to be animating, and this is a terminal that
    /// stays open for twenty hours.
    func setActive(_ active: Bool) {
        guard let player else { return }
        if active { player.play() } else { player.pause() }
    }

    private func playIfVisible() {
        setActive(window?.isMainWindow ?? false)
    }

    func teardown() {
        player?.pause()
        looper?.disableLooping()
        looper = nil
        player = nil
        imageView?.removeFromSuperview()
        imageView = nil
        layer?.sublayers?.filter { $0 is AVPlayerLayer }.forEach { $0.removeFromSuperlayer() }
        sourceURL = nil
    }

    // MARK: - Installation

    /// Put the animation under this window's terminal surface, or update the one already there.
    @discardableResult
    static func install(in window: NSWindow, url: URL, kind: ProjectAttachment.Motion) -> Bool {
        guard let container = window.contentView else { return false }

        // The topmost subview is the terminal surface host; the glass background sits below it.
        // Going in directly beneath the top one lands us between the two.
        guard let top = container.subviews.last else {
            logger.warning("no subviews in the content view; cannot install the motion layer")
            return false
        }

        let view: SessionMotionView
        if let existing = container.subviews.first(where: { $0 is SessionMotionView }) as? SessionMotionView {
            view = existing
        } else {
            view = SessionMotionView(frame: container.bounds)
            container.addSubview(view, positioned: .below, relativeTo: top)
        }
        view.frame = container.bounds
        view.show(url: url, kind: kind)
        view.setActive(window.isMainWindow)
        return true
    }

    static func remove(from window: NSWindow) {
        guard let container = window.contentView else { return }
        for case let view as SessionMotionView in container.subviews {
            view.teardown()
            view.removeFromSuperview()
        }
    }

    /// Pause/resume every motion layer in a window as it gains or loses focus.
    static func setActive(_ active: Bool, in window: NSWindow) {
        guard let container = window.contentView else { return }
        for case let view as SessionMotionView in container.subviews {
            view.setActive(active)
        }
    }
}
