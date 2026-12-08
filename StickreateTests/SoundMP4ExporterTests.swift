import AVFoundation
import UIKit
import XCTest
@testable import Stickreate

/// Simulator-safe end-to-end check: 1 s of a still + AAC becomes a square MP4
/// with one video track, one audio track and a duration inside 50 ms.
@MainActor
final class SoundMP4ExporterTests: XCTestCase {
    func testWritesOneSecondSquareMovie() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SoundMP4Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let audioURL = directory.appendingPathComponent("tone.m4a")
        try makeAudio(at: audioURL, seconds: 1)
        let imageData = try makeImageData()
        let output = directory.appendingPathComponent("out.mp4")

        let request = SoundMP4Request(
            imageData: imageData,
            audioURL: audioURL,
            audioDuration: 1,
            audioTrim: SoundRange(start: 0, end: 1),
            audioOffsetMs: 0,
            duration: 1,
            matte: .white,
            isMuted: false
        )

        let url = try await SoundMP4Exporter.export(request, to: output)
        let asset = AVURLAsset(url: url)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)

        XCTAssertEqual(videoTracks.count, 1)
        XCTAssertEqual(audioTracks.count, 1)

        let duration = try await asset.load(.duration)
        XCTAssertEqual(CMTimeGetSeconds(duration), 1, accuracy: 0.05)

        let size = try await videoTracks[0].load(.naturalSize)
        XCTAssertEqual(size.width, 64, accuracy: 0.5)
        XCTAssertEqual(size.height, 64, accuracy: 0.5)
    }

    private func makeAudio(at url: URL, seconds: Double) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000
        ]
        do {
            let file = try AVAudioFile(
                forWriting: url,
                settings: settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: true
            )
            let format = file.processingFormat
            let frames = Int(seconds * format.sampleRate)
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(frames)
            ), let channel = buffer.floatChannelData?[0] else {
                XCTFail("Couldn't allocate the test tone")
                return
            }
            buffer.frameLength = AVAudioFrameCount(frames)
            for index in 0..<frames {
                let phase = 2 * Double.pi * 440 * Double(index) / format.sampleRate
                channel[index] = 0.2 * Float(sin(phase))
            }
            try file.write(from: buffer)
        }
    }

    private func makeImageData() throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(
            size: CGSize(width: 96, height: 64),
            format: format
        ).image { context in
            UIColor.systemRed.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
        }
        return try XCTUnwrap(image.pngData())
    }
}
