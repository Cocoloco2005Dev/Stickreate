import SwiftUI
import UIKit

/// Aspect choices for the crop rectangle.
enum CropRatio: String, CaseIterable, Identifiable {
    case free
    case square
    case fourThree
    case threeFour
    case sixteenNine

    var id: String { rawValue }

    var title: String {
        switch self {
        case .free: "Free"
        case .square: "1:1"
        case .fourThree: "4:3"
        case .threeFour: "3:4"
        case .sixteenNine: "16:9"
        }
    }

    /// Width over height in pixels, or nil for a free rectangle.
    var ratio: CGFloat? {
        switch self {
        case .free: nil
        case .square: 1
        case .fourThree: 4.0 / 3.0
        case .threeFour: 3.0 / 4.0
        case .sixteenNine: 16.0 / 9.0
        }
    }
}

enum CropGeometry {
    static let fullRect = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// Where media of `aspect` (width over height) is drawn, aspect-fit and
    /// centred, inside a canvas of `canvas` size.
    static func mediaFrame(in canvas: CGSize, aspect: CGFloat) -> CGRect {
        guard canvas.width > 0, canvas.height > 0 else { return .zero }
        let aspect = max(aspect, 0.01)

        let width: CGFloat
        let height: CGFloat
        if canvas.width / canvas.height > aspect {
            height = canvas.height
            width = height * aspect
        } else {
            width = canvas.width
            height = width / aspect
        }
        return CGRect(
            x: (canvas.width - width) / 2,
            y: (canvas.height - height) / 2,
            width: width,
            height: height
        )
    }

    /// The largest centred normalized rect whose pixel ratio is `ratio`.
    static func fittedRect(ratio: CGFloat, mediaAspect: CGFloat) -> CGRect {
        let normalized = ratio / max(mediaAspect, 0.01)
        let width: CGFloat
        let height: CGFloat
        if normalized >= 1 {
            width = 1
            height = 1 / normalized
        } else {
            height = 1
            width = normalized
        }
        return CGRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height)
    }

    static func isFull(_ rect: CGRect) -> Bool {
        rect.minX <= 0.001 && rect.minY <= 0.001 && rect.width >= 0.999 && rect.height >= 0.999
    }
}

/// Draggable, resizable crop rectangle drawn over letterboxed media (video or
/// GIF frames). The outside is dimmed, the corners are 14 pt knobs with a 44 pt
/// touch area, and a rule-of-thirds grid shows while dragging. Content layer.
struct CropOverlay: View {
    /// Normalized (0...1) top-left crop rect.
    @Binding var cropRect: CGRect
    /// Where the media is drawn, in the parent's coordinate space.
    let frameRect: CGRect
    /// Pixel width over height to keep while resizing, or nil for free.
    var lockedRatio: CGFloat?
    /// Pixel width over height of the media itself.
    var mediaAspect: CGFloat = 1

    @State private var isDragging = false
    @State private var activeHandle: Handle?
    @State private var initialRect = CropGeometry.fullRect

    private enum Handle: Hashable {
        case move
        case topLeft
        case topRight
        case bottomLeft
        case bottomRight
    }

    private let minSize: CGFloat = 0.1
    private let knob: CGFloat = 14
    /// Corner touch radius: 22 pt gives the 44 pt minimum target.
    private let grabRadius: CGFloat = 26

    private var normalizedRatio: CGFloat? {
        lockedRatio.map { $0 / max(mediaAspect, 0.01) }
    }

    var body: some View {
        let rect = canvasRect()
        let corners = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY)
        ]

        ZStack {
            Path { path in
                path.addRect(frameRect)
                path.addRect(rect)
            }
            .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            Rectangle()
                .stroke(Color.white, lineWidth: 2)
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)

            if isDragging {
                thirds(in: rect)
                    .stroke(Color.white.opacity(0.6), lineWidth: 1)
                    .allowsHitTesting(false)
            }

            ForEach(corners, id: \.self) { point in
                Circle()
                    .fill(Color.white)
                    .frame(width: knob, height: knob)
                    .overlay(Circle().stroke(DS.ColorRole.accent, lineWidth: 2))
                    .shadow(radius: 1)
                    .position(point)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(dragGesture(rect: rect))
        .accessibilityElement()
        .accessibilityIdentifier("crop.rect")
        .accessibilityLabel("Crop area")
        .accessibilityValue(Text(accessibilityValue))
        .accessibilityHint("Swipe up or down to make the crop larger or smaller")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjustCrop(expanding: true)
            case .decrement: adjustCrop(expanding: false)
            @unknown default: break
            }
        }
    }

    private func thirds(in rect: CGRect) -> Path {
        Path { path in
            for step in 1...2 {
                let fraction = CGFloat(step) / 3
                path.move(to: CGPoint(x: rect.minX + rect.width * fraction, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.minX + rect.width * fraction, y: rect.maxY))
                path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * fraction))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * fraction))
            }
        }
    }

    // MARK: - Gesture

    private func dragGesture(rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !isDragging {
                    isDragging = true
                    initialRect = cropRect
                    activeHandle = handle(at: value.startLocation, rect: rect)
                }
                guard let handle = activeHandle else { return }
                let dx = value.translation.width / max(frameRect.width, 1)
                let dy = value.translation.height / max(frameRect.height, 1)
                cropRect = updatedRect(handle: handle, dx: dx, dy: dy)
            }
            .onEnded { _ in
                isDragging = false
                activeHandle = nil
            }
    }

    /// The nearest corner inside the touch radius wins, then the body moves it.
    private func handle(at point: CGPoint, rect: CGRect) -> Handle? {
        let candidates: [(Handle, CGPoint)] = [
            (.topLeft, CGPoint(x: rect.minX, y: rect.minY)),
            (.topRight, CGPoint(x: rect.maxX, y: rect.minY)),
            (.bottomLeft, CGPoint(x: rect.minX, y: rect.maxY)),
            (.bottomRight, CGPoint(x: rect.maxX, y: rect.maxY))
        ]
        let nearest = candidates
            .map { ($0.0, distance(point, $0.1)) }
            .filter { $0.1 <= grabRadius }
            .min { $0.1 < $1.1 }
        if let nearest { return nearest.0 }
        return rect.contains(point) ? .move : nil
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = a.x - b.x
        let dy = a.y - b.y
        return (dx * dx + dy * dy).squareRoot()
    }

    private func updatedRect(handle: Handle, dx: CGFloat, dy: CGFloat) -> CGRect {
        let start = initialRect
        if handle == .move {
            let x = min(max(0, start.minX + dx), 1 - start.width)
            let y = min(max(0, start.minY + dy), 1 - start.height)
            return CGRect(x: x, y: y, width: start.width, height: start.height)
        }

        let anchor: CGPoint
        let moving: CGPoint
        let sx: CGFloat
        let sy: CGFloat
        switch handle {
        case .topLeft:
            anchor = CGPoint(x: start.maxX, y: start.maxY)
            moving = CGPoint(x: start.minX + dx, y: start.minY + dy)
            sx = -1
            sy = -1
        case .topRight:
            anchor = CGPoint(x: start.minX, y: start.maxY)
            moving = CGPoint(x: start.maxX + dx, y: start.minY + dy)
            sx = 1
            sy = -1
        case .bottomLeft:
            anchor = CGPoint(x: start.maxX, y: start.minY)
            moving = CGPoint(x: start.minX + dx, y: start.maxY + dy)
            sx = -1
            sy = 1
        case .bottomRight, .move:
            anchor = CGPoint(x: start.minX, y: start.minY)
            moving = CGPoint(x: start.maxX + dx, y: start.maxY + dy)
            sx = 1
            sy = 1
        }

        let maxWidth = sx > 0 ? 1 - anchor.x : anchor.x
        let maxHeight = sy > 0 ? 1 - anchor.y : anchor.y
        var width = min(max((moving.x - anchor.x) * sx, minSize), maxWidth)
        var height = min(max((moving.y - anchor.y) * sy, minSize), maxHeight)

        if let ratio = normalizedRatio {
            // Fit the locked ratio inside what the finger asked for.
            if width / ratio <= height {
                height = width / ratio
            } else {
                width = height * ratio
            }
        }

        let x = sx > 0 ? anchor.x : anchor.x - width
        let y = sy > 0 ? anchor.y : anchor.y - height
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func canvasRect() -> CGRect {
        CGRect(
            x: frameRect.minX + cropRect.minX * frameRect.width,
            y: frameRect.minY + cropRect.minY * frameRect.height,
            width: cropRect.width * frameRect.width,
            height: cropRect.height * frameRect.height
        )
    }

    // MARK: - Accessibility

    /// VoiceOver resize, kept centred, in bounds and in ratio.
    private func adjustCrop(expanding: Bool) {
        let delta: CGFloat = expanding ? 0.05 : -0.05
        var width = min(max(cropRect.width + delta, minSize), 1)
        var height = min(max(cropRect.height + delta, minSize), 1)
        if let ratio = normalizedRatio {
            height = width / ratio
            if height > 1 {
                height = 1
                width = height * ratio
            }
        }
        let x = min(max(0, cropRect.midX - width / 2), 1 - width)
        let y = min(max(0, cropRect.midY - height / 2), 1 - height)
        cropRect = CGRect(x: x, y: y, width: width, height: height)
    }

    private var accessibilityValue: String {
        let width = Int((cropRect.width * 100).rounded())
        let height = Int((cropRect.height * 100).rounded())
        return "\(width) percent wide, \(height) percent tall"
    }
}
