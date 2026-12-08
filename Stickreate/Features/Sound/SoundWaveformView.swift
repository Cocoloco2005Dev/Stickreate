import SwiftUI

/// Waveform with a draggable trim window. Content layer (opaque, never glass).
///
/// Visual language matches the filmstrip: dimmed outside the window, a
/// two-point border, two edge handles, a playhead. The whole surface carries
/// the drag gesture; the edges take priority over moving the window.
struct SoundWaveformView: View {
    let samples: [Float]
    /// Length of the audio represented by the bars.
    let duration: TimeInterval
    let playhead: TimeInterval
    @Binding var lower: TimeInterval
    @Binding var upper: TimeInterval
    /// Longest window allowed (animation length, settings, 10 s).
    let maxSpan: TimeInterval
    /// False while "Match Video Trim" locks the window to the video's range.
    let isEnabled: Bool
    let onScrub: (TimeInterval) -> Void

    @State private var activeHandle: Handle?
    @State private var initialLower: TimeInterval = 0
    @State private var initialUpper: TimeInterval = 0
    @State private var moveStartTime: TimeInterval = 0

    private enum Handle {
        case lower
        case upper
        case move
    }

    private let height: CGFloat = 96
    private let maxGrab: CGFloat = 28

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let lowerX = x(for: lower, width: width)
            let upperX = max(lowerX, x(for: upper, width: width))

            ZStack(alignment: .leading) {
                bars
                    .frame(width: width, height: height)
                    .clipped()

                // Dim everything outside the selected window.
                Path { path in
                    path.addRect(CGRect(x: 0, y: 0, width: width, height: height))
                    path.addRoundedRect(
                        in: CGRect(x: lowerX, y: 0, width: max(0, upperX - lowerX), height: height),
                        cornerSize: CGSize(width: 6, height: 6)
                    )
                }
                .fill(Color.black.opacity(0.28), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary, lineWidth: 2)
                    .frame(width: max(0, upperX - lowerX), height: height)
                    .offset(x: lowerX)
                    .allowsHitTesting(false)

                handle.position(x: lowerX, y: height / 2)
                handle.position(x: upperX, y: height / 2)

                playheadMarker
                    .position(
                        x: x(for: min(max(playhead, 0), max(duration, 0.001)), width: width),
                        y: height / 2
                    )
                    .allowsHitTesting(false)
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.thumb, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.thumb, style: .continuous)
                    .strokeBorder(.quaternary, lineWidth: 0.5)
            }
            .contentShape(Rectangle())
            .gesture(
                dragGesture(width: width, lowerX: lowerX, upperX: upperX)
            )
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityIdentifier("sound.trimWindow")
        .accessibilityLabel("Sound trim")
        .accessibilityValue(Text("\(seconds(lower)) to \(seconds(upper)) seconds"))
        .accessibilityHint(isEnabled
            ? "Swipe up or down to move the selection, or use the actions to resize an edge"
            : "Matches the video trim. Turn off Match Video Trim to change it."
        )
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudgeWindow(by: 0.1)
            case .decrement: nudgeWindow(by: -0.1)
            @unknown default: break
            }
        }
        .accessibilityAction(named: Text("Extend start")) { nudgeStart(by: -0.1) }
        .accessibilityAction(named: Text("Shorten start")) { nudgeStart(by: 0.1) }
        .accessibilityAction(named: Text("Extend end")) { nudgeEnd(by: 0.1) }
        .accessibilityAction(named: Text("Shorten end")) { nudgeEnd(by: -0.1) }
    }

    // MARK: - Drawing

    @ViewBuilder
    private var bars: some View {
        if samples.isEmpty {
            placeholderBars
        } else {
            Canvas { context, size in
                guard size.width > 0, !samples.isEmpty else { return }
                let slot = size.width / CGFloat(samples.count)
                let barWidth = max(1, slot - 1)
                for (index, value) in samples.enumerated() {
                    let amplitude = CGFloat(min(max(value, 0), 1))
                    let barHeight = max(2, amplitude * (size.height - 10))
                    let rect = CGRect(
                        x: CGFloat(index) * slot,
                        y: (size.height - barHeight) / 2,
                        width: barWidth,
                        height: barHeight
                    )
                    context.fill(Path(rect), with: .color(.secondary.opacity(0.7)))
                }
            }
        }
    }

    /// Redacted bar pattern while the samples decode.
    private var placeholderBars: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<40, id: \.self) { index in
                Capsule()
                    .fill(.quaternary)
                    .frame(width: 3, height: CGFloat(14 + (index * 37) % 38))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true)
    }

    private var handle: some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(Color.primary)
            .frame(width: 6, height: height)
            .shadow(color: .black.opacity(0.25), radius: 2)
            .accessibilityHidden(true)
    }

    private var playheadMarker: some View {
        VStack(spacing: 0) {
            Circle()
                .fill(DS.ColorRole.accent)
                .frame(width: 8, height: 8)
            Rectangle()
                .fill(DS.ColorRole.accent)
                .frame(width: 2)
        }
        .frame(height: height)
        .shadow(color: .black.opacity(0.5), radius: 2)
        .accessibilityHidden(true)
    }

    // MARK: - Gestures

    private func dragGesture(width: CGFloat, lowerX: CGFloat, upperX: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard isEnabled else { return }
                if activeHandle == nil {
                    begin(at: value.startLocation.x, lowerX: lowerX, upperX: upperX, width: width)
                }
                let proposed = time(for: value.location.x, width: width)
                let current = SoundRange(start: lower, end: upper)
                let range: SoundRange
                switch activeHandle {
                case .lower:
                    range = SoundTrimMath.movingStart(
                        to: proposed,
                        current: current,
                        available: duration,
                        maxDuration: maxSpan
                    )
                case .upper:
                    range = SoundTrimMath.movingEnd(
                        to: proposed,
                        current: current,
                        available: duration,
                        maxDuration: maxSpan
                    )
                case .move:
                    range = SoundTrimMath.movingWindow(
                        by: proposed - moveStartTime,
                        current: SoundRange(start: initialLower, end: initialUpper),
                        available: duration,
                        maxDuration: maxSpan
                    )
                case nil:
                    return
                }
                lower = range.start
                upper = range.end
                onScrub(activeHandle == .upper ? range.end : range.start)
            }
            .onEnded { _ in
                activeHandle = nil
            }
    }

    private func begin(at startX: CGFloat, lowerX: CGFloat, upperX: CGFloat, width: CGFloat) {
        initialLower = lower
        initialUpper = upper
        moveStartTime = time(for: startX, width: width)

        let windowWidth = upperX - lowerX
        let edgeGrab = min(maxGrab, windowWidth * 0.35)
        let nearLower = abs(startX - lowerX) <= edgeGrab
        let nearUpper = abs(startX - upperX) <= edgeGrab

        if nearLower {
            activeHandle = .lower
        } else if nearUpper {
            activeHandle = .upper
        } else if moveStartTime > lower && moveStartTime < upper {
            activeHandle = .move
        } else {
            activeHandle = abs(startX - lowerX) <= abs(startX - upperX) ? .lower : .upper
        }
    }

    private func nudgeWindow(by delta: TimeInterval) {
        guard isEnabled else { return }
        let range = SoundTrimMath.movingWindow(
            by: delta,
            current: SoundRange(start: lower, end: upper),
            available: duration,
            maxDuration: maxSpan
        )
        lower = range.start
        upper = range.end
    }

    private func nudgeStart(by delta: TimeInterval) {
        guard isEnabled else { return }
        let range = SoundTrimMath.movingStart(
            to: lower + delta,
            current: SoundRange(start: lower, end: upper),
            available: duration,
            maxDuration: maxSpan
        )
        lower = range.start
        upper = range.end
    }

    private func nudgeEnd(by delta: TimeInterval) {
        guard isEnabled else { return }
        let range = SoundTrimMath.movingEnd(
            to: upper + delta,
            current: SoundRange(start: lower, end: upper),
            available: duration,
            maxDuration: maxSpan
        )
        lower = range.start
        upper = range.end
    }

    // MARK: - Mapping

    private func x(for time: TimeInterval, width: CGFloat) -> CGFloat {
        CGFloat(SoundTrimMath.fraction(of: time, in: duration)) * width
    }

    private func time(for x: CGFloat, width: CGFloat) -> TimeInterval {
        guard width > 0 else { return 0 }
        return SoundTrimMath.time(forFraction: Double(x / width), in: duration)
    }

    private func seconds(_ value: TimeInterval) -> String {
        String(format: "%.1f", max(0, value))
    }
}
