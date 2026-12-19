import AppKit
import AVFoundation

/// Custom fork: records and plays the voice notes of `TabMemo`. One at a time for the whole app.
@MainActor
final class TabMemoVoice: NSObject, ObservableObject {
    static let shared = TabMemoVoice()

    struct Recording: Equatable { var folder: String; var item: UUID }
    @Published private(set) var recording: Recording?
    @Published private(set) var seconds: Double = 0
    /// 0…1, so he sees that the microphone hears him.
    @Published private(set) var level: Double = 0
    @Published private(set) var playing: UUID?
    @Published private(set) var problem: String?
    @Published private(set) var microphoneIsOff = false

    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var playingIn: ObjectIdentifier?
    private var timer: Timer?
    private var loudest: Float = -160
    private var asking = false

    override private init() {
        super.init()
        // Another tab in front: its own notes count now, not the voice of the last one.
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            guard let tab = note.object as? TerminalWindow else { return }
            MainActor.assumeIsolated { if let at = self.playingIn, at != ObjectIdentifier(tab) { self.stopPlaying() } }
        }
    }

    func record(for owner: TabMemoOwner, title: String?) {
        guard recording == nil, !asking else { return }
        problem = nil
        microphoneIsOff = false
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: begin(owner, title)
        case .notDetermined:
            asking = true
            AVCaptureDevice.requestAccess(for: .audio) { allowed in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    self.asking = false
                    if allowed { self.begin(owner, title) } else { self.off() }
                } }
            }
        default: off()
        }
    }

    private func off() {
        microphoneIsOff = true
        problem = "The microphone is off for this app."
    }

    func openMicrophoneSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }

    private func begin(_ owner: TabMemoOwner, _ title: String?) {
        stopPlaying()
        do {
            let (folder, item) = try TabMemoStore.shared.beginVoice(for: owner, title: title)
            do {
                // CAF, not m4a: what was recorded until a crash can still be played.
                let recorder = try AVAudioRecorder(url: TabMemoStore.shared.url(folder, item.file), settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000,
                ])
                recorder.isMeteringEnabled = true
                guard recorder.record() else { throw CocoaError(.fileWriteUnknown) }
                self.recorder = recorder
            } catch {
                TabMemoStore.shared.remove(folder, item.id)
                throw error
            }
            loudest = -160
            seconds = 0
            recording = Recording(folder: folder, item: item.id)
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in MainActor.assumeIsolated { self.measure() } }
        } catch { problem = "Could not record: \(error.localizedDescription)" }
    }

    private func measure() {
        guard let recorder else { return }
        recorder.updateMeters()
        loudest = max(loudest, recorder.peakPower(forChannel: 0))
        level = min(1, max(0, Double(recorder.averagePower(forChannel: 0) + 50) / 45))
        seconds = recorder.currentTime
    }

    func stopRecording() {
        guard let recording, let recorder else { return }
        measure()
        let length = recorder.currentTime
        recorder.stop()
        timer?.invalidate()
        timer = nil
        self.recorder = nil
        self.recording = nil
        level = 0
        TabMemoStore.shared.endVoice(recording.folder, recording.item, seconds: length)
        if loudest < -60 { problem = "This recording is silent. Is the right microphone chosen?" }
    }

    func togglePlaying(_ folder: String, _ item: TabMemo.Item, in window: TerminalWindow?) {
        if playing == item.id { return stopPlaying() }
        stopPlaying()
        do {
            let player = try AVAudioPlayer(contentsOf: TabMemoStore.shared.url(folder, item.file))
            player.delegate = self
            guard player.play() else { throw CocoaError(.fileReadCorruptFile) }
            self.player = player
            playing = item.id
            playingIn = window.map(ObjectIdentifier.init)
            problem = nil
        } catch { problem = "Could not play it: \(error.localizedDescription)" }
    }

    func stopPlaying() {
        player?.stop()
        player = nil
        playing = nil
        playingIn = nil
    }
}

extension TabMemoVoice: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { MainActor.assumeIsolated { if self.player === player { self.stopPlaying() } } }
    }
}
