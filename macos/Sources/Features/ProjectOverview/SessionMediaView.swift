import AVFoundation
import AppKit
import SwiftUI

/// Custom fork: renders one session attachment — still, GIF or video — inside a Project Overview
/// card.
///
/// 🔴 **This is the only place motion is ever seen.** The watermark behind the terminal is always
/// the still poster frame, because Ghostty's background-image renderer decodes PNG and JPEG only
/// (`renderer/generic.zig:prepBackgroundImage` → `pkg/wuffs`, which ships no other decoder).
/// Animating *there* would need a new Zig decoder plus a per-frame texture re-upload on every
/// surface; animating *here* is an `NSImageView` and an `AVPlayerLayer`. So motion is honoured
/// where it costs nothing and flattened where it would cost a lot.
struct SessionMediaView: View {
    let attachment: ProjectAttachment

    /// Whether to actually play. The grid passes `false` for unselected video cards — ten
    /// `AVPlayer`s decoding at once is a real cost, and a poster frame reads just as well.
    let animates: Bool

    /// Use the 320px sidecar rather than the full image. True everywhere except the hero.
    var usesThumbnail: Bool = false

    var body: some View {
        if animates, let url = SessionImageStore.shared.motionURL(for: attachment) {
            // `.some(...)` spelled out: `attachment.motion` is an Optional, and Swift will not
            // match a bare `case .gif` against one.
            switch attachment.motion {
            case .some(.gif): AnimatedGIFView(url: url)
            case .some(.video): LoopingVideoView(url: url)
            case .none: still
            }
        } else {
            still
        }
    }

    @ViewBuilder
    private var still: some View {
        let image = usesThumbnail
            ? SessionImageStore.shared.thumbnail(for: attachment)
            : SessionImageStore.shared.image(for: attachment)

        if let image {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
        } else {
            // The JSON entry outlived its file. A placeholder makes it obvious *which* image is
            // missing, where rendering nothing would just look like a shorter strip.
            Image(systemName: "questionmark.square.dashed")
                .font(.system(size: 15))
                .foregroundStyle(.tertiary)
        }
    }
}

/// A GIF, animating.
///
/// `NSImageView` plays multi-frame images by itself once `animates` is set — no frame timer, no
/// `CGImageSource` loop, and it honours the GIF's own per-frame delays, which a hand-rolled
/// animation would have to re-implement to avoid playing everything at a uniform speed.
private struct AnimatedGIFView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.animates = true
        view.imageScaling = .scaleProportionallyDown
        view.canDrawSubviewsIntoLayer = true
        // Let the card decide the size; without this the intrinsic image size fights the layout.
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.image = NSImage(contentsOf: url)
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        // Reloading an unchanged GIF would restart it from frame 0 on every SwiftUI update, which
        // in a grid that re-renders on selection means it never gets past the first few frames.
        guard context.coordinator.url != url else { return }
        context.coordinator.url = url
        view.image = NSImage(contentsOf: url)
    }

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    final class Coordinator {
        var url: URL
        init(url: URL) { self.url = url }
    }
}

/// A short video, looping, muted.
///
/// `AVPlayerLooper` over an `AVQueuePlayer` rather than watching for
/// `AVPlayerItemDidPlayToEndTime` and seeking back: the notification approach stutters at the seam
/// because the seek happens after playback has already stopped, and a visible hitch every few
/// seconds in ten cards is worse than no animation at all.
private struct LoopingVideoView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PlayerView {
        let view = PlayerView()
        context.coordinator.attach(to: view, url: url)
        return view
    }

    func updateNSView(_ view: PlayerView, context: Context) {
        guard context.coordinator.url != url else { return }
        context.coordinator.attach(to: view, url: url)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Tears the player down when the card leaves the grid. Without this the decoder keeps running
    /// after the overview is closed, for every video card that was ever shown.
    static func dismantleNSView(_ view: PlayerView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        var url: URL?
        private var player: AVQueuePlayer?
        private var looper: AVPlayerLooper?

        func attach(to view: PlayerView, url: URL) {
            stop()
            self.url = url

            let item = AVPlayerItem(url: url)
            let player = AVQueuePlayer()
            // Muted, always: ten cards is ten audio tracks, and nobody asked for sound from a
            // terminal's project grid.
            player.isMuted = true
            player.actionAtItemEnd = .advance
            self.looper = AVPlayerLooper(player: player, templateItem: item)
            self.player = player

            view.playerLayer.player = player
            view.playerLayer.videoGravity = .resizeAspect
            player.play()
        }

        func stop() {
            player?.pause()
            looper?.disableLooping()
            looper = nil
            player = nil
            url = nil
        }
    }

    /// Layer-backed host for the `AVPlayerLayer`. Backing the view *with* the player layer keeps it
    /// sized to the view automatically; adding it as a sublayer would need manual frame tracking.
    final class PlayerView: NSView {
        override func makeBackingLayer() -> CALayer { AVPlayerLayer() }

        var playerLayer: AVPlayerLayer {
            layer as! AVPlayerLayer
        }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
    }
}
