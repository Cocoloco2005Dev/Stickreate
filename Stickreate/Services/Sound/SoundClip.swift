import Foundation

/// A sound attached to one animated sticker.
///
/// `data` is the encoded companion audio: Ogg Opus when the encoder succeeded,
/// M4A/AAC otherwise. On disk the bytes live in
/// `Sounds/<packID>/<stickerID>.<ext>`; the v2 manifest stores only the
/// metadata (`PackStorage.SoundRecord`), never the bytes, so an existing
/// library without sound keeps decoding unchanged.
///
/// A `SoundClip` is capped at `maxDuration` (10 s) and `maxBytes` (1 MB).
struct SoundClip: Codable, Hashable, Sendable {
    /// Where the audio came from. Drives the editor's source selector and the
    /// small attribution shown in the summary.
    enum Source: String, Codable, Hashable, Sendable, CaseIterable {
        case video
        case file
        case recorded

        var label: String {
            switch self {
            case .video: String(localized: "Video audio")
            case .file: String(localized: "Audio file")
            case .recorded: String(localized: "Recorded")
            }
        }
    }

    /// Container of `data`. `.opus` is the preferred companion; `.m4a` is the
    /// honest fallback when Opus encoding is unavailable.
    enum Container: String, Codable, Hashable, Sendable, CaseIterable {
        case opus
        case m4a

        var fileExtension: String {
            switch self {
            case .opus: "opus"
            case .m4a: "m4a"
            }
        }

        var label: String {
            switch self {
            case .opus: "Opus"
            case .m4a: "AAC"
            }
        }
    }

    /// Longest sound WhatsApp's animated stickers can carry; also the editor's
    /// hard ceiling.
    static let maxDuration: TimeInterval = 10
    /// Companion-file budget stated in the brief.
    static let maxBytes = 1024 * 1024

    var duration: TimeInterval
    var source: Source
    var container: Container
    var data: Data

    init(duration: TimeInterval, source: Source, container: Container, data: Data) {
        self.duration = min(max(duration, 0), Self.maxDuration)
        self.source = source
        self.container = container
        self.data = data
    }

    private enum CodingKeys: String, CodingKey {
        case duration, source, container, data
    }

    /// Clamps on decode too: `duration` is a persisted value from older or
    /// hand-edited manifests, so the invariant must not depend on the writer.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        duration = min(max(try values.decode(TimeInterval.self, forKey: .duration), 0), Self.maxDuration)
        source = try values.decode(Source.self, forKey: .source)
        container = try values.decode(Container.self, forKey: .container)
        data = try values.decode(Data.self, forKey: .data)
    }

    var byteSize: Int { data.count }

    var isOverBudget: Bool { data.count > Self.maxBytes }

    var fileExtension: String { container.fileExtension }

    /// AVFoundation can read AAC/M4A data but not the Ogg container, so in-app
    /// playback is limited to the fallback container. Callers that can't find a
    /// playable source should disable Play rather than pretend it worked.
    var isPlayableInApp: Bool { container == .m4a }
}

/// What `StickerItem` persists: the same value, named for intent at the call
/// site. The bytes travel with it in memory and are written to `Sounds/`.
typealias SoundClipRef = SoundClip
