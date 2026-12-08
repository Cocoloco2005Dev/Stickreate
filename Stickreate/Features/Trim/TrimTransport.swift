import SwiftUI
import UIKit
import AVFoundation

// One custom transport for both editors. There are no native playback
// controls: a tap on the stage toggles play, and the timeline's playhead is the
// position indicator.

// MARK: - Player layer host

final class PlayerContainerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        // layerClass guarantees the type.
        layer as! AVPlayerLayer
    }
}

/// Renders an `AVPlayer` in a bare `AVPlayerLayer`, aspect-fit. No controls.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
}

// MARK: - Video transport

enum TrimPlayerError: LocalizedError {
    case notPlayable

    var errorDescription: String? {
        switch self {
        case .notPlayable: "This video can't be played on this device."
        }
    }
}

/// Plays the selected range of a video in a loop.
///
/// - Seeks use a 1/30 s tolerance and are coalesced: while one runs, only the
///   latest request is kept, and at least 50 ms pass between seeks.
/// - The loop boundary observer is rebuilt only when a drag ends.
@MainActor
@Observable
final class TrimPlayer {
    /// The user's intent: playing or paused. Not derived from buffering.
    private(set) var isPlaying = false
    private(set) var isReady = false

    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored let clock = TrimClock()

    @ObservationIgnored private var lower: TimeInterval = 0
    @ObservationIgnored private var upper: TimeInterval = 0
    @ObservationIgnored private var tickToken: Any?
    @ObservationIgnored private var loopToken: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var seekTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSeek: TimeInterval?
    @ObservationIgnored private var resumeAfterSeek = false
    @ObservationIgnored private var resumeAfterScrub = false
    @ObservationIgnored private var isRestarting = false

    private static let tolerance = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)

    // MARK: Loading

    func load(asset: AVAsset, lower: TimeInterval, upper: TimeInterval, autoplay: Bool) async throws {
        guard try await asset.load(.isPlayable) else { throw TrimPlayerError.notPlayable }

        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        player.isMuted = true
        player.actionAtItemEnd = .pause

        self.lower = lower
        self.upper = upper
        clock.playhead = lower
        installObservers(item: item)
        installLoopObserver()
        isReady = true

        pendingSeek = lower
        resumeAfterSeek = autoplay
        isPlaying = autoplay
        drainSeeks()
    }

    // MARK: Transport

    func play() {
        guard isReady else { return }
        isPlaying = true
        let position = clock.playhead
        if position >= upper - 0.05 || position < lower - 0.05 {
            pendingSeek = lower
            resumeAfterSeek = true
            drainSeeks()
        } else {
            player.play()
        }
    }

    func pause() {
        isPlaying = false
        resumeAfterSeek = false
        player.pause()
    }

    func toggle() {
        if isPlaying { pause() } else { play() }
    }

    // MARK: Scrubbing

    func beginScrub() {
        resumeAfterScrub = isPlaying
        pause()
        player.currentItem?.cancelPendingSeeks()
    }

    func scrub(to time: TimeInterval) {
        clock.playhead = time
        pendingSeek = time
        drainSeeks()
    }

    /// The drag ended. Rebuild the loop boundary once, go back to the start of
    /// the selection and pick up playing if it was playing before.
    func commitSelection(lower: TimeInterval, upper: TimeInterval) {
        self.lower = lower
        self.upper = upper
        installLoopObserver()
        pendingSeek = lower
        clock.playhead = lower
        if resumeAfterScrub {
            resumeAfterScrub = false
            resumeAfterSeek = true
            isPlaying = true
        }
        drainSeeks()
    }

    func teardown() {
        player.pause()
        isPlaying = false
        resumeAfterSeek = false
        pendingSeek = nil
        seekTask?.cancel()
        seekTask = nil
        player.currentItem?.cancelPendingSeeks()
        if let tickToken { player.removeTimeObserver(tickToken) }
        tickToken = nil
        if let loopToken { player.removeTimeObserver(loopToken) }
        loopToken = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player.replaceCurrentItem(with: nil)
        isReady = false
    }

    // MARK: Seeks

    /// Runs the latest pending seek, then waits 50 ms before the next one.
    private func drainSeeks() {
        guard seekTask == nil else { return }
        seekTask = Task { [weak self] in
            while !Task.isCancelled, let self, let target = self.pendingSeek {
                self.pendingSeek = nil
                _ = await self.player.seek(
                    to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: Self.tolerance,
                    toleranceAfter: Self.tolerance
                )
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self, !Task.isCancelled else { return }
            self.seekTask = nil
            if self.resumeAfterSeek {
                self.resumeAfterSeek = false
                self.player.play()
            }
        }
    }

    // MARK: Observers

    private func installObservers(item: AVPlayerItem) {
        tickToken = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1.0 / 15.0, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.loopIfPlaying() }
        }
    }

    /// Rebuilt only from `load` and `commitSelection`.
    private func installLoopObserver() {
        if let loopToken {
            player.removeTimeObserver(loopToken)
            self.loopToken = nil
        }
        guard upper > lower else { return }
        let boundary = NSValue(time: CMTime(seconds: upper, preferredTimescale: 600))
        loopToken = player.addBoundaryTimeObserver(forTimes: [boundary], queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.loopIfPlaying() }
        }
    }

    private func tick(_ time: CMTime) {
        let seconds = time.seconds
        guard seconds.isFinite, isPlaying else { return }
        if seconds >= upper {
            loopIfPlaying()
        } else {
            clock.playhead = max(seconds, lower)
        }
    }

    private func loopIfPlaying() {
        guard isPlaying, !isRestarting else { return }
        isRestarting = true
        clock.playhead = lower
        pendingSeek = lower
        resumeAfterSeek = true
        drainSeeks()
        // The flag clears once the seek task has run; a tick during the seek
        // must not queue a second restart.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            self?.isRestarting = false
        }
    }
}

// MARK: - GIF transport

/// Plays the selected frames of a decoded GIF in a loop. The timer is a task
/// that only exists while playing and sleeps for each frame's real delay.
@MainActor
@Observable
final class GIFPlayback {
    private(set) var frames: [Frame] = []
    private(set) var index = 0
    private(set) var isPlaying = false

    @ObservationIgnored let clock = TrimClock()

    @ObservationIgnored private var starts: [TimeInterval] = []
    @ObservationIgnored private var range: Range<Int> = 0..<0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var resumeAfterScrub = false

    var duration: TimeInterval {
        frames.reduce(0) { $0 + max($1.duration, 0) }
    }

    var currentImage: UIImage? {
        frames.indices.contains(index) ? frames[index].image : nil
    }

    func load(_ frames: [Frame], lower: TimeInterval, upper: TimeInterval) {
        self.frames = frames
        var elapsed = 0.0
        starts = frames.map { frame in
            defer { elapsed += max(frame.duration, 0) }
            return elapsed
        }
        index = 0
        clock.playhead = 0
        setRange(lower: lower, upper: upper)
        show(range.lowerBound)
    }

    func play() {
        guard !range.isEmpty else { return }
        isPlaying = true
        if !range.contains(index) { show(range.lowerBound) }

        task?.cancel()
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = self?.currentDelay() else { return }
                try? await Task.sleep(for: .seconds(delay))
                if Task.isCancelled { return }
                self?.advance()
            }
        }
    }

    func pause() {
        isPlaying = false
        task?.cancel()
        task = nil
    }

    func toggle() {
        if isPlaying { pause() } else { play() }
    }

    func beginScrub() {
        resumeAfterScrub = isPlaying
        pause()
    }

    func scrub(to time: TimeInterval) {
        show(frameIndex(at: time))
    }

    func commitSelection(lower: TimeInterval, upper: TimeInterval) {
        setRange(lower: lower, upper: upper)
        if !range.contains(index) { show(range.lowerBound) }
        if resumeAfterScrub {
            resumeAfterScrub = false
            play()
        }
    }

    // MARK: Private

    private func setRange(lower: TimeInterval, upper: TimeInterval) {
        guard !frames.isEmpty, upper >= lower else {
            range = 0..<0
            return
        }
        range = StickerFactory.frameRange(
            for: lower...upper,
            durations: frames.map(\.duration)
        )
    }

    private func currentDelay() -> TimeInterval {
        guard frames.indices.contains(index) else { return 0.1 }
        return max(frames[index].duration, Limits.minFrameDuration)
    }

    private func advance() {
        guard !range.isEmpty else { return }
        let next = index + 1
        show(next >= range.upperBound || next < range.lowerBound ? range.lowerBound : next)
    }

    private func show(_ newIndex: Int) {
        guard frames.indices.contains(newIndex) else { return }
        index = newIndex
        clock.playhead = starts[newIndex]
    }

    private func frameIndex(at time: TimeInterval) -> Int {
        guard !frames.isEmpty else { return 0 }
        for (position, start) in starts.enumerated().reversed() where time >= start {
            return position
        }
        return 0
    }
}

// MARK: - Stage tap to play

/// Tap anywhere on the stage to play or pause. A glass play glyph shows while
/// paused; it is the only control drawn on the stage.
struct TrimPlayToggle: ViewModifier {
    let isPlaying: Bool
    let toggle: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                if !isPlaying {
                    Image(systemName: "play.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .frame(width: 64, height: 64)
                        .glassEffect(.regular, in: Circle())
                        .allowsHitTesting(false)
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
            .animation(reduceMotion ? nil : DS.Motion.quick, value: isPlaying)
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Preview")
            .accessibilityValue(isPlaying ? "Playing" : "Paused")
            .accessibilityHint("Double tap to play or pause")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, toggle)
    }
}

extension View {
    func trimPlayToggle(isPlaying: Bool, toggle: @escaping () -> Void) -> some View {
        modifier(TrimPlayToggle(isPlaying: isPlaying, toggle: toggle))
    }
}
