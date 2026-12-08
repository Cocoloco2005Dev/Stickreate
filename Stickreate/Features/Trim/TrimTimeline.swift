import SwiftUI
import UIKit

/// Playback position shared between a transport and the timeline. Only the
/// playhead mark reads it, so a playback tick redraws one thin line and not
/// the whole screen.
@MainActor
@Observable
final class TrimClock {
    var playhead: TimeInterval = 0
}

/// Filmstrip with a white rounded selection window, two thick handles and a
/// dimmed outside. The handles are 14 pt wide to look at and 44 pt wide to hit.
/// Source-agnostic: video and GIF both feed it thumbnails and a duration.
/// Content layer, opaque.
///
/// Gestures are plain `.gesture` drags on the handles and the window, so a
/// parent scroll view keeps its vertical scrolling.
struct TrimTimeline: View {
    let thumbnails: [UIImage?]
    let duration: TimeInterval
    let clock: TrimClock
    let minSpan: TimeInterval
    let maxSpan: TimeInterval
    @Binding var lower: TimeInterval
    @Binding var upper: TimeInterval

    /// A drag (or an accessibility nudge) starts.
    var onBegin: () -> Void = {}
    /// The edge being moved is now at this time.
    var onScrub: (TimeInterval) -> Void = { _ in }
    /// The drag ended; the selection is final until the next one.
    var onEnd: () -> Void = {}
    /// The user tried to go past the maximum length.
    var onLimit: () -> Void = {}

    private enum Part {
        case start
        case end
        case window
    }

    private struct DragStart {
        let part: Part
        let lower: TimeInterval
        let upper: TimeInterval
    }

    @State private var dragStart: DragStart?
    @State private var snapTick = 0
    @State private var snapBucket = 0
    @State private var hitLimit = false

    private let stripHeight: CGFloat = 56
    private let totalHeight: CGFloat = 64
    private let handleWidth: CGFloat = 14
    private let hitWidth: CGFloat = 44
    private let spaceName = "trim.timeline.space"

    var body: some View {
        GeometryReader { proxy in
            let inset = handleWidth
            let track = max(1, proxy.size.width - inset * 2)
            let lowerX = inset + position(of: lower, track: track)
            let upperX = inset + position(of: upper, track: track)
            let top = (totalHeight - stripHeight) / 2

            ZStack(alignment: .topLeading) {
                FilmstripView(thumbnails: thumbnails)
                    .frame(width: track, height: stripHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .offset(x: inset, y: top)

                dim(x: inset, width: max(0, lowerX - inset), top: top)
                dim(x: upperX, width: max(0, inset + track - upperX), top: top)

                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white, lineWidth: 3)
                    .frame(width: max(0, upperX - lowerX) + handleWidth * 2, height: totalHeight)
                    .offset(x: lowerX - handleWidth)
                    .shadow(color: .black.opacity(0.25), radius: 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                handleBar
                    .offset(x: lowerX - handleWidth)
                    .allowsHitTesting(false)
                handleBar
                    .offset(x: upperX)
                    .allowsHitTesting(false)

                TrimPlayheadMark(
                    clock: clock,
                    duration: duration,
                    inset: inset,
                    track: track,
                    height: totalHeight
                )
                .allowsHitTesting(false)

                // Hit areas, drawn last so they sit on top. The window region
                // is declared first so the handles win where they overlap.
                hitArea(.window, width: max(0, upperX - lowerX - 30), x: lowerX + 15, track: track)
                    .accessibilityIdentifier("trim.window")
                hitArea(.start, width: hitWidth, x: lowerX - handleWidth / 2 - hitWidth / 2, track: track)
                    .accessibilityIdentifier("trim.handle.start")
                hitArea(.end, width: hitWidth, x: upperX + handleWidth / 2 - hitWidth / 2, track: track)
                    .accessibilityIdentifier("trim.handle.end")
            }
            .frame(width: proxy.size.width, height: totalHeight, alignment: .topLeading)
            .coordinateSpace(name: spaceName)
        }
        .frame(height: totalHeight)
        .haptic(.impact, trigger: snapTick)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("trim.filmstrip")
        .accessibilityLabel("Trim range")
        .accessibilityValue(Text("\(seconds(lower)) to \(seconds(upper)) seconds"))
        .accessibilityHint("Swipe up or down to move the selection. Use the actions to change an edge.")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudge(.window, by: 0.5)
            case .decrement: nudge(.window, by: -0.5)
            @unknown default: break
            }
        }
        .accessibilityAction(named: Text("Extend start")) { nudge(.start, by: -0.5) }
        .accessibilityAction(named: Text("Shorten start")) { nudge(.start, by: 0.5) }
        .accessibilityAction(named: Text("Extend end")) { nudge(.end, by: 0.5) }
        .accessibilityAction(named: Text("Shorten end")) { nudge(.end, by: -0.5) }
    }

    // MARK: - Pieces

    private func dim(x: CGFloat, width: CGFloat, top: CGFloat) -> some View {
        Rectangle()
            .fill(Color.black.opacity(0.55))
            .frame(width: width, height: stripHeight)
            .offset(x: x, y: top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var handleBar: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(Color.white)
            .frame(width: handleWidth, height: totalHeight)
            .overlay {
                Capsule()
                    .fill(Color.black.opacity(0.35))
                    .frame(width: 2, height: 22)
            }
            .shadow(color: .black.opacity(0.25), radius: 2)
            .accessibilityHidden(true)
    }

    private func hitArea(_ part: Part, width: CGFloat, x: CGFloat, track: CGFloat) -> some View {
        Color.clear
            .frame(width: width, height: totalHeight)
            .contentShape(Rectangle())
            .offset(x: x)
            .gesture(dragGesture(part, track: track))
    }

    // MARK: - Dragging

    private func dragGesture(_ part: Part, track: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: part == .window ? 4 : 0, coordinateSpace: .named(spaceName))
            .onChanged { value in
                if dragStart == nil {
                    dragStart = DragStart(part: part, lower: lower, upper: upper)
                    snapBucket = bucket(for: part == .end ? upper : lower)
                    hitLimit = false
                    onBegin()
                }
                guard let start = dragStart else { return }
                let delta = Double(value.translation.width / max(track, 1)) * duration
                apply(start, delta: delta)
            }
            .onEnded { _ in
                dragStart = nil
                hitLimit = false
                onEnd()
            }
    }

    private func apply(_ start: DragStart, delta: TimeInterval) {
        switch start.part {
        case .start:
            let floorValue = max(0, start.upper - maxSpan)
            let ceiling = max(floorValue, start.upper - minSpan)
            let proposed = snap(start.lower + delta)
            let value = min(max(proposed, floorValue), ceiling)
            reportLimit(proposed < floorValue - 0.001)
            commit(lower: value, upper: start.upper, scrubTo: value, bucketOf: value)

        case .end:
            let ceiling = min(duration, start.lower + maxSpan)
            let floorValue = min(ceiling, start.lower + minSpan)
            let proposed = snap(start.upper + delta)
            let value = min(max(proposed, floorValue), ceiling)
            reportLimit(proposed > ceiling + 0.001)
            commit(lower: start.lower, upper: value, scrubTo: value, bucketOf: value)

        case .window:
            let span = start.upper - start.lower
            let newLower = min(max(0, snap(start.lower + delta)), max(0, duration - span))
            commit(lower: newLower, upper: newLower + span, scrubTo: newLower, bucketOf: newLower)
        }
    }

    private func commit(
        lower newLower: TimeInterval,
        upper newUpper: TimeInterval,
        scrubTo time: TimeInterval,
        bucketOf bucketTime: TimeInterval
    ) {
        let changed = abs(newLower - lower) > 0.0001 || abs(newUpper - upper) > 0.0001
        guard changed else { return }
        lower = newLower
        upper = newUpper
        let current = bucket(for: bucketTime)
        if current != snapBucket {
            snapBucket = current
            snapTick += 1
        }
        onScrub(time)
    }

    private func reportLimit(_ exceeded: Bool) {
        if exceeded {
            if !hitLimit {
                hitLimit = true
                onLimit()
            }
        } else {
            hitLimit = false
        }
    }

    /// Moves an edge or the whole window by `delta` seconds without a touch:
    /// the VoiceOver path. Announces the new length.
    private func nudge(_ part: Part, by delta: TimeInterval) {
        onBegin()
        apply(DragStart(part: part, lower: lower, upper: upper), delta: delta)
        onEnd()
        UIAccessibility.post(
            notification: .announcement,
            argument: "Selection \(seconds(upper - lower)) seconds"
        )
        hitLimit = false
    }

    // MARK: - Math

    private func position(of time: TimeInterval, track: CGFloat) -> CGFloat {
        guard duration > 0 else { return 0 }
        return CGFloat(min(max(time, 0), duration) / duration) * track
    }

    /// 0.1 s snapping.
    private func snap(_ value: TimeInterval) -> TimeInterval {
        min(max(0, (value * 10).rounded() / 10), duration)
    }

    /// A light tap every half second of travel, not every 0.1 s step.
    private func bucket(for time: TimeInterval) -> Int {
        Int((time * 2).rounded(.down))
    }

    private func seconds(_ value: TimeInterval) -> String {
        String(format: "%.1f", value)
    }
}

/// The thin playback line. Isolated so only it observes the clock.
private struct TrimPlayheadMark: View {
    let clock: TrimClock
    let duration: TimeInterval
    let inset: CGFloat
    let track: CGFloat
    let height: CGFloat

    var body: some View {
        let fraction = duration > 0 ? min(max(clock.playhead, 0), duration) / duration : 0
        Capsule()
            .fill(DS.ColorRole.accent)
            .frame(width: 3, height: height)
            .overlay(Capsule().stroke(Color.white, lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 2)
            .offset(x: inset + CGFloat(fraction) * track - 1.5)
            .accessibilityHidden(true)
    }
}
