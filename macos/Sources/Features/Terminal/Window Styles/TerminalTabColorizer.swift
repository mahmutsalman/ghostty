import AppKit

/// Slice 1 (custom fork): "whole-tab color fill".
///
/// Upstream Ghostty only shows a tab's assigned color as a small dot in the tab's trailing
/// accessory view (see `TabColorIndicatorView` in `TerminalWindow.swift`). This file extends that
/// so the *entire* tab is tinted with its color, like browser tab colors.
///
/// ## Why an overlay instead of the system background view?
/// The native tab bar (`NSTabBar` / `NSTabButton`) is system-rendered. Ghostty already reaches the
/// *active* tab's private `_backgroundView` for the very-dark-background workaround, but that view
/// only reliably exists for the selected tab and its private ID can change between macOS releases.
/// Coloring every tab that way is fragile. Instead we attach our own click-through overlay subview
/// to each `NSTabButton`: a low-alpha fill across the whole tab plus a saturated bottom bar. The
/// overlay is fully under our control, degrades to a no-op if the tab bar can't be found, and never
/// intercepts clicks (its `hitTest` returns nil so tab selection still works).
///
/// The overlay is re-applied whenever the tab bar is (re)built, a window becomes main, or any tab's
/// color changes — the same lifecycle hooks Ghostty already uses to keep its titlebar tabs in sync.

// MARK: - Overlay View

/// A click-through tint overlay placed behind a tab button's label. Renders a low-alpha fill across
/// the whole tab and a stronger accent bar along the bottom edge.
final class TabColorOverlayView: NSView {
    /// Stable identifier so we can find and reuse a single overlay per tab button (idempotent).
    static let identifier = NSUserInterfaceItemIdentifier("com.ghostty.custom.tabColorOverlay")

    /// Alpha applied to the full-tab fill. Kept low so the tab title stays readable in light & dark.
    private static let fillAlpha: CGFloat = 0.18

    /// Height of the saturated accent bar along the bottom of the tab.
    private static let barHeight: CGFloat = 3

    private let fillLayer = CALayer()
    private let barLayer = CALayer()

    /// The currently displayed color. `nil` means "no color" and the overlay renders nothing.
    var tabColor: NSColor? {
        didSet {
            guard tabColor != oldValue else { return }
            apply()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(fillLayer)
        layer?.addSublayer(barLayer)
        autoresizingMask = [.width, .height]
        apply()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Pass all mouse events through to the underlying tab button so selection/drag still work.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        // Disable implicit animations: tab buttons resize frequently and we don't want flicker.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.frame = bounds
        barLayer.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.barHeight)
        CATransaction.commit()
    }

    private func apply() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let tabColor {
            fillLayer.backgroundColor = tabColor.withAlphaComponent(Self.fillAlpha).cgColor
            barLayer.backgroundColor = tabColor.cgColor
            isHidden = false
        } else {
            fillLayer.backgroundColor = NSColor.clear.cgColor
            barLayer.backgroundColor = NSColor.clear.cgColor
            isHidden = true
        }
        CATransaction.commit()
    }
}

// MARK: - Per-tab-button application

extension NSView {
    /// Find an existing color overlay attached to this tab button, if any.
    fileprivate var tabColorOverlay: TabColorOverlayView? {
        subviews.first { $0 is TabColorOverlayView } as? TabColorOverlayView
    }

    /// Apply (or clear) the whole-tab color overlay on this tab button view. Idempotent: reuses the
    /// existing overlay if present, and inserts behind all other subviews so the label stays on top.
    fileprivate func applyTabColorOverlay(_ color: NSColor?) {
        if let existing = tabColorOverlay {
            existing.frame = bounds
            existing.tabColor = color
            return
        }

        // Nothing to do if there's no color and no existing overlay.
        guard color != nil else { return }

        let overlay = TabColorOverlayView(frame: bounds)
        overlay.tabColor = color
        // Insert at the very back so the system-drawn label/close button render above the tint.
        if let first = subviews.first {
            addSubview(overlay, positioned: .below, relativeTo: first)
        } else {
            addSubview(overlay)
        }
    }
}

// MARK: - Window-level orchestration

extension TerminalWindow {
    /// Color every tab in this window's tab group according to each tabbed window's `tabColor`.
    ///
    /// Only the *main* window in a tab group actually hosts the visible `NSTabBar`, so this walks the
    /// tab buttons on whichever window currently owns the bar and maps them, in visual (left→right)
    /// order, to the tab group's windows in the same order. Safe to call at any time — it no-ops if
    /// there's no tab bar yet.
    func updateTabColors() {
        guard let tabGroup = self.tabGroup else { return }
        let windows = tabGroup.windows

        // The tab bar lives on the main window. Find it; fall back to self.
        let host = windows.first { $0.isMainWindow } as? TerminalWindow ?? self
        let buttons = host.tabButtonsInVisualOrder()
        guard !buttons.isEmpty else { return }

        for (index, button) in buttons.enumerated() {
            guard index < windows.count else { break }
            let color = (windows[index] as? TerminalWindow)?.tabColor.displayColor
            button.applyTabColorOverlay(color)
        }
    }

    /// Re-color the whole tab group. Call this when *any* window's color changes, since the change
    /// must be reflected on the (possibly different) window that hosts the tab bar.
    func updateTabColorsAcrossGroup() {
        guard let tabGroup = self.tabGroup else {
            // Single window (no group): still try, harmless.
            updateTabColors()
            return
        }
        // Run once on the bar-hosting (main) window.
        let host = tabGroup.windows.first { $0.isMainWindow } as? TerminalWindow
        (host ?? self).updateTabColors()
    }
}

// MARK: - Per-terminal background tint (Slice 3)

/// A click-through low-alpha wash placed over a window's terminal area so the terminal itself carries
/// its project color, not just the tab. Kept subtle so terminal text stays readable.
final class SurfaceTintOverlayView: NSView {
    static let identifier = NSUserInterfaceItemIdentifier("com.ghostty.custom.surfaceTint")

    /// Alpha of the wash over the terminal. Low so text contrast is preserved.
    private static let tintAlpha: CGFloat = 0.10

    var tintColor: NSColor? {
        didSet {
            guard tintColor != oldValue else { return }
            apply()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
        wantsLayer = true
        autoresizingMask = [.width, .height]
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Pass mouse events through to the terminal so selection/clicks still work.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func apply() {
        if let tintColor {
            layer?.backgroundColor = tintColor.withAlphaComponent(Self.tintAlpha).cgColor
            isHidden = false
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            isHidden = true
        }
    }
}

extension TerminalWindow {
    /// Add/update/remove the terminal-area color wash for this window based on its `tabColor`.
    /// Idempotent: reuses a single overlay pinned on top of the content view.
    func updateSurfaceTint() {
        guard let contentView = self.contentView else { return }
        let color = tabColor.displayColor

        let existing = contentView.subviews.first { $0 is SurfaceTintOverlayView } as? SurfaceTintOverlayView
        if let existing {
            existing.frame = contentView.bounds
            existing.tintColor = color
            // Keep it on top so SwiftUI re-layouts don't bury it.
            existing.removeFromSuperview()
            contentView.addSubview(existing)
            return
        }

        guard color != nil else { return }
        let overlay = SurfaceTintOverlayView(frame: contentView.bounds)
        overlay.tintColor = color
        contentView.addSubview(overlay) // last = on top; hitTest passes clicks through
    }
}
