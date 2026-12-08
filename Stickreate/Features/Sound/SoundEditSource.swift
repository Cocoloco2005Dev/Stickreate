import Foundation

/// What the sound editor opens on. One case per entry point in the redesign
/// spec so the editor knows which source segments exist before it renders.
enum SoundEditSource: Sendable {
    /// An animated item backed by a video. The video's audio is extracted and
    /// pre-aligned to the sticker's trim.
    case video(
        url: URL,
        range: ClosedRange<TimeInterval>,
        animated: Data?,
        animationDuration: TimeInterval
    )

    /// An animated item without a video source (GIF, saved animated sticker).
    case animated(animated: Data?, animationDuration: TimeInterval)

    /// Editing the sound already attached to an item.
    case attached(SoundClip, animated: Data?, animationDuration: TimeInterval)

    var videoURL: URL? {
        switch self {
        case .video(let url, _, _, _):
            url
        case .animated, .attached:
            nil
        }
    }

    var videoRange: ClosedRange<TimeInterval>? {
        switch self {
        case .video(_, let range, _, _):
            range.lowerBound...max(range.lowerBound, range.upperBound)
        case .animated, .attached:
            nil
        }
    }

    var animatedData: Data? {
        switch self {
        case .video(_, _, let data, _), .animated(let data, _), .attached(_, let data, _):
            data
        }
    }

    /// The item's animation length, clamped to the sound ceiling. `0` becomes
    /// the 10 s maximum so a missing duration can't silently forbid a sound.
    var maxSoundDuration: TimeInterval {
        let duration: TimeInterval
        switch self {
        case .video(_, _, _, let value), .animated(_, let value), .attached(_, _, let value):
            duration = value
        }
        return duration > 0 ? min(duration, SoundClip.maxDuration) : SoundClip.maxDuration
    }

    var attachedClip: SoundClip? {
        if case .attached(let clip, _, _) = self {
            return clip
        }
        return nil
    }
}
