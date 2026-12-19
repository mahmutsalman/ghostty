import AppKit
import SwiftUI

/// Custom fork: WindowDeck's two lines, for tabs (his ask 2026-12-19). In the strip at the left of every terminal:
///
/// - the grey line: hovering opens a card with Recent / Most used / ⭐;
/// - the line below it: touching the blue half goes to the tab before (A ⇄ B), the orange half round the last three.
///
/// 🔴 ONE watcher for the whole app. Every tab is a window with a strip of its own, and after a switch another strip is
/// under the mouse, which has not moved: state kept per strip would switch again and again.
@MainActor
final class TabLines {
    static let shared = TabLines()

    private static let interval: TimeInterval = 0.05, dwell: TimeInterval = 0.12, linger: TimeInterval = 0.25

    private var timer: Timer?
    private var touch = LineTouch()
    private var hotSince: Date?, outSince: Date?
    private weak var cardWindow: TerminalWindow?
    private weak var hotView: TabLinesView?

    func start() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { TabLines.shared.run() }
        }
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { TabLines.shared.pause() }
        }
        if NSApp.isActive { run() }
    }

    private func run() {
        guard timer == nil else { return }
        // ⌘-Tab into Ghostty with the mouse resting on the line is not a touch.
        _ = touch.tick(inside: true)
        let timer = Timer(timeInterval: Self.interval, repeats: true) { _ in
            MainActor.assumeIsolated { TabLines.shared.tick() }
        }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func pause() {
        timer?.invalidate()
        timer = nil
        closeCard()
        setHot(nil, .none)
    }

    // MARK: Watching the mouse

    private func tick() {
        let mouse = NSEvent.mouseLocation
        // Cheap first: is the mouse in the strip (or the open card) of one of our front windows at all?
        guard let window = front(at: mouse), let view = window.tabLines, let at = view.point(mouse) else {
            return away()
        }
        let lines = TabLinesGeometry.lines(height: view.bounds.height)
        let onBack = TabLinesGeometry.hot(lines.back).contains(at), onCard = TabLinesGeometry.hot(lines.card).contains(at)

        // A question ("Close Tab?") is open, or he is selecting text or dragging: the lines do nothing, and a mouse
        // resting on the line when that ends is not a touch either.
        let busy = NSEvent.pressedMouseButtons != 0 || NSApp.modalWindow != nil
            || asks(window)
        let touched = touch.tick(inside: onBack)
        let inCard = cardWindow === window && cardFrame(view).contains(at)
        if busy {
            // Pressing the button ON the card is a click on one of its rows: closing it now would eat the click.
            if !inCard || NSEvent.pressedMouseButtons == 0 { closeCard() }
            setHot(nil, .none)
            return
        }

        setHot(view, onBack ? .back : onCard ? .card : .none)
        if touched {
            closeCard()
            goBack(in: window, of: TabLinesGeometry.count(atY: at.y, line: lines.back))
            return
        }

        if onCard {
            outSince = nil
            if hotSince == nil { hotSince = Date() }
            if cardWindow !== window, Date().timeIntervalSince(hotSince!) >= Self.dwell { openCard(in: window) }
        } else if inCard {
            outSince = nil
        } else {
            away()
        }
    }

    /// The mouse is neither on the first line nor in its card.
    private func away() {
        hotSince = nil
        noteLeftBackLine()
        guard cardWindow != nil else { return }
        if outSince == nil { outSince = Date() }
        if Date().timeIntervalSince(outSince!) > Self.linger { closeCard() }
    }

    /// The open card, in the strip's own coordinates, a little larger so its edge is not a cliff.
    private func cardFrame(_ view: TabLinesView) -> CGRect {
        guard let card = view.card else { return .null }
        return card.convert(card.bounds, to: view).insetBy(dx: -6, dy: -6)
    }

    /// The touch is over only when the mouse is really off the second line (`away` also runs while it is on it).
    private func noteLeftBackLine() {
        let mouse = NSEvent.mouseLocation
        if let window = front(at: mouse), let view = window.tabLines, let at = view.point(mouse),
           TabLinesGeometry.hot(TabLinesGeometry.lines(height: view.bounds.height).back).contains(at) { return }
        setHot(nil, .none)
        _ = touch.tick(inside: false)
    }

    /// Our terminal window under the mouse, and only when nothing of another window covers it there.
    private func front(at mouse: CGPoint) -> TerminalWindow? {
        guard NSApp.windows.contains(where: { $0 is TerminalWindow && $0.isVisible && $0.frame.contains(mouse) }) else { return nil }
        return NSApp.window(withWindowNumber: NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: 0)) as? TerminalWindow
    }

    private func asks(_ window: TerminalWindow) -> Bool {
        (window.tabGroup?.windows ?? [window]).contains { $0.attachedSheet != nil }
    }

    private func setHot(_ view: TabLinesView?, _ part: TabLinesView.Part) {
        if hotView !== view { hotView?.hot = .none }
        hotView = view
        view?.hot = part
    }

    // MARK: Switching

    /// This window's tabs. With 🎯 Focus on, only the ones he sees (and the one in front).
    static func tabs(of window: TerminalWindow) -> [(id: TerminalWindow, key: String)] {
        let group: [NSWindow] = window.tabGroup?.windows ?? [window]
        let tabs: [TerminalWindow] = group.compactMap { $0 as? TerminalWindow }
        let all: [(id: TerminalWindow, key: String)] = tabs.map { (id: $0, key: TabUseStore.shared.currentKey(of: $0)) }
        let store = ClaudeSessionNames.shared
        guard store.focusOn, all.contains(where: { store.focus.contains($0.key) }) else { return all }
        return all.filter { store.focus.contains($0.key) || $0.id === window }
    }

    private func goBack(in window: TerminalWindow, of count: Int) {
        guard let tab = TabRecency.previous(Self.tabs(of: window), front: window, uses: TabUseStore.shared.uses, of: count) else {
            NSSound.beep()
            return
        }
        TabSidebar.show(tab)
    }

    // MARK: The card

    private func openCard(in window: TerminalWindow) {
        closeCard()
        guard let view = window.tabLines, let container = view.superview else { return }
        let model = TabCardModel(window: window)
        let host = NSHostingView(rootView: TabCardView(model: model) { [weak self] in self?.closeCard() })
        let size = CGSize(width: TabCardView.width, height: model.height)
        let line = container.convert(TabLinesGeometry.lines(height: view.bounds.height).card, from: view)
        let area = container.convert(view.bounds, from: view)
        let y = min(max(line.midY - size.height / 2, area.minY + 4), max(area.minY + 4, area.maxY - size.height - 4))
        host.frame = CGRect(x: area.maxX, y: y, width: min(size.width, container.bounds.width - area.maxX - 4), height: size.height)
        container.addSubview(host)
        view.card = host
        cardWindow = window
        outSince = nil
    }

    private func closeCard() {
        hotSince = nil
        outSince = nil
        guard let window = cardWindow else { return }
        let view = window.tabLines
        view?.card?.removeFromSuperview()
        view?.card = nil
        cardWindow = nil
    }
}

private extension TerminalWindow {
    var tabLines: TabLinesView? { (contentView as? TerminalViewContainer)?.tabLines }
}

/// The strip itself: draws the two lines. Clicks on it do nothing.
final class TabLinesView: NSView {
    enum Part { case none, card, back }
    var hot: Part = .none { didSet { if hot != oldValue { needsDisplay = true } } }
    var card: NSView?

    /// A screen point in this view, or nil when the window is not on screen.
    func point(_ screen: CGPoint) -> CGPoint? {
        guard let window else { return nil }
        return convert(window.convertPoint(fromScreen: screen), from: nil)
    }

    override func mouseDown(with event: NSEvent) {}
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityIdentifier() -> String { "TabLines" }
    override func accessibilityLabel() -> String? { "Last tabs" }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
        bounds.fill()
        let lines = TabLinesGeometry.lines(height: bounds.height)
        func pill(_ r: CGRect, hot: Bool) -> NSBezierPath {
            let r = hot ? r.insetBy(dx: -2, dy: 0) : r
            return NSBezierPath(roundedRect: r, xRadius: r.width / 2, yRadius: r.width / 2)
        }
        NSColor.labelColor.withAlphaComponent(hot == .card ? 0.9 : 0.45).setFill()
        pill(lines.card, hot: hot == .card).fill()

        let back = pill(lines.back, hot: hot == .back), strength: CGFloat = hot == .back ? 1 : 0.75
        NSGraphicsContext.saveGraphicsState()
        back.addClip()
        NSColor(red: 0.45, green: 0.72, blue: 1, alpha: strength).setFill()
        lines.back.insetBy(dx: -2, dy: 0).fill()
        NSColor(red: 1, green: 0.62, blue: 0.25, alpha: strength).setFill()
        var lower = lines.back.insetBy(dx: -2, dy: 0)
        lower.size.height /= 2
        lower.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}
