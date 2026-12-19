import AppKit
import SwiftUI

/// Use this container to achieve a glass effect at the window level.
/// Modifying `NSThemeFrame` can sometimes be unpredictable.
class TerminalViewContainer: NSView {
    private let terminalView: NSView

    /// Background color applied with glass effect
    private(set) var glassEffectView: NSView?
    private var derivedConfig: DerivedConfig?

    var windowThemeFrameView: NSView? {
        window?.contentView?.superview
    }

    var windowCornerRadius: CGFloat? {
        guard let window, window.responds(to: Selector(("_cornerRadius"))) else {
            return nil
        }

        return window.value(forKey: "_cornerRadius") as? CGFloat
    }

    init<Root: View>(@ViewBuilder rootView: () -> Root) {
        self.terminalView = NSHostingView(rootView: rootView())
        super.init(frame: .zero)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The initial content size to use as a fallback before the SwiftUI
    /// view hierarchy has completed layout (i.e. before @FocusedValue
    /// propagates `lastFocusedSurface`). Once the hosting view reports
    /// a valid intrinsic size, this fallback is no longer used.
    var initialContentSize: NSSize?

    override var intrinsicContentSize: NSSize {
        let hostingSize = terminalView.intrinsicContentSize
        // The hosting view returns a valid size once SwiftUI has laid out
        // with the correct idealWidth/idealHeight. Before that (when
        // @FocusedValue hasn't propagated), it returns a tiny default.
        // Fall back to initialContentSize in that case.
        // Custom fork: the vertical tab list sits beside the terminal, so the window grows by its
        // width instead of the terminal losing columns.
        let sidebar: CGFloat = sidebarHost == nil ? 0
            : (TabSidebar.style == .sidebar ? TabSidebar.width : 0) + TabLinesGeometry.stripWidth
            + (memoWidth?.constant ?? 0)
        let banner: CGFloat = bannerHeight?.constant ?? 0
        if let initialContentSize,
           hostingSize.width < initialContentSize.width || hostingSize.height < initialContentSize.height {
            return NSSize(width: initialContentSize.width + sidebar, height: initialContentSize.height + banner)
        }
        return NSSize(width: hostingSize.width + sidebar, height: hostingSize.height + banner)
    }

    private func setup() {
        addSubview(terminalView)
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        terminalLeading = terminalView.leadingAnchor.constraint(equalTo: leadingAnchor)
        terminalTop = terminalView.topAnchor.constraint(equalTo: topAnchor)
        terminalTrailing = terminalView.trailingAnchor.constraint(equalTo: trailingAnchor)
        NSLayoutConstraint.activate([
            terminalTop,
            terminalLeading,
            terminalView.bottomAnchor.constraint(equalTo: bottomAnchor),
            terminalTrailing,
        ])
    }

    // MARK: Vertical tabs (custom fork)

    private var terminalLeading: NSLayoutConstraint!
    private var terminalTop: NSLayoutConstraint!
    private var terminalTrailing: NSLayoutConstraint!
    /// This tab's notes, on the right. See `TabMemo`.
    private var memoWidth: NSLayoutConstraint?
    private var bannerHost: NSView?
    private var bannerHeight: NSLayoutConstraint?
    /// The strip with the two lines, between the sidebar and the terminal. See `TabLines`.
    private(set) var tabLines: TabLinesView?
    private var sidebarHost: NSView?
    private var sidebarWidth: NSLayoutConstraint?
    private var sidebarModel: TabSidebarModel?
    private var sidebarObserver: NSObjectProtocol?

    /// Put the tab banner on top of this tab's terminal, and the vertical list and the two lines on its left. Terminal
    /// windows only — the quick terminal has no tabs. See `TabSidebar` and `TabLines`.
    @MainActor
    func installTabSidebar(for window: TerminalWindow) {
        guard sidebarHost == nil else { return }
        let model = TabSidebarModel(window: window)
        let host = NSHostingView(rootView: TabSidebarView(model: model))
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        let banner = NSHostingView(rootView: TabBannerView(model: model))
        banner.translatesAutoresizingMaskIntoConstraints = false
        banner.sizingOptions = []                  // the height below decides, never the SwiftUI content
        addSubview(banner)
        let lines = TabLinesView()
        lines.translatesAutoresizingMaskIntoConstraints = false
        addSubview(lines)

        let memo = TabMemoHost(model: TabMemoModel(window: window))
        memo.translatesAutoresizingMaskIntoConstraints = false
        memo.sizingOptions = []
        addSubview(memo)
        let notes = memo.widthAnchor.constraint(equalToConstant: TabMemoPanel.isOpen ? TabMemoPanel.openWidth : TabMemoPanel.stripWidth)
        memoWidth = notes
        terminalTrailing.isActive = false
        terminalTrailing = terminalView.trailingAnchor.constraint(equalTo: memo.leadingAnchor)

        terminalLeading.isActive = false
        terminalTop.isActive = false
        let width = host.widthAnchor.constraint(equalToConstant: 0)
        let height = banner.heightAnchor.constraint(equalToConstant: 0)
        terminalLeading = terminalView.leadingAnchor.constraint(equalTo: lines.trailingAnchor)
        terminalTop = terminalView.topAnchor.constraint(equalTo: banner.bottomAnchor)
        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: topAnchor),
            banner.leadingAnchor.constraint(equalTo: leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: trailingAnchor),
            height,
            terminalTop,
            lines.topAnchor.constraint(equalTo: banner.bottomAnchor),
            lines.bottomAnchor.constraint(equalTo: bottomAnchor),
            lines.leadingAnchor.constraint(equalTo: host.trailingAnchor),
            lines.widthAnchor.constraint(equalToConstant: TabLinesGeometry.stripWidth),
            host.topAnchor.constraint(equalTo: banner.bottomAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            width,
            terminalLeading,
            memo.topAnchor.constraint(equalTo: banner.bottomAnchor),
            memo.bottomAnchor.constraint(equalTo: bottomAnchor),
            memo.trailingAnchor.constraint(equalTo: trailingAnchor),
            notes,
            terminalTrailing,
        ])
        sidebarHost = host
        sidebarWidth = width
        sidebarModel = model
        bannerHost = banner
        bannerHeight = height
        tabLines = lines
        model.onCountChange = { [weak self] in self?.syncSidebarVisibility() }
        syncSidebarVisibility()

        sidebarObserver = NotificationCenter.default.addObserver(
            forName: TabSidebar.refreshNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncSidebarVisibility() }
        }
    }

    @MainActor
    private func syncSidebarVisibility() {
        guard let host = sidebarHost, let width = sidebarWidth else { return }
        let style = TabSidebar.style
        host.isHidden = style != .sidebar
        let wide = style == .sidebar ? TabSidebar.width : 0
        if width.constant != wide { width.constant = wide }
        bannerHost?.isHidden = style != .banner
        syncBannerHeight()
        syncMemoWidth()
    }

    /// One row or two, from the number of tabs and the width of the window. Only a real change touches the layout:
    /// it resizes the terminal.
    @MainActor
    private func syncBannerHeight() {
        guard let bannerHeight, let model = sidebarModel else { return }
        let width = bounds.width > 0 ? bounds.width : 800
        let wanted = TabSidebar.style == .banner
            ? TabBannerLayout(count: model.chips.count, available: TabBannerView.room(in: width)).height : 0
        if bannerHeight.constant != wanted { bannerHeight.constant = wanted }
    }

    @MainActor
    private func syncMemoWidth() {
        guard let memoWidth, bounds.width > 0 else { return }
        let wanted = TabMemoPanel.width(in: bounds.width)
        if memoWidth.constant != wanted { memoWidth.constant = wanted }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if bannerHeight != nil { MainActor.assumeIsolated { syncBannerHeight(); syncMemoWidth() } }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateGlassEffectIfNeeded()
        updateGlassEffectTopInsetIfNeeded()
    }

    override func layout() {
        super.layout()
        updateGlassEffectTopInsetIfNeeded()
    }

    func ghosttyConfigDidChange(_ config: Ghostty.Config, preferredBackgroundColor: NSColor?) {
        let newValue = DerivedConfig(config: config, preferredBackgroundColor: preferredBackgroundColor, cornerRadius: windowCornerRadius)
        guard newValue != derivedConfig else { return }
        derivedConfig = newValue
        DispatchQueue.main.async(execute: updateGlassEffectIfNeeded)
    }
}

// MARK: - BaseTerminalController + terminalViewContainer

extension BaseTerminalController {
    var terminalViewContainer: TerminalViewContainer? {
        window?.contentView as? TerminalViewContainer
    }
}

// MARK: Glass

/// An `NSView` that contains a liquid glass background effect and
/// an inactive-window tint overlay.
#if compiler(>=6.2)
@available(macOS 26.0, *)
private class TerminalGlassView: NSView, ObservableObject {
    /// We use this to apply glass effect to background colors
    ///
    struct GlassBackground: View {
        @ObservedObject var model: GlassViewModel

        var body: some View {
            model.color
                .glassEffect(
                    model.glass,
                    in: RoundedRectangle(cornerRadius: model.cornerRadius)
                )
        }
    }

    class GlassViewModel: ObservableObject {
        @Published var backgroundColor: Color = .clear
        @Published var backgroundOpacity: Double = 0
        @Published var cornerRadius: CGFloat = 0
        @Published var glass: Glass = .identity

        /// backgroundColor applied with backgroundOpacity
        var color: Color {
            backgroundColor.opacity(backgroundOpacity)
        }
    }

    private let glassEffectView: NSView
    private var topConstraint: NSLayoutConstraint!
    private let glassViewModel: GlassViewModel

    init(topOffset: CGFloat) {
        let viewModel = GlassViewModel()
        self.glassEffectView = NSHostingView(rootView: GlassBackground(model: viewModel))
        self.glassViewModel = viewModel
        super.init(frame: .zero)

        translatesAutoresizingMaskIntoConstraints = false

        // Glass effect view fills this view.
        glassEffectView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassEffectView)
        topConstraint = glassEffectView.topAnchor.constraint(
            equalTo: topAnchor,
            constant: topOffset
        )
        NSLayoutConstraint.activate([
            topConstraint,
            glassEffectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassEffectView.bottomAnchor.constraint(equalTo: bottomAnchor),
            glassEffectView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Configures the glass, tint color, corner radius.
    func configure(
        glass: Glass,
        backgroundColor: NSColor,
        backgroundOpacity: Double,
        cornerRadius: CGFloat?,
    ) {
        glassViewModel.backgroundColor = Color(backgroundColor)
        glassViewModel.backgroundOpacity = backgroundOpacity
        glassViewModel.cornerRadius = cornerRadius ?? 0
        glassViewModel.glass = glass
    }

    /// Updates the top inset offset for both the glass effect and tint overlay.
    /// Call this when the safe area insets change (e.g., during layout).
    func updateTopInset(_ offset: CGFloat) {
        topConstraint.constant = offset
    }
}
#endif // compiler(>=6.2)

extension TerminalViewContainer {
#if compiler(>=6.2)
    @available(macOS 26.0, *)
    private func addGlassEffectViewIfNeeded() -> TerminalGlassView? {
        if let existed = glassEffectView as? TerminalGlassView {
            updateGlassEffectTopInsetIfNeeded()
            return existed
        }
        guard let themeFrameView = windowThemeFrameView else {
            return nil
        }
        let effectView = TerminalGlassView(topOffset: -themeFrameView.safeAreaInsets.top)
        addSubview(effectView, positioned: .below, relativeTo: terminalView)
        NSLayoutConstraint.activate([
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        glassEffectView = effectView
        return effectView
    }
#endif // compiler(>=6.2)

    private func updateGlassEffectIfNeeded() {
#if compiler(>=6.2)
        guard #available(macOS 26.0, *), let derivedConfig else {
            glassEffectView?.removeFromSuperview()
            glassEffectView = nil
            return
        }
        guard let effectView = addGlassEffectViewIfNeeded() else {
            return
        }

        effectView.configure(
            glass: derivedConfig.glass.official,
            backgroundColor: derivedConfig.backgroundColor,
            backgroundOpacity: derivedConfig.backgroundOpacity,
            cornerRadius: derivedConfig.cornerRadius,
        )
#endif // compiler(>=6.2)
    }

    private func updateGlassEffectTopInsetIfNeeded() {
#if compiler(>=6.2)
        guard
            #available(macOS 26.0, *),
            let effectView = glassEffectView as? TerminalGlassView,
            let themeFrameView = windowThemeFrameView
        else {
            return
        }
        effectView.updateTopInset(-themeFrameView.safeAreaInsets.top)
#endif // compiler(>=6.2)
    }

    struct DerivedConfig: Equatable {
        let glass: BackportGlass
        let backgroundColor: NSColor
        let backgroundOpacity: Double
        let cornerRadius: CGFloat?

        init?(config: Ghostty.Config, preferredBackgroundColor: NSColor?, cornerRadius: CGFloat?) {
            switch config.backgroundBlur {
            case .macosGlassRegular:
                glass = .regular
            case .macosGlassClear:
                glass = .clear
            default:
                return nil
            }
            self.backgroundColor = preferredBackgroundColor ?? NSColor(config.backgroundColor)
            self.backgroundOpacity = config.backgroundOpacity
            self.cornerRadius = cornerRadius
        }
    }
}
