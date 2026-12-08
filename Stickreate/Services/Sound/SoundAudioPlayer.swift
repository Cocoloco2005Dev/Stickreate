import AVFoundation
import Observation

/// Plays the editor's working audio, looping inside the trim window so the
/// animation preview and the sound stay together.
///
/// The editor previews the *source* take (AAC/M4A/recording), never the encoded
/// Ogg companion: AVFoundation cannot decode the Ogg container.
@MainActor
@Observable
final class SoundAudioPlayer {
    private(set) var isPlaying = false
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0

    var volume: Double = 1 {
        didSet {
            player?.volume = Float(min(max(volume, 0), 1))
        }
    }

    /// Fired each time playback wraps back to the start of the trim window.
    var onLoop: (() -> Void)?

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var range: SoundRange = .empty

    /// Loads a decodable file. Returns false (and clears playback) when the
    /// file's container isn't playable.
    @discardableResult
    func load(url: URL) -> Bool {
        stop()
        guard let player = try? AVAudioPlayer(contentsOf: url) else {
            clear()
            return false
        }
        return adopt(player)
    }

    @discardableResult
    func load(data: Data) -> Bool {
        stop()
        guard let player = try? AVAudioPlayer(data: data) else {
            clear()
            return false
        }
        return adopt(player)
    }

    func play(range: SoundRange) {
        guard let player else { return }
        self.range = range
        // Playback-only session while previewing; the recorder owns the
        // play-and-record category for its take.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
        if player.currentTime < range.start || player.currentTime >= range.end {
            player.currentTime = range.start
        }
        player.play()
        isPlaying = true
        startTimer()
    }

    func pause() {
        player?.pause()
        isPlaying = false
        stopTimer()
    }

    func stop() {
        player?.stop()
        player?.currentTime = 0
        isPlaying = false
        currentTime = 0
        stopTimer()
    }

    func seek(to time: TimeInterval) {
        guard let player else { return }
        let clamped = min(max(time, 0), duration)
        player.currentTime = clamped
        currentTime = clamped
    }

    // MARK: - Internals

    private func adopt(_ player: AVAudioPlayer) -> Bool {
        player.prepareToPlay()
        player.volume = Float(min(max(volume, 0), 1))
        self.player = player
        duration = player.duration
        currentTime = 0
        return true
    }

    private func clear() {
        player = nil
        duration = 0
        currentTime = 0
        isPlaying = false
        stopTimer()
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard let player, isPlaying else { return }
        currentTime = player.currentTime

        guard range.duration > 0 else {
            if !player.isPlaying {
                isPlaying = false
                stopTimer()
            }
            return
        }

        if currentTime >= range.end - 0.01 || !player.isPlaying {
            if currentTime >= range.end - 0.01 {
                player.currentTime = range.start
                player.play()
                currentTime = range.start
                onLoop?()
            } else {
                isPlaying = false
                stopTimer()
            }
        }
    }
}
