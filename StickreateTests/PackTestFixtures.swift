import UIKit
@testable import Stickreate

/// Deterministic 512×512 WebP/PNG fixtures for the data-layer tests.
///
/// Real WebP bytes matter: the archive importer and the WhatsApp exporter now
/// validate the format, canvas size and animation timing instead of trusting a
/// manifest flag, so fake byte arrays no longer exercise those paths.
enum PackTestFixtures {
    // MARK: - Real images

    private static var webPCache: [UInt8: Data] = [:]

    /// A valid 512×512 static WebP whose pixels change with `seed`.
    static func staticWebP(_ seed: UInt8) -> Data {
        if let cached = webPCache[seed] { return cached }
        let image = rendererImage { context in
            context.cgContext.setFillColor(
                UIColor(red: CGFloat(seed) / 255, green: 0.22, blue: 0.45, alpha: 1).cgColor
            )
            context.cgContext.fill(CGRect(x: 0, y: 0, width: CGFloat(Limits.canvas), height: CGFloat(Limits.canvas)))
            context.cgContext.setFillColor(UIColor.white.cgColor)
            let offset = CGFloat(seed % 200)
            context.cgContext.fill(CGRect(x: offset, y: 160, width: 90, height: 90))
        }
        guard let data = StickerEncoder.staticSticker(from: image) else {
            fatalError("static WebP fixture failed to encode")
        }
        webPCache[seed] = data
        return data
    }

    /// A valid 512×512 animated WebP (two 100 ms frames).
    static let animatedWebP: Data = {
        let first = rendererImage { context in
            context.cgContext.setFillColor(UIColor.black.cgColor)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: CGFloat(Limits.canvas), height: CGFloat(Limits.canvas)))
            context.cgContext.setFillColor(UIColor.yellow.cgColor)
            context.cgContext.fill(CGRect(x: 90, y: 200, width: 90, height: 90))
        }
        let second = rendererImage { context in
            context.cgContext.setFillColor(UIColor.black.cgColor)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: CGFloat(Limits.canvas), height: CGFloat(Limits.canvas)))
            context.cgContext.setFillColor(UIColor.yellow.cgColor)
            context.cgContext.fill(CGRect(x: 330, y: 200, width: 90, height: 90))
        }
        guard let data = StickerEncoder.animatedSticker(from: [
            Frame(image: first, duration: 0.1),
            Frame(image: second, duration: 0.1)
        ]) else {
            fatalError("animated WebP fixture failed to encode")
        }
        return data
    }()

    /// A small opaque PNG used as a sticker preview / pack tray source.
    static func previewPNG(_ seed: UInt8) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let side: CGFloat = 8
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            context.cgContext.setFillColor(UIColor(white: CGFloat(seed) / 255, alpha: 1).cgColor)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }.pngData()!
    }

    // MARK: - Synthetic WebP containers

    /// A RIFF/WebP container with a `VP8X` header and no pixel data. Enough for
    /// format/size validation, not for decoding.
    static func fakeWebP(width: Int, height: Int) -> Data {
        var header = Data([0, 0, 0, 0])
        header.append(uint24(width - 1))
        header.append(uint24(height - 1))
        return riff(chunk("VP8X", header))
    }

    /// A RIFF/WebP container that declares animation with `frames` frames of
    /// `frameMS` milliseconds each. Used to exercise the timing validation.
    static func fakeAnimatedWebP(width: Int, height: Int, frameMS: Int, frames: Int) -> Data {
        var header = Data([0x02, 0, 0, 0])
        header.append(uint24(width - 1))
        header.append(uint24(height - 1))
        var chunks = chunk("VP8X", header)
        chunks.append(chunk("ANIM", Data([0, 0, 0, 0, 0, 0])))
        for _ in 0..<frames {
            var frame = Data()
            frame.append(uint24(0))
            frame.append(uint24(0))
            frame.append(uint24(width - 1))
            frame.append(uint24(height - 1))
            frame.append(uint24(frameMS))
            frame.append(0)
            chunks.append(chunk("ANMF", frame))
        }
        return riff(chunks)
    }

    // MARK: - Helpers

    private static func rendererImage(_ draw: (UIGraphicsImageRendererContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let side = CGFloat(Limits.canvas)
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image(actions: draw)
    }

    private static func riff(_ chunks: Data) -> Data {
        var body = Data("WEBP".utf8)
        body.append(chunks)
        var file = Data("RIFF".utf8)
        file.append(uint32(UInt32(body.count)))
        file.append(body)
        return file
    }

    private static func chunk(_ type: String, _ payload: Data) -> Data {
        var data = Data(type.utf8)
        data.append(uint32(UInt32(payload.count)))
        data.append(payload)
        if payload.count % 2 == 1 { data.append(0) }
        return data
    }

    private static func uint32(_ value: UInt32) -> Data {
        Data([
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF)
        ])
    }

    private static func uint24(_ value: Int) -> Data {
        Data([
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF)
        ])
    }
}
