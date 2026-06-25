import AppKit
import Foundation

/// Custom fork: viewer-controlled active-tab color via the ProjectTwitch `!color` command.
///
/// The ProjectTwitch daemon already lets Twitch subs/VIPs recolor the streamer's apps live: it
/// resolves `!color <name|#hex>` to a hex and atomically writes a tiny `stream-color.json` into each
/// app's watched folder (the ProjectCycle VS Code extension + ThinkCanvas). Neither app has a network
/// listener — they just watch a file. This adds Ghostty as a third consumer of the exact same bridge.
///
/// Daemon payload (see ProjectTwitch/scripts/twitch_daemon.py `_cmd_color` / `_write_color_bridge`):
///   set:   {"hex":"#37f910","name":"Toxic Lime","user":"x","reset":false,"durationMs":null,"ts":"…"}
///   reset: {"reset":true,"user":"x","ts":"…"}
///
/// We **poll** the file (the daemon writes atomically via tmp + rename, which breaks fd-level watches),
/// act only when the `ts` changes, map the hex to our 18-color palette, apply it to the **active tab**,
/// and optionally auto-revert after `durationMs`.
final class StreamColorBridge {
    static let shared = StreamColorBridge()

    /// The file the ProjectTwitch daemon writes for Ghostty. MUST match the `GHOSTTY_BRIDGE_FILE`
    /// entry in ProjectTwitch/scripts/twitch_daemon.py.
    static let bridgeURL: URL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ghostty/stream-color.json")

    private var timer: DispatchSourceTimer?
    private var lastTimestamp: String?
    private var revertWork: DispatchWorkItem?

    private struct Payload: Decodable {
        var hex: String?
        var name: String?
        var user: String?
        var reset: Bool?
        var durationMs: Double?
        var ts: String?
    }

    /// Begin watching the bridge file. Idempotent.
    func start() {
        guard timer == nil else { return }

        // Ensure the directory exists so the daemon can write even if Ghostty starts first.
        try? FileManager.default.createDirectory(
            at: Self.bridgeURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)

        // Don't fire on a stale file left from a previous session: seed lastTimestamp so we only
        // react to writes that happen while we're running.
        lastTimestamp = currentTimestamp()

        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 1.0, repeating: 1.0)
        t.setEventHandler { [weak self] in self?.poll() }
        timer = t
        t.resume()
    }

    private func currentTimestamp() -> String? {
        guard let data = try? Data(contentsOf: Self.bridgeURL),
              let payload = try? JSONDecoder().decode(Payload.self, from: data)
        else { return nil }
        return payload.ts
    }

    private func poll() {
        guard let data = try? Data(contentsOf: Self.bridgeURL),
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              let ts = payload.ts,
              ts != lastTimestamp
        else { return }
        lastTimestamp = ts
        apply(payload)
    }

    private func apply(_ payload: Payload) {
        // Any new command cancels a pending timed-revert.
        revertWork?.cancel()
        revertWork = nil

        if payload.reset == true {
            setActiveTabColor(.none)
            return
        }

        guard let hex = payload.hex else { return }
        setActiveTabColor(.closest(toHex: hex))

        // Optional time limit: revert to no color after the duration.
        if let ms = payload.durationMs, ms > 0 {
            let work = DispatchWorkItem { [weak self] in self?.setActiveTabColor(.none) }
            revertWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000.0, execute: work)
        }
    }

    /// Apply a color to whichever terminal window is currently active (its tab is the "active tab").
    /// Falls back to main / first visible terminal window if Ghostty isn't frontmost (the streamer is
    /// usually in another app when a viewer fires `!color`).
    private func setActiveTabColor(_ color: TerminalTabColor) {
        let window = (NSApp.keyWindow as? TerminalWindow)
            ?? (NSApp.mainWindow as? TerminalWindow)
            ?? NSApp.windows.lazy.compactMap { $0 as? TerminalWindow }.first { $0.isVisible }
        window?.tabColor = color
    }
}
