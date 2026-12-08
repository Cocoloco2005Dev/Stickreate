import Foundation
import CoreGraphics

/// Editable result of a subject segmentation pass.
///
/// Every instance mask is resampled onto one grid (`width` × `height`, top-left
/// row-major), so selection, hit-testing, brush edits and rendering all share a
/// single pixel space. Manual edits are stored as small region deltas, which are
/// also the undo unit.
///
/// This type imports no Vision or UIKit code: the grid work is testable with
/// plain Swift. `MaskRenderer` turns the grid into images.
///
/// Coordinate convention: every normalized point and rect uses a TOP-LEFT
/// origin (0,0 = top-left of the image, 1,1 = bottom-right), matching the rest
/// of the editor.
public struct SubjectMaskModel {

    /// Which rung of the fallback ladder produced this model.
    public enum Source: Equatable {
        /// Apple Vision found one or more foreground instances.
        case visionInstances
        /// VisionKit lifted a single subject (Vision found no instances).
        case visionKitSubject
        /// Nothing was found. The mask keeps the whole image so the manual
        /// tools have something to edit.
        case fullImage
    }

    /// Whether analysis found a subject. Kept separate from analysis errors,
    /// which are thrown by `SubjectSegmenter`.
    public enum Outcome: Equatable {
        case subjects
        case noSubjects
    }

    /// Which rung of the ladder this model came from.
    public let source: Source
    /// Whether analysis found a subject.
    public let outcome: Outcome
    /// Grid width in pixels. Matches `sourceImage.width`.
    public let width: Int
    /// Grid height in pixels. Matches `sourceImage.height`.
    public let height: Int
    /// Canonical, upright source image at exactly `width` × `height` pixels.
    public let sourceImage: CGImage

    /// Kept instances. Vision ids are 1-based (0 is the background); the
    /// VisionKit and full-image fallbacks use id 1. An empty selection renders
    /// an empty mask.
    public private(set) var selected: Set<Int>

    private var instanceMasks: [Int: [UInt8]]
    /// Cached union of the selected instance masks.
    private var baseMask: [UInt8]
    private var history: [Step] = []
    private var redoHistory: [Step] = []

    /// In-progress brush stroke: -1 is untouched, 0 removes, 255 restores.
    private var pending: [Int16]?
    private var pendingRect: GridRect?

    private let maxUndoSteps = 40
    private let maxUndoBytes = 48 * 1024 * 1024

    // MARK: - Init

    /// - Parameters:
    ///   - sourceImage: canonical upright image at `width` × `height` pixels.
    ///   - instanceMasks: one grid-sized mask per instance id (id > 0). Masks
    ///     shorter than the grid are dropped.
    ///   - selected: instances to keep. Ids without a mask are ignored.
    public init(
        sourceImage: CGImage,
        width: Int,
        height: Int,
        instanceMasks: [Int: [UInt8]],
        selected: Set<Int>,
        source: Source,
        outcome: Outcome
    ) {
        let pixelWidth = max(1, width)
        let pixelHeight = max(1, height)
        let count = pixelWidth * pixelHeight

        var valid: [Int: [UInt8]] = [:]
        for (id, mask) in instanceMasks where id > 0 && mask.count >= count {
            valid[id] = Array(mask.prefix(count))
        }
        let keep = selected.intersection(valid.keys)

        self.sourceImage = sourceImage
        self.width = pixelWidth
        self.height = pixelHeight
        self.source = source
        self.outcome = outcome
        self.instanceMasks = valid
        self.selected = keep
        self.baseMask = SubjectMaskModel.union(valid, selected: keep, count: count)
    }

    /// Full-image model: keeps everything and exposes no pickable instances.
    /// Used when analysis finds no subject, so the manual tools still work.
    public static func fullImage(sourceImage: CGImage, width: Int, height: Int) -> SubjectMaskModel {
        let count = max(1, width) * max(1, height)
        return SubjectMaskModel(
            sourceImage: sourceImage,
            width: width,
            height: height,
            instanceMasks: [1: [UInt8](repeating: 255, count: count)],
            selected: [1],
            source: .fullImage,
            outcome: .noSubjects
        )
    }

    // MARK: - Introspection

    /// Instance ids present in the image, sorted. Empty for the full-image
    /// fallback, where there is nothing to pick.
    public var instanceIDs: [Int] {
        source == .fullImage ? [] : instanceMasks.keys.sorted()
    }

    public var canUndo: Bool { !history.isEmpty }
    public var canRedo: Bool { !redoHistory.isEmpty }

    /// Instance under a normalized point (0...1, top-left origin), or `nil`
    /// over the background. Ties go to the lowest instance id so repeated taps
    /// are deterministic. The full-image fallback has no pickable instances.
    public func instanceID(atNormalized point: CGPoint) -> Int? {
        guard source != .fullImage, !instanceMasks.isEmpty else { return nil }
        let index = SubjectMaskModel.pixelIndex(point, width: width, height: height)

        var bestID: Int?
        var bestValue: UInt8 = 0
        for (id, mask) in instanceMasks {
            guard index < mask.count else { continue }
            let value = mask[index]
            guard value >= SubjectMaskModel.hitThreshold else { continue }
            if bestID == nil || value > bestValue || (value == bestValue && id < bestID!) {
                bestID = id
                bestValue = value
            }
        }
        return bestID
    }

    /// Current keep mask, top-left row-major, `width` × `height` bytes.
    /// White (255) keeps, black (0) removes.
    public func maskBytes() -> [UInt8] {
        var mask = baseMask
        for step in history {
            if case .region(let delta) = step {
                delta.apply(to: &mask, gridWidth: width)
            }
        }
        if let pending, let rect = pendingRect {
            for row in 0..<rect.height {
                let start = (rect.minY + row) * width + rect.minX
                for column in 0..<rect.width {
                    let value = pending[start + column]
                    if value >= 0 {
                        mask[start + column] = UInt8(value)
                    }
                }
            }
        }
        return mask
    }

    // MARK: - Instance selection

    /// Replaces the kept instances. Unknown ids are ignored. Records one undo
    /// step.
    public mutating func setSelected(_ ids: Set<Int>) {
        let next = ids.intersection(instanceMasks.keys)
        guard next != selected else { return }
        let previous = selected
        selected = next
        baseMask = SubjectMaskModel.union(instanceMasks, selected: next, count: width * height)
        history.append(.selection(previous: previous, next: next))
        redoHistory.removeAll()
        trimHistory()
    }

    /// Adds or removes one instance from the kept set. Records one undo step.
    public mutating func toggle(instance id: Int) {
        guard instanceMasks[id] != nil else { return }
        var next = selected
        if next.contains(id) {
            next.remove(id)
        } else {
            next.insert(id)
        }
        setSelected(next)
    }

    // MARK: - Manual edits

    /// Starts a stroke. Call once when a drag begins, then `stroke(...)` on
    /// every movement, then `endStroke()` to commit one undo step.
    public mutating func beginStroke() {
        ensurePending()
    }

    /// Paints one brush segment between two normalized points. `radius` is a
    /// fraction of the shorter grid side (clamped 0.01...0.5). `restoring`
    /// paints keep, otherwise remove. Auto-starts a stroke if needed.
    public mutating func stroke(
        from start: CGPoint,
        to end: CGPoint,
        radius: Double,
        restoring: Bool
    ) {
        ensurePending()
        paintSegment(from: start, to: end, radiusFraction: radius, value: restoring ? 255 : 0)
    }

    /// Commits the current stroke as one undo step.
    public mutating func endStroke() {
        commitPending()
    }

    /// Drops the in-progress stroke without recording it.
    public mutating func cancelStroke() {
        pending = nil
        pendingRect = nil
    }

    /// Applies a one-shot brush, rectangle or lasso edit as one undo step.
    public mutating func apply(_ edit: SubjectRegionEdit) {
        ensurePending()
        switch edit.shape {
        case .brush(let from, let to, let radius, let restoring):
            paintSegment(from: from, to: to, radiusFraction: radius, value: restoring ? 255 : 0)
        case .rectangle(let rect, let restoring):
            paintRectangle(rect, value: restoring ? 255 : 0)
        case .lasso(let points, let restoring):
            paintLasso(points, value: restoring ? 255 : 0)
        }
        commitPending()
    }

    /// Reverts the last selection change or region edit.
    public mutating func undo() {
        cancelStroke()
        guard let step = history.popLast() else { return }
        if case .selection(let previous, _) = step {
            selected = previous
            baseMask = SubjectMaskModel.union(instanceMasks, selected: selected, count: width * height)
        }
        redoHistory.append(step)
    }

    /// Reapplies the last undone change.
    public mutating func redo() {
        cancelStroke()
        guard let step = redoHistory.popLast() else { return }
        if case .selection(_, let next) = step {
            selected = next
            baseMask = SubjectMaskModel.union(instanceMasks, selected: selected, count: width * height)
        }
        history.append(step)
    }

    // MARK: - Rendering

    /// Composites `sourceImage` through the current mask at `size`, aspect-fit
    /// and centred on a transparent canvas (RGBA, mask as alpha). Sticker output
    /// is usually 512 × 512.
    public func render(size: CGSize) -> CGImage? {
        MaskRenderer.composite(
            source: sourceImage,
            maskBytes: maskBytes(),
            gridWidth: width,
            gridHeight: height,
            output: size
        )
    }

    public func render(size: Int) -> CGImage? {
        render(size: CGSize(width: size, height: size))
    }

    /// The current mask as a grayscale image at `size`, stretched to fill it
    /// (white keeps). For live overlays, pass the displayed image frame size so
    /// the mask lines up with the image.
    public func renderMask(size: CGSize) -> CGImage? {
        MaskRenderer.maskImage(
            bytes: maskBytes(),
            gridWidth: width,
            gridHeight: height,
            output: size
        )
    }

    // MARK: - Painting internals

    private mutating func ensurePending() {
        if pending == nil {
            pending = [Int16](repeating: -1, count: width * height)
            pendingRect = nil
        }
    }

    private mutating func paintSegment(from start: CGPoint, to end: CGPoint, radiusFraction: Double, value: UInt8) {
        let clamped = min(max(radiusFraction, 0.01), 0.5)
        let radius = CGFloat(clamped) * CGFloat(min(width, height))
        let startPixel = SubjectMaskModel.pixelPoint(start, width: width, height: height)
        let endPixel = SubjectMaskModel.pixelPoint(end, width: width, height: height)

        let dx = endPixel.x - startPixel.x
        let dy = endPixel.y - startPixel.y
        let distance = (dx * dx + dy * dy).squareRoot()
        let spacing = max(0.75, radius * 0.35)
        let steps = max(1, Int((distance / spacing).rounded(.up)))

        for step in 0...steps {
            let t = CGFloat(step) / CGFloat(steps)
            paintDisk(
                center: CGPoint(x: startPixel.x + dx * t, y: startPixel.y + dy * t),
                radius: radius,
                value: value
            )
        }
    }

    private mutating func paintDisk(center: CGPoint, radius: CGFloat, value: UInt8) {
        guard radius > 0 else { return }
        let minX = max(0, Int((center.x - radius).rounded(.down)))
        let maxX = min(width - 1, Int((center.x + radius).rounded(.up)))
        let minY = max(0, Int((center.y - radius).rounded(.down)))
        let maxY = min(height - 1, Int((center.y + radius).rounded(.up)))
        guard minX <= maxX, minY <= maxY else { return }

        let radiusSquared = radius * radius
        var touched = false
        for y in minY...maxY {
            let dy = CGFloat(y) + 0.5 - center.y
            let row = y * width
            for x in minX...maxX {
                let dx = CGFloat(x) + 0.5 - center.x
                if dx * dx + dy * dy <= radiusSquared {
                    pending?[row + x] = Int16(value)
                    touched = true
                }
            }
        }
        if touched {
            expandPendingRect(minX: minX, maxX: maxX, minY: minY, maxY: maxY)
        }
    }

    private mutating func paintRectangle(_ rect: CGRect, value: UInt8) {
        let clamped = rect.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clamped.isNull, clamped.width > 0, clamped.height > 0 else { return }
        let x0 = max(0, Int((clamped.minX * CGFloat(width)).rounded(.down)))
        let y0 = max(0, Int((clamped.minY * CGFloat(height)).rounded(.down)))
        let x1 = min(width, Int((clamped.maxX * CGFloat(width)).rounded(.up)))
        let y1 = min(height, Int((clamped.maxY * CGFloat(height)).rounded(.up)))
        guard x1 > x0, y1 > y0 else { return }

        for y in y0..<y1 {
            let row = y * width
            for x in x0..<x1 {
                pending?[row + x] = Int16(value)
            }
        }
        expandPendingRect(minX: x0, maxX: x1 - 1, minY: y0, maxY: y1 - 1)
    }

    private mutating func paintLasso(_ points: [CGPoint], value: UInt8) {
        guard points.count >= 3 else { return }
        let polygon = points.map { SubjectMaskModel.pixelPoint($0, width: width, height: height) }
        let minX = max(0, Int((polygon.map(\.x).min() ?? 0).rounded(.down)))
        let maxX = min(width - 1, Int((polygon.map(\.x).max() ?? 0).rounded(.up)))
        let minY = max(0, Int((polygon.map(\.y).min() ?? 0).rounded(.down)))
        let maxY = min(height - 1, Int((polygon.map(\.y).max() ?? 0).rounded(.up)))
        guard maxX >= minX, maxY >= minY else { return }

        var touched = false
        for y in minY...maxY {
            let row = y * width
            for x in minX...maxX {
                if SubjectMaskModel.pointInPolygon(polygon, x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5) {
                    pending?[row + x] = Int16(value)
                    touched = true
                }
            }
        }
        if touched {
            expandPendingRect(minX: minX, maxX: maxX, minY: minY, maxY: maxY)
        }
    }

    private mutating func expandPendingRect(minX: Int, maxX: Int, minY: Int, maxY: Int) {
        if let rect = pendingRect {
            pendingRect = GridRect(
                minX: min(rect.minX, minX),
                minY: min(rect.minY, minY),
                maxX: max(rect.maxX, maxX),
                maxY: max(rect.maxY, maxY)
            )
        } else {
            pendingRect = GridRect(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
        }
    }

    private mutating func commitPending() {
        guard let rect = pendingRect, pending != nil, rect.width > 0, rect.height > 0 else {
            pending = nil
            pendingRect = nil
            return
        }
        // Delta stores the resulting mask value for every pixel in the bbox, so
        // unpainted pixels inside the bbox keep the instance union value.
        let mask = maskBytes()
        var bytes = [UInt8](repeating: 0, count: rect.width * rect.height)
        for row in 0..<rect.height {
            let start = (rect.minY + row) * width + rect.minX
            for column in 0..<rect.width {
                bytes[row * rect.width + column] = mask[start + column]
            }
        }
        history.append(.region(GridDelta(
            minX: rect.minX,
            minY: rect.minY,
            width: rect.width,
            height: rect.height,
            bytes: bytes
        )))
        redoHistory.removeAll()
        trimHistory()
        pending = nil
        pendingRect = nil
    }

    private func byteCount(of step: Step) -> Int {
        if case .region(let delta) = step { return delta.bytes.count }
        return 0
    }

    private mutating func trimHistory() {
        while history.count > maxUndoSteps {
            history.removeFirst()
        }
        var total = 0
        for step in history {
            total += byteCount(of: step)
        }
        while total > maxUndoBytes, history.count > 1 {
            total -= byteCount(of: history.removeFirst())
        }
    }

    // MARK: - Pure helpers

    private static let hitThreshold: UInt8 = 16

    private static func union(_ masks: [Int: [UInt8]], selected: Set<Int>, count: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        for id in selected {
            guard let mask = masks[id] else { continue }
            for index in 0..<count where mask[index] > out[index] {
                out[index] = mask[index]
            }
        }
        return out
    }

    /// Normalized top-left point to a pixel coordinate (0...width, 0...height).
    private static func pixelPoint(_ point: CGPoint, width: Int, height: Int) -> CGPoint {
        CGPoint(
            x: min(max(point.x, 0), 1) * CGFloat(width),
            y: min(max(point.y, 0), 1) * CGFloat(height)
        )
    }

    /// Normalized top-left point to a clamped pixel index.
    private static func pixelIndex(_ point: CGPoint, width: Int, height: Int) -> Int {
        let x = min(width - 1, max(0, Int(min(max(point.x, 0), 1) * CGFloat(width))))
        let y = min(height - 1, max(0, Int(min(max(point.y, 0), 1) * CGFloat(height))))
        return y * width + x
    }

    /// Even-odd point-in-polygon test in pixel space.
    private static func pointInPolygon(_ polygon: [CGPoint], x: CGFloat, y: CGFloat) -> Bool {
        var inside = false
        var previous = polygon.count - 1
        for current in 0..<polygon.count {
            let a = polygon[current]
            let b = polygon[previous]
            if (a.y > y) != (b.y > y),
               x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x {
                inside.toggle()
            }
            previous = current
        }
        return inside
    }

    // MARK: - Undo storage

    private enum Step {
        case region(GridDelta)
        case selection(previous: Set<Int>, next: Set<Int>)
    }
}

/// One manual mask edit in normalized (0...1, top-left) coordinates.
public struct SubjectRegionEdit: Equatable {
    public enum Shape: Equatable {
        /// A brush segment. `radius` is a fraction of the shorter grid side.
        case brush(from: CGPoint, to: CGPoint, radius: Double, restoring: Bool)
        /// A filled rectangle.
        case rectangle(CGRect, restoring: Bool)
        /// A filled polygon (at least three points).
        case lasso([CGPoint], restoring: Bool)
    }

    public let shape: Shape

    public init(_ shape: Shape) {
        self.shape = shape
    }

    public static func brush(
        from: CGPoint,
        to: CGPoint,
        radius: Double = 0.08,
        restoring: Bool
    ) -> SubjectRegionEdit {
        SubjectRegionEdit(.brush(from: from, to: to, radius: radius, restoring: restoring))
    }

    public static func rectangle(_ rect: CGRect, restoring: Bool) -> SubjectRegionEdit {
        SubjectRegionEdit(.rectangle(rect, restoring: restoring))
    }

    public static func lasso(_ points: [CGPoint], restoring: Bool) -> SubjectRegionEdit {
        SubjectRegionEdit(.lasso(points, restoring: restoring))
    }
}

/// Inclusive pixel bounds of a pending stroke.
private struct GridRect {
    let minX: Int
    let minY: Int
    let maxX: Int
    let maxY: Int

    var width: Int { maxX - minX + 1 }
    var height: Int { maxY - minY + 1 }
}

/// A rectangle of literal mask values applied on top of the instance union.
private struct GridDelta {
    let minX: Int
    let minY: Int
    let width: Int
    let height: Int
    let bytes: [UInt8]

    func apply(to mask: inout [UInt8], gridWidth: Int) {
        guard width > 0, height > 0, bytes.count >= width * height else { return }
        for row in 0..<height {
            let start = (minY + row) * gridWidth + minX
            guard start >= 0, start + width <= mask.count else { continue }
            let source = row * width
            mask.replaceSubrange(start..<(start + width), with: bytes[source..<(source + width)])
        }
    }
}
