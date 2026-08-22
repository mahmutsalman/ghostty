import AppKit
import GhosttyKit
import OSLog

/// Custom fork (Slice 5): paints a session's active image as a watermark behind that tab's
/// terminal text.
///
/// Uses Ghostty's own GPU background-image renderer rather than a Swift overlay view, so the image
/// sits **behind** the glyphs instead of washing over them. See ADR-0003 — the mechanism is:
///
///   1. write a tiny per-tab config file holding only the `background-image*` keys,
///   2. build a surface-only config with that file layered on last,
///   3. `ghostty_surface_update_config` every surface in the tab, then free the config.
///
/// No Zig changes are involved: `ghostty_surface_update_config` and `ghostty_config_load_file`
/// already exist, and `renderer/generic.zig:changeConfig` already hot-loads a changed image.
@MainActor
final class SessionBackgroundController {
    static let shared = SessionBackgroundController()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: String(describing: SessionBackgroundController.self))

    /// Defaults chosen in the plan: recognisable at a glance, code still readable over it.
    ///
    /// `cover` rather than `contain`: a screenshot at an arbitrary aspect ratio has to *fill* the
    /// tab to read as identity. `contain` leaves letterbox bars and just looks broken.
    private static let defaultOpacity: Double = 0.15
    private static let defaultFit = "cover"

    /// User overrides, live-tunable from the overview so he can find the right value while using
    /// it rather than by editing a file. Not ghostty config keys: those are app-global and would
    /// fight the per-tab overlay.
    private enum DefaultsKey {
        static let opacity = "SessionImageOpacity"
        static let fit = "SessionImageFit"
    }

    var opacity: Double {
        get {
            let stored = UserDefaults.standard.double(forKey: DefaultsKey.opacity)
            return stored > 0 ? stored : Self.defaultOpacity
        }
        set {
            UserDefaults.standard.set(newValue, forKey: DefaultsKey.opacity)
            refreshAll()
        }
    }

    var fit: String {
        get { UserDefaults.standard.string(forKey: DefaultsKey.fit) ?? Self.defaultFit }
        set {
            UserDefaults.standard.set(newValue, forKey: DefaultsKey.fit)
            refreshAll()
        }
    }

    /// True while we are pushing a surface config, so the `.ghosttyConfigDidChange` that our own
    /// call provokes cannot re-enter and loop.
    ///
    /// 🔴 `Surface.updateConfig` ends with `performAction(.config_change)`, which posts that
    /// notification. Without this guard, applying a watermark schedules applying it again, forever.
    private var isApplying = false

    private init() {}

    // MARK: - Wiring

    func start() {
        // Only the APP-level broadcast matters: ghostty_app_update_config re-applies the app config
        // to every surface, which wipes our per-tab overlay. A surface-level notification (object
        // is a SurfaceView) is either ours or another surface's and must be ignored.
        // A pasted video is transcoded in the background, so the clip does not exist yet when the
        // paste returns. This is what turns the still into a moving picture once it does.
        NotificationCenter.default.addObserver(
            forName: .sessionMediaReady,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let key = notification.object as? String else { return }
            Task { @MainActor in
                self?.refresh(noteKey: key)
                ProjectOverviewController.shared.viewModel?.reloadImages(for: key)
            }
        }

        NotificationCenter.default.addObserver(
            forName: .ghosttyConfigDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard notification.object == nil else { return }
            Task { @MainActor in self?.refreshAll(force: true) }
        }
    }

    // MARK: - Applying

    /// Re-apply every terminal window's watermark. Cheap when nothing changed, because
    /// `apply(to:)` memoizes.
    func refreshAll(force: Bool = false) {
        for window in Self.terminalWindows() {
            apply(to: window, force: force)
        }
    }

    /// Re-apply just the windows belonging to one session.
    func refresh(noteKey: String) {
        for window in Self.terminalWindows() where SessionKey.resolve(for: window) == noteKey {
            apply(to: window, force: true)
        }
    }

    /// Push this window's session image onto every surface in its tab.
    ///
    /// ⚠️ `force` exists because this is **not** cheap. `Path.equal` is `std.meta.eql`, which for a
    /// slice compares pointers rather than contents, so `bg_image_changed` in the renderer is
    /// effectively always true: each apply costs a file read, a PNG decode and a GPU upload. The
    /// memo below is what keeps tab switching free. Bypass it only when something actually changed
    /// or when a surface has never been configured (new tab, new split, restore).
    func apply(to window: TerminalWindow, force: Bool = false) {
        guard !isApplying else { return }
        guard let controller = window.windowController as? BaseTerminalController else { return }

        let noteKey = SessionKey.resolve(for: window)
        let note = ProjectNoteStore.shared.note(for: noteKey)
        let active = note.activeAttachment

        // A GIF or video takes a different route entirely. Ghostty's background-image renderer
        // decodes PNG and JPEG only, so motion is played by an AppKit layer slipped *under* the
        // terminal surface (see `SessionMotionView`), and this surface is asked to draw its
        // background translucent so that layer shows through beneath the glyphs.
        let motionURL = active.flatMap { SessionImageStore.shared.motionURL(for: $0) }
        let motionKind = active?.motion

        // The still is still resolved for the non-motion case, and as the fallback when a motion
        // file has gone missing.
        let imagePath = motionURL == nil
            ? active.map { SessionImageStore.shared.url(for: $0).path }
            : nil

        // Memo key covers both routes, so switching between a still and a GIF always re-applies.
        let memo = motionURL?.path ?? imagePath
        guard force || memo != window.lastAppliedSessionImagePath else { return }

        if let motionURL, let motionKind {
            if !SessionMotionView.install(in: window, url: motionURL, kind: motionKind) {
                Self.logger.warning("could not install the motion layer; falling back to the still")
            }
        } else {
            SessionMotionView.remove(from: window)
        }

        guard let overlayPath = writeOverlay(
            imagePath: imagePath,
            translucentFor: motionURL != nil,
            noteKey: noteKey)
        else { return }
        guard let appDelegate = NSApp.delegate as? AppDelegate,
              let config = appDelegate.ghostty.surfaceConfig(overlay: overlayPath),
              let cfg = config.config
        else { return }

        isApplying = true
        defer { isApplying = false }

        var applied = 0
        // The config must outlive the loop; the surface copies what it needs, so it is freed on
        // the way out of this scope.
        withExtendedLifetime(config) {
            for view in controller.surfaceTree {
                guard let surface = view.surface else { continue }
                ghostty_surface_update_config(surface, cfg)
                applied += 1
            }
        }

        window.lastAppliedSessionImagePath = memo
        Self.logger.debug(
            "session image applied surfaces=\(applied) media=\(memo ?? "none", privacy: .public) motion=\(motionURL != nil)")
    }

    /// Step this tab's session to its next/previous image, from inside the terminal — no need to
    /// open the overview just to change the picture.
    ///
    /// Wraps, because a short list you are stepping through by keyboard is the one case where
    /// wrapping reads as convenience rather than as a bug. A no-op with fewer than two images.
    @discardableResult
    func cycleActiveImage(by offset: Int, for window: TerminalWindow) -> Bool {
        let key = SessionKey.resolve(for: window)
        let note = ProjectNoteStore.shared.note(for: key)
        let images = note.attachments.filter { $0.kind == .image }
        guard images.count > 1 else { return false }

        let current = images.firstIndex { $0.id == note.activeAttachment?.id } ?? 0
        let count = images.count
        let next = ((current + offset) % count + count) % count

        ProjectNoteStore.shared.setActiveAttachment(images[next].id, for: key)
        apply(to: window, force: true)

        // Keep an open overview in step, so the two never disagree about what is showing.
        ProjectOverviewController.shared.viewModel?.reloadImages(for: key)
        return true
    }

    // MARK: - Overlay file

    /// Write the per-tab overlay config and return its absolute path.
    ///
    /// One file per session, reused. A stable filename is safe precisely because the renderer's
    /// change detection is pointer-based (see above) — there is no cache to bust.
    ///
    /// With no image the file is written **empty**, which leaves `background-image` at its default
    /// of null. The renderer's `prepBackgroundImage` then unloads the texture, so "no image" is a
    /// real clear rather than a stale picture.
    private func writeOverlay(imagePath: String?, translucentFor motion: Bool, noteKey: String) -> String? {
        let dir = SessionImageStore.surfaceConfigURL
        // Keys are now "project:/Users/..." or "tab:<uuid>", which contain characters that cannot
        // go in a filename. Hash to a stable, safe name; the file is regenerated anyway so the name
        // only has to be consistent, not readable.
        let safe = String(format: "%016llx", UInt64(bitPattern: Int64(noteKey.hashValue)))
        let url = dir.appendingPathComponent("session-\(safe).ghostty")

        var body = ""
        if motion {
            // Ask *this surface only* to draw its background slightly see-through, so the motion
            // layer underneath reads through it. The complement of the still watermark's opacity,
            // so a GIF lands at the same visual strength as a still: 0.15 image → 0.85 background.
            //
            // ⚠️ Per-surface, never app-wide. `background-opacity` in the main config also makes the
            // *window* non-opaque, which would show the desktop through every tab; going through
            // the per-tab overlay leaves the app config — and the opaque glass layer beneath — alone.
            body = """
                background-opacity = \(1.0 - opacity)

                """
        } else if let imagePath {
            body = """
                background-image = \(imagePath)
                background-image-opacity = \(opacity)
                background-image-fit = \(fit)
                background-image-position = center
                background-image-repeat = false

                """
        }

        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try body.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            Self.logger.error("failed writing session overlay config: \(error, privacy: .public)")
            return nil
        }
        return url.path
    }

    // MARK: - Helpers

    /// Terminal windows across every tab group. `NSApp.windows` alone is depth-ordered, which
    /// scrambles tabs — same walk `ProjectOverviewViewModel` uses.
    static func terminalWindows() -> [TerminalWindow] {
        var ordered: [TerminalWindow] = []
        var seen = Set<ObjectIdentifier>()
        for window in NSApp.windows {
            guard window.windowController is TerminalController else { continue }
            for tab in window.tabGroup?.windows ?? [window] {
                guard tab.windowController is TerminalController,
                      let terminalWindow = tab as? TerminalWindow
                else { continue }
                if seen.insert(ObjectIdentifier(tab)).inserted { ordered.append(terminalWindow) }
            }
        }
        return ordered
    }
}
