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
/// So this view goes *under* the terminal-hosting view instead, and only that surface is asked to
/// draw its background slightly translucent, through the per-tab overlay config that already exists
/// for the watermark. Metal still draws the glyphs at full opacity, so text stays sharp.
///
///     window.contentView
///     ├── [this view]     opaque, fills the content view, plays the clip
///     └── NSHostingView<TerminalView<…>>   the surface; Metal draws cells and glyphs
///
/// Zero Zig changes.
///
/// ## Two things that made this invisible while being entirely "installed"
///
/// 1. **Position was found by z-order.** Inserting below `subviews.last` assumed the terminal is
///    topmost. Overlays get re-added on top as windows become main, so that landed in the wrong
///    place. The host is now located by *what it contains* — a `Ghostty.SurfaceView` — not by index.
///
/// 2. **`window.isOpaque` must be false.** The compositor discards a layer's alpha entirely while
///    the window is opaque, so the surface's translucent background composited against black rather
///    than against this view. The view was present, sized, unhidden and playing, and still showed
///    nothing. Flipping the window is safe *here specifically* because this view is opaque and fills
///    the content view, so there is nothing for the desktop to show through.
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

    /// Whether this view flipped the window to non-opaque and therefore owes it a restore.
    fileprivate var restoreOpaqueWindow = false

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

        // 🔴 Find the terminal host SEMANTICALLY, not by position.
        //
        // This used to insert below `subviews.last` on the assumption that the topmost subview is
        // the terminal. It is not: this fork also pins a `SurfaceTintOverlayView` on top for the
        // tab-colour wash, and `updateSurfaceTint` re-adds it (moving it to the end) whenever a
        // window becomes main. Going "below the last one" therefore landed either above the
        // terminal — where an opaque layer hides the text — or below the opaque glass background,
        // where nothing is visible at all. Both look like the feature is broken.
        //
        // The terminal host is the one whose subtree actually contains a surface.
        guard let host = container.subviews.first(where: { $0.containsGhosttySurface }) else {
            logger.warning("no terminal surface in the content view; cannot install the motion layer")
            return false
        }

        let view: SessionMotionView
        if let existing = container.subviews.first(where: { $0 is SessionMotionView }) as? SessionMotionView {
            view = existing
        } else {
            view = SessionMotionView(frame: container.bounds)
            container.addSubview(view, positioned: .below, relativeTo: host)
        }
        view.frame = container.bounds

        // 🔴 The compositor discards a layer's alpha while the window is marked opaque, so the
        // surface's translucent background composites against black instead of against the view
        // underneath -- the animation is present, sized and unhidden, and still invisible.
        // Safe here specifically because this view is opaque and fills the content view, so there
        // is nothing for the desktop to show through.
        if window.isOpaque {
            view.restoreOpaqueWindow = true
            window.isOpaque = false
        }

        view.show(url: url, kind: kind)
        view.setActive(window.isMainWindow)
        return true
    }

    static func remove(from window: NSWindow) {
        guard let container = window.contentView else { return }
        for case let view as SessionMotionView in container.subviews {
            if view.restoreOpaqueWindow { window.isOpaque = true }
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


private extension NSView {
    /// True when this view's subtree hosts a Ghostty terminal surface.
    ///
    /// Used to identify the terminal-hosting subview by what it *is* rather than by where it sits
    /// in the z-order, which changes as overlays are added and re-added.
    var containsGhosttySurface: Bool {
        if self is Ghostty.SurfaceView { return true }
        return subviews.contains { $0.containsGhosttySurface }
    }
}
