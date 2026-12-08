import AVFoundation
import Observation

/// Owns the microphone take: permission, audio session, metering and the
/// auto-stop at the maximum length.
///
/// The permission prompt is requested only from `requestPermission()`, which the
/// editor calls when the user taps Record — never at launch or when the screen
/// opens (HIG privacy rule).
@MainActor
@Observable
final class SoundRecorder: NSObject {
    private(set) var isRecording = false
    private(set) var elapsed: TimeInterval = 0
    /// Normalized `0...1` input level for the live meter.
    private(set) var level: Double = 0
    var maxDuration: TimeInterval = SoundClip.maxDuration

    /// Fired when the take reaches `maxDuration` (haptic is the view's job).
    var onAutoStop: ((URL) -> Void)?
    /// Fired when a call or another app interrupted the session. The partial
    /// take is kept and handed back so the editor can show a banner.
    var onInterruption: ((URL) -> Void)?

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var outputURL: URL?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Requests microphone access. The system shows the prompt the first time;
    /// afterwards this resolves with the stored decision.
    func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    /// Starts a take in the app's temp directory. Throws with a user-facing
    /// reason when the session or recorder cannot start.
    func start() throws {
        guard !isRecording else { return }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
        } catch {
            throw SoundExportError.recordingFailed(error.localizedDescription)
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("take-\(UUID().uuidString)")
            .appendingPathExtension("m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 48_000.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]

        do {
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            recorder.delegate = self
            guard recorder.record() else {
                throw SoundExportError.recordingFailed(String(localized: "The microphone is busy."))
            }
            self.recorder = recorder
            self.outputURL = url
            isRecording = true
            elapsed = 0
            level = 0
            startTimer()
        } catch let error as SoundExportError {
            deactivateSession()
            throw error
        } catch {
            deactivateSession()
            throw SoundExportError.recordingFailed(error.localizedDescription)
        }
    }

    /// Stops and returns the take. The caller owns the file from here on.
    @discardableResult
    func stop() -> URL? {
        guard isRecording, let recorder else { return nil }
        elapsed = max(elapsed, recorder.currentTime)
        recorder.stop()
        stopTimer()
        isRecording = false
        level = 0
        deactivateSession()

        let url = outputURL
        self.recorder = nil
        self.outputURL = nil
        return url
    }

    /// Stops and deletes the take (Cancel / Re-record discard).
    func cancel() {
        let url = stop()
        if let url { try? FileManager.default.removeItem(at: url) }
        elapsed = 0
    }

    // MARK: - Timer

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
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
        guard let recorder, isRecording else { return }
        recorder.updateMeters()
        elapsed = recorder.currentTime

        // averagePower is -160 dB (silence) to 0 dB (peak).
        let power = Double(recorder.averagePower(forChannel: 0))
        level = min(max((power + 60) / 60, 0), 1)

        if elapsed >= maxDuration {
            if let url = stop() {
                onAutoStop?(url)
            }
        }
    }

    // MARK: - Session

    private func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw),
              type == .began else { return }
        if let url = stop() {
            onInterruption?(url)
        }
    }
}

extension SoundRecorder: AVAudioRecorderDelegate {}
