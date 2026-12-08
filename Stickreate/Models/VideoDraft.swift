import Foundation
import AVFoundation

/// A picked video that hasn't been converted to frames yet.
///
/// The `url` points at a temporary copy that stays valid until the sticker is
/// created, so the user can choose a trim range before frames are extracted.
/// The `AVURLAsset` is built once here and shared by every extraction pass, so
/// re-encoding the same clip never re-opens the file.
final class VideoDraft: @unchecked Sendable {
    let url: URL
    let duration: TimeInterval
    let asset: AVURLAsset

    init(url: URL, duration: TimeInterval) {
        self.url = url
        self.duration = duration
        self.asset = AVURLAsset(url: url)
    }
}
