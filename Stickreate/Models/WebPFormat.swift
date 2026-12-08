import Foundation
import ImageIO

/// Reads WebP container metadata without decoding pixels.
///
/// WhatsApp validation needs the real format, canvas size and animation timing.
/// Trusting a manifest's `animated_sticker_pack` flag or a file extension has
/// already produced false results, so the RIFF chunk table is parsed directly.
enum WebPFormat {
    struct Animation: Equatable, Sendable {
        let frameCount: Int
        let totalDurationMS: Int
        let shortestFrameMS: Int
    }

    /// True when the bytes start with `RIFF` / `WEBP`.
    static func isWebP(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(12))
        guard bytes.count == 12 else { return false }
        return bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46
            && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50
    }

    /// True when the RIFF container declares animation (`ANIM` chunk present).
    static func isAnimated(_ data: Data) -> Bool {
        animation(in: data) != nil
    }

    /// Frame count and timing of an animated WebP, or `nil` for a still.
    static func animation(in data: Data) -> Animation? {
        guard isWebP(data) else { return nil }
        let bytes = [UInt8](data)
        var animated = false
        var frames = 0
        var total = 0
        var shortest = Int.max
        for chunk in chunks(bytes) {
            if chunk.fourCC == "ANIM" { animated = true }
            guard chunk.fourCC == "ANMF", chunk.size >= 16 else { continue }
            let base = chunk.start + 12
            let duration = Int(bytes[base])
                | Int(bytes[base + 1]) << 8
                | Int(bytes[base + 2]) << 16
            frames += 1
            total += duration
            shortest = min(shortest, duration)
        }
        guard animated, frames > 0, shortest != Int.max else { return nil }
        return Animation(frameCount: frames, totalDurationMS: total, shortestFrameMS: shortest)
    }

    /// Canvas size from the WebP bitstream, falling back to ImageIO.
    static func dimensions(_ data: Data) -> (width: Int, height: Int)? {
        guard isWebP(data) else { return nil }
        let bytes = [UInt8](data)
        for chunk in chunks(bytes) {
            switch chunk.fourCC {
            case "VP8X":
                guard chunk.size >= 10 else { return pixelSize(data) }
                let base = chunk.start
                return (
                    width: 1 + (Int(bytes[base + 4]) | Int(bytes[base + 5]) << 8 | Int(bytes[base + 6]) << 16),
                    height: 1 + (Int(bytes[base + 7]) | Int(bytes[base + 8]) << 8 | Int(bytes[base + 9]) << 16)
                )
            case "VP8 ":
                guard chunk.size >= 10 else { return pixelSize(data) }
                let base = chunk.start
                guard bytes[base + 3] == 0x9D,
                      bytes[base + 4] == 0x01,
                      bytes[base + 5] == 0x2A else { return pixelSize(data) }
                return (
                    width: (Int(bytes[base + 6]) | Int(bytes[base + 7]) << 8) & 0x3FFF,
                    height: (Int(bytes[base + 8]) | Int(bytes[base + 9]) << 8) & 0x3FFF
                )
            case "VP8L":
                guard chunk.size >= 5, bytes[chunk.start] == 0x2F else { return pixelSize(data) }
                let base = chunk.start
                let b1 = Int(bytes[base + 1])
                let b2 = Int(bytes[base + 2])
                let b3 = Int(bytes[base + 3])
                let b4 = Int(bytes[base + 4])
                return (
                    width: 1 + (b1 | (b2 & 0x3F) << 8),
                    height: 1 + ((b2 >> 6) | (b3 << 2) | ((b4 & 0x0F) << 10))
                )
            default:
                continue
            }
        }
        return pixelSize(data)
    }

    /// Pixel size for any image ImageIO can open (used for the PNG tray).
    static func pixelSize(_ data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }

    static func isPNG(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(8))
        return bytes == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    }

    // MARK: - RIFF chunks

    private struct Chunk {
        let fourCC: String
        let start: Int
        let size: Int
    }

    private static func chunks(_ bytes: [UInt8]) -> [Chunk] {
        guard bytes.count >= 12 else { return [] }
        var result: [Chunk] = []
        var offset = 12
        while offset + 8 <= bytes.count {
            guard let fourCC = String(bytes: bytes[offset..<offset + 4], encoding: .ascii) else { break }
            let size = Int(bytes[offset + 4])
                | Int(bytes[offset + 5]) << 8
                | Int(bytes[offset + 6]) << 16
                | Int(bytes[offset + 7]) << 24
            let start = offset + 8
            guard size >= 0, start + size <= bytes.count else { break }
            result.append(Chunk(fourCC: fourCC, start: start, size: size))
            offset = start + size + (size % 2)
        }
        return result
    }
}
