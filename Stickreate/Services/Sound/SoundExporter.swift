import AVFoundation
import ZIPFoundation

/// User-facing failures from the sound pipeline. Every case carries a title and
/// a recovery action so the editor can use the title + action copy pattern
/// instead of a bare system message.
enum SoundExportError: LocalizedError, Equatable {
    case emptyRange
    case unreadableAudio
    case noAudioTrack
    case cannotExport
    case tooLarge
    case emptyOutput
    case recordingFailed(String)
    case durationOutOfTolerance(actual: TimeInterval, expected: TimeInterval)

    var title: String {
        switch self {
        case .emptyRange:
            String(localized: "Choose More Sound")
        case .unreadableAudio:
            String(localized: "Can't Read the Sound")
        case .noAudioTrack:
            String(localized: "No Audio in This Video")
        case .cannotExport, .durationOutOfTolerance:
            String(localized: "Couldn't Finish the Export")
        case .tooLarge:
            String(localized: "The Sound Is Too Large")
        case .emptyOutput:
            String(localized: "Nothing to Export Yet")
        case .recordingFailed:
            String(localized: "Couldn't Record")
        }
    }

    var action: String? {
        switch self {
        case .emptyRange:
            String(localized: "Select a longer range.")
        case .unreadableAudio:
            String(localized: "Choose another file.")
        case .noAudioTrack:
            String(localized: "Record one or choose a file.")
        case .cannotExport:
            String(localized: "Try again.")
        case .durationOutOfTolerance:
            String(localized: "Try a shorter length.")
        case .tooLarge:
            String(localized: "Try a shorter range.")
        case .emptyOutput:
            nil
        case .recordingFailed:
            String(localized: "Try again.")
        }
    }

    var errorDescription: String? {
        switch self {
        case .emptyRange:
            String(localized: "Choose a bit more of the sound.")
        case .unreadableAudio:
            String(localized: "Can't read this audio file.")
        case .noAudioTrack:
            String(localized: "This video has no audio.")
        case .cannotExport:
            String(localized: "Couldn't prepare the sound.")
        case .tooLarge:
            String(localized: "This sound is over 1 MB. Try a shorter range.")
        case .emptyOutput:
            String(localized: "There's nothing to export yet.")
        case .recordingFailed(let message):
            message
        case .durationOutOfTolerance(let actual, let expected):
            String(
                localized: "The trimmed sound came out \(Int((actual * 1000).rounded())) ms instead of \(Int((expected * 1000).rounded())) ms."
            )
        }
    }
}

/// Turns a trimmed source into the companion audio stored with a sticker, and
/// builds the shareable bundle metadata.
///
/// Opus first (Ogg container muxed by `OggOpusMuxer`), M4A/AAC as the fallback.
/// The pair is three files with one base name: `.webp`, `.opus` or `.m4a`, and
/// a small `.json`. Its metadata is additive: old readers keep the fields they
/// know, new ones get `bundle`, `audio_encoding`, `limits` and
/// `whatsapp_native`.
enum SoundExporter {
    static let maxBytes = SoundClip.maxBytes
    static let audioBitRate = SoundAudioEncoder.bitRate

    /// Encodes the trim to the companion clip. One audio pipeline
    /// (`SoundAudioRenderer`) feeds both containers, so trim, offset and the
    /// anti-click ramp are identical.
    nonisolated static func makeClip(
        from url: URL,
        source: SoundClip.Source,
        range: SoundRange,
        maxDuration: TimeInterval = SoundClip.maxDuration
    ) async throws -> SoundClip {
        let limit = min(max(maxDuration, 0), SoundClip.maxDuration)
        let available = try await SoundSourceLoader.duration(of: url)
        let plan = SoundTrimPlan.make(
            sourceDuration: available,
            trim: range,
            targetDuration: range.duration,
            maxDuration: limit
        )
        guard plan.audioDuration >= SoundTrimMath.minSpan else {
            throw SoundExportError.emptyRange
        }

        let samples = try SoundAudioRenderer.render(url: url, plan: plan, muted: false)

        if let opus = SoundAudioEncoder.encodeOpus(samples: samples), opus.count <= maxBytes {
            return SoundClip(
                duration: plan.outputDuration,
                source: source,
                container: .opus,
                data: opus
            )
        }

        let aac = try SoundAudioEncoder.encodeAAC(samples: samples)
        guard aac.count <= maxBytes else { throw SoundExportError.tooLarge }
        return SoundClip(
            duration: plan.outputDuration,
            source: source,
            container: .m4a,
            data: aac
        )
    }

    /// Writes `<base>.webp`, `<base>.<ext>` and `<base>.json` to a fresh temp
    /// directory and returns the three URLs for a share sheet.
    nonisolated static func pairFiles(
        stickerWebP: Data,
        clip: SoundClip,
        baseName: String
    ) throws -> [URL] {
        guard !stickerWebP.isEmpty, !clip.data.isEmpty else {
            throw SoundExportError.emptyOutput
        }

        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("sticker-sound-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let base = sanitizedBaseName(baseName)
        let stickerURL = directory.appendingPathComponent(base).appendingPathExtension("webp")
        let audioURL = directory.appendingPathComponent(base).appendingPathExtension(clip.fileExtension)
        let metadataURL = directory.appendingPathComponent(base).appendingPathExtension("json")

        try stickerWebP.write(to: stickerURL, options: .atomic)
        try clip.data.write(to: audioURL, options: .atomic)

        let metadata = metadata(
            stickerFile: stickerURL.lastPathComponent,
            audioFile: audioURL.lastPathComponent,
            clip: clip
        )
        guard JSONSerialization.isValidJSONObject(metadata) else {
            throw SoundExportError.emptyOutput
        }
        let json = try JSONSerialization.data(
            withJSONObject: metadata,
            options: [.prettyPrinted, .sortedKeys]
        )
        try json.write(to: metadataURL, options: .atomic)
        return [stickerURL, audioURL, metadataURL]
    }

    /// Zips the pair files into one project bundle for archiving or moving
    /// between devices. The metadata inside is the same additive JSON.
    nonisolated static func pairBundle(
        stickerWebP: Data,
        clip: SoundClip,
        baseName: String
    ) throws -> URL {
        let files = try pairFiles(stickerWebP: stickerWebP, clip: clip, baseName: baseName)
        guard let directory = files.first?.deletingLastPathComponent() else {
            throw SoundExportError.emptyOutput
        }
        defer { try? FileManager.default.removeItem(at: directory) }

        let base = sanitizedBaseName(baseName)
        let bundleDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sticker-sound-bundle-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: bundleDirectory, withIntermediateDirectories: true)
        let zipURL = bundleDirectory
            .appendingPathComponent(base)
            .appendingPathExtension("zip")
        try? FileManager.default.removeItem(at: zipURL)

        do {
            let archive = try Archive(url: zipURL, accessMode: .create)
            for url in files {
                let data = try Data(contentsOf: url)
                try add(archive, path: url.lastPathComponent, data: data)
            }
        } catch let error as SoundExportError {
            throw error
        } catch {
            throw SoundExportError.cannotExport
        }
        return zipURL
    }

    /// The pair metadata. Existing keys are unchanged; the new ones are
    /// additive so old readers keep working.
    nonisolated static func metadata(
        stickerFile: String,
        audioFile: String,
        clip: SoundClip
    ) -> [String: Any] {
        let isOpus = clip.container == .opus
        return [
            "format": "stickreate.sticker-sound",
            "version": 1,
            "sticker": stickerFile,
            "audio": audioFile,
            "duration_seconds": clip.duration,
            "audio_source": clip.source.rawValue,
            "audio_container": clip.container.rawValue,
            "whatsapp_sound_support": "unconfirmed",
            "whatsapp_native": false,
            "bundle": [
                "kind": "sound-bundle",
                "files": [stickerFile, audioFile]
            ],
            "audio_encoding": [
                "container": isOpus ? "ogg" : "m4a",
                "codec": isOpus ? "opus" : "aac",
                "channels": 1,
                "sample_rate": Int(SoundAudioRenderer.sampleRate),
                "bitrate_bps": audioBitRate
            ],
            "limits": [
                "sticker_px": Limits.canvas,
                "max_static_bytes": Limits.maxStaticBytes,
                "max_audio_ms": Int(SoundClip.maxDuration * 1000)
            ]
        ]
    }

    // MARK: - ZIP

    private nonisolated static func add(_ archive: Archive, path: String, data: Data) throws {
        try archive.addEntry(
            with: path,
            type: .file,
            uncompressedSize: Int64(data.count),
            compressionMethod: .deflate,
            provider: { position, size in
                let start = Int(position)
                let end = min(start + size, data.count)
                guard start < end else { return Data() }
                return data.subdata(in: start..<end)
            }
        )
    }

    // MARK: - Helpers

    /// Safe, readable subset of a name for the shared files.
    nonisolated static func sanitizedBaseName(_ name: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_ .")
        let filtered = String(name.filter { allowed.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return filtered.isEmpty ? "sticker-sound" : String(filtered.prefix(64))
    }
}
