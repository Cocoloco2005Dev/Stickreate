import AVFoundation

/// Reads audio out of whatever the editor was handed: a picked audio file, a
/// recorded take, or a video that needs its audio track extracted first.
enum SoundSourceLoader {
    /// Copies a security-scoped picked file into the app's temp directory so the
    /// security scope can be released before decoding starts.
    nonisolated static func importFile(at url: URL) throws -> URL {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let fileManager = FileManager.default
        guard fileManager.isReadableFile(atPath: url.path) else {
            throw SoundExportError.unreadableAudio
        }
        let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension
        let destination = fileManager.temporaryDirectory
            .appendingPathComponent("sound-\(UUID().uuidString)")
            .appendingPathExtension(ext)
        try? fileManager.removeItem(at: destination)
        do {
            try fileManager.copyItem(at: url, to: destination)
        } catch {
            throw SoundExportError.unreadableAudio
        }
        return destination
    }

    /// Duration of any AVFoundation-readable media file.
    nonisolated static func duration(of url: URL) async throws -> TimeInterval {
        let asset = AVURLAsset(url: url)
        let time = try await asset.load(.duration)
        let seconds = CMTimeGetSeconds(time)
        guard seconds.isFinite, seconds > 0 else { throw SoundExportError.unreadableAudio }
        return seconds
    }

    /// Extracts a video's full audio track to a temporary M4A so the waveform,
    /// trimmer and encoder all work on a plain audio file.
    nonisolated static func audioFile(fromVideo videoURL: URL) async throws -> URL {
        let asset = AVURLAsset(url: videoURL)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw SoundExportError.noAudioTrack }
        guard let session = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetAppleM4A
        ) else {
            throw SoundExportError.cannotExport
        }

        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("sound-\(UUID().uuidString)")
            .appendingPathExtension("m4a")
        try? FileManager.default.removeItem(at: output)
        session.outputURL = output
        session.outputFileType = .m4a
        session.shouldOptimizeForNetworkUse = false
        try await run(session)
        return output
    }

    /// Awaits an `AVAssetExportSession` and maps every failure to one error.
    nonisolated static func run(_ session: AVAssetExportSession) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.exportAsynchronously {
                switch session.status {
                case .completed:
                    continuation.resume()
                case .failed, .cancelled:
                    continuation.resume(throwing: session.error ?? SoundExportError.cannotExport)
                default:
                    continuation.resume(throwing: SoundExportError.cannotExport)
                }
            }
        }
    }
}
