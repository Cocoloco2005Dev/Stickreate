import SwiftUI
import UIKit
import Observation

/// Lets the Create flow read how the photo was edited (for the row note)
/// without changing `StickerEditorView`'s `onDone` signature.
final class AdjustReport {
    var note = ""
}

/// The seven tools of the Adjust strip. `full` is an action, never the active tool.
enum AdjustTool: String, CaseIterable, Identifiable, Hashable {
    case select
    case rectangle
    case lasso
    case brush
    case erase
    case crop
    case full

    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: String(localized: "Select")
        case .rectangle: String(localized: "Rectangle")
        case .lasso: String(localized: "Lasso")
        case .brush: String(localized: "Brush")
        case .erase: String(localized: "Erase")
        case .crop: String(localized: "Crop")
        case .full: String(localized: "Full")
        }
    }

    var symbol: String {
        switch self {
        case .select: "person.crop.rectangle"
        case .rectangle: "rectangle.dashed"
        case .lasso: "lasso"
        case .brush: "paintbrush"
        case .erase: "eraser"
        case .crop: "crop"
        case .full: "photo"
        }
    }

    var identifier: String {
        switch self {
        case .select: "adjust.tool.cut"
        case .rectangle: "adjust.tool.rectangle"
        case .lasso: "adjust.tool.lasso"
        case .brush: "adjust.tool.brush"
        case .erase: "adjust.tool.erase"
        case .crop: "adjust.tool.crop"
        case .full: "adjust.full"
        }
    }
}

/// Outline of one detected subject, drawn over the canvas in Select mode.
struct InstanceOverlay: Identifiable {
    let id: Int
    /// White outline on transparent, tinted by the view.
    let outline: UIImage
    /// Subject bounds in normalized image coordinates (top-left origin).
    let bounds: CGRect
}

/// State behind `StickerEditorView`: the editable mask model, the live preview,
/// subject analysis and the final render. All mask edits go through
/// `SubjectMaskModel`, so undo and redo are the model's own.
@MainActor
@Observable
final class AdjustSession {

    enum Analysis: Equatable {
        /// Not started. Manual tools work on the whole image.
        case idle
        case finding
        case found
        case noSubjects
        case failed(String)
    }

    static let fullCrop = CGRect(x: 0, y: 0, width: 1, height: 1)

    private(set) var model: SubjectMaskModel?
    private(set) var analysis: Analysis = .idle
    /// Live composite of the photo through the current mask.
    private(set) var preview: UIImage?
    /// The photo itself (upright, bounded), shown until the first composite.
    private(set) var sourceImage: UIImage?
    private(set) var overlays: [InstanceOverlay] = []
    /// A finished analysis that arrived after the user had already edited.
    private(set) var pendingFound: SubjectMaskModel?
    /// True while the working mask comes from an analysis result.
    private(set) var usingAnalysis = false
    var loadFailed = false
    var cropRect = AdjustSession.fullCrop

    @ObservationIgnored private var canonical: UIImage?
    @ObservationIgnored private var pristine: SubjectMaskModel?
    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    @ObservationIgnored private var renderDirty = false
    @ObservationIgnored private var overlayTask: Task<Void, Never>?

    // MARK: - Derived

    var hasModel: Bool { model != nil }
    var canUndo: Bool { model?.canUndo ?? false }
    var canRedo: Bool { model?.canRedo ?? false }

    var gridSize: CGSize {
        guard let model else { return .zero }
        return CGSize(width: model.width, height: model.height)
    }

    var displayImage: UIImage? { preview ?? sourceImage }

    var hasCrop: Bool {
        cropRect.minX > 0.001 || cropRect.minY > 0.001
            || cropRect.width < 0.999 || cropRect.height < 0.999
    }

    var hasEdits: Bool { canUndo || hasCrop }

    var instanceIDs: [Int] { model?.instanceIDs ?? [] }

    var keptCount: Int {
        guard let model else { return 0 }
        return model.instanceIDs.filter { model.selected.contains($0) }.count
    }

    /// Which rung of the fallback ladder produced the working mask.
    var ladderSource: SubjectMaskModel.Source? { model?.source }

    func isKept(_ id: Int) -> Bool {
        model?.selected.contains(id) ?? false
    }

    // MARK: - Loading

    func prepare(image: UIImage, preAnalyzed: SubjectMaskModel?, analyzeNow: Bool) async {
        let canonical = await Task.detached(priority: .userInitiated) { () -> UIImage in
            let upright = image.upNormalized() ?? image
            return upright.scaled(toMaxDimension: CGFloat(SubjectSegmenter.defaultMaxDimension))
        }.value
        self.canonical = canonical

        if let preAnalyzed {
            pristine = preAnalyzed
            install(preAnalyzed)
            scheduleOverlays()
            return
        }

        guard let cgImage = canonical.cgImage else {
            loadFailed = true
            return
        }
        model = SubjectMaskModel.fullImage(
            sourceImage: cgImage,
            width: cgImage.width,
            height: cgImage.height
        )
        sourceImage = UIImage(cgImage: cgImage)
        if analyzeNow { analyze() }
    }

    // MARK: - Analysis

    /// Runs subject analysis. Manual tools stay usable while it runs.
    func analyze() {
        guard analysisTask == nil, let canonical else { return }
        analysis = .finding
        analysisTask = Task { [weak self] in
            do {
                let result = try await SubjectSegmenter.analyze(canonical)
                guard let self else { return }
                self.analysisTask = nil
                if Task.isCancelled { return }
                self.adopt(result)
            } catch {
                guard let self else { return }
                self.analysisTask = nil
                self.analysis = .failed(
                    (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                )
            }
        }
    }

    private func adopt(_ result: SubjectMaskModel) {
        pristine = result
        scheduleOverlays()
        if canUndo && result.outcome == .subjects {
            // Do not throw away the user's edits: offer the result instead.
            pendingFound = result
            analysis = .found
        } else if canUndo {
            analysis = .noSubjects
        } else {
            install(result)
        }
    }

    private func install(_ result: SubjectMaskModel) {
        model = result
        sourceImage = UIImage(cgImage: result.sourceImage)
        usingAnalysis = result.outcome == .subjects
        analysis = result.outcome == .subjects ? .found : .noSubjects
        pendingFound = nil
        scheduleRender()
    }

    /// Replaces the user's edits with the analysis result.
    func useFoundSubjects() {
        guard let pendingFound else { return }
        install(pendingFound)
    }

    // MARK: - Edits (all through the model)

    /// Toggles the subject under a normalized point. Returns its id, or nil
    /// when the tap landed on the background.
    @discardableResult
    func toggleInstance(atNormalized point: CGPoint) -> Int? {
        guard let id = model?.instanceID(atNormalized: point) else { return nil }
        model?.toggle(instance: id)
        scheduleRender()
        return id
    }

    func toggleInstance(id: Int) {
        model?.toggle(instance: id)
        scheduleRender()
    }

    func apply(_ edit: SubjectRegionEdit) {
        model?.apply(edit)
        scheduleRender()
    }

    func beginStroke() {
        model?.beginStroke()
    }

    func stroke(from start: CGPoint, to end: CGPoint, radius: Double, restoring: Bool) {
        model?.stroke(from: start, to: end, radius: radius, restoring: restoring)
        scheduleRender()
    }

    func endStroke() {
        model?.endStroke()
        scheduleRender()
    }

    func undo() {
        model?.undo()
        scheduleRender()
    }

    func redo() {
        model?.redo()
        scheduleRender()
    }

    /// Keeps the whole image again (one undo step).
    func keepWholeImage() {
        apply(.rectangle(AdjustSession.fullCrop, restoring: true))
    }

    /// Removes everything outside `rect` (one undo step). Even-odd fill of the
    /// full frame with the rectangle cut out of it.
    func keepOnly(rect: CGRect) {
        apply(.lasso(AdjustSession.complement(of: rect.standardized), restoring: false))
    }

    /// Removes everything outside the lasso (one undo step).
    func keepOnly(lasso points: [CGPoint]) {
        guard points.count >= 3, let first = points.first else { return }
        apply(.lasso(AdjustSession.outerFrame + points + [first, .zero], restoring: false))
    }

    private static let outerFrame: [CGPoint] = [
        CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0),
        CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1),
        CGPoint(x: 0, y: 0)
    ]

    private static func complement(of rect: CGRect) -> [CGPoint] {
        outerFrame + [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.minY), .zero
        ]
    }

    func resetCrop() {
        cropRect = AdjustSession.fullCrop
    }

    // MARK: - Live preview

    private func scheduleRender() {
        renderDirty = true
        guard renderTask == nil, model != nil else { return }
        renderTask = Task { [weak self] in
            while let self, self.renderDirty, let snapshot = self.model {
                self.renderDirty = false
                let size = AdjustSession.previewSize(for: snapshot)
                let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                    guard let cgImage = snapshot.render(size: size) else { return nil }
                    return UIImage(cgImage: cgImage)
                }.value
                if let image { self.preview = image }
            }
            self?.renderTask = nil
        }
    }

    /// Same aspect as the grid, longest side at most 720 px, so the preview
    /// maps onto the displayed image frame without letterboxing.
    nonisolated private static func previewSize(for model: SubjectMaskModel) -> CGSize {
        let longest = CGFloat(max(model.width, model.height))
        let scale = min(1, 720 / max(longest, 1))
        return CGSize(
            width: max(1, (CGFloat(model.width) * scale).rounded()),
            height: max(1, (CGFloat(model.height) * scale).rounded())
        )
    }

    // MARK: - Subject overlays

    private func scheduleOverlays() {
        guard let pristine, !pristine.instanceIDs.isEmpty else {
            overlays = []
            return
        }
        overlayTask?.cancel()
        overlayTask = Task { [weak self] in
            let built = await Task.detached(priority: .utility) {
                AdjustSession.buildOverlays(from: pristine)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.overlays = built
        }
    }

    nonisolated private static func buildOverlays(from pristine: SubjectMaskModel) -> [InstanceOverlay] {
        let width = pristine.width
        let height = pristine.height
        let step = max(1, Int((Double(max(width, height)) / 320).rounded(.up)))
        let outWidth = max(1, width / step)
        let outHeight = max(1, height / step)
        let thickness = 3

        var result: [InstanceOverlay] = []
        for id in pristine.instanceIDs {
            var single = pristine
            single.setSelected([id])
            let bytes = single.maskBytes()
            guard bytes.count >= width * height else { continue }

            func isOn(_ x: Int, _ y: Int) -> Bool {
                guard x >= 0, y >= 0, x < outWidth, y < outHeight else { return false }
                return bytes[(y * step) * width + x * step] >= 128
            }

            var pixels = [UInt8](repeating: 0, count: outWidth * outHeight * 4)
            var minX = outWidth, minY = outHeight, maxX = -1, maxY = -1
            for y in 0..<outHeight {
                for x in 0..<outWidth where isOn(x, y) {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                    let edge = !isOn(x - thickness, y) || !isOn(x + thickness, y)
                        || !isOn(x, y - thickness) || !isOn(x, y + thickness)
                    if edge {
                        let base = (y * outWidth + x) * 4
                        pixels[base] = 255
                        pixels[base + 1] = 255
                        pixels[base + 2] = 255
                        pixels[base + 3] = 255
                    }
                }
            }
            guard maxX >= minX, maxY >= minY,
                  let provider = CGDataProvider(data: Data(pixels) as CFData),
                  let image = CGImage(
                    width: outWidth,
                    height: outHeight,
                    bitsPerComponent: 8,
                    bitsPerPixel: 32,
                    bytesPerRow: outWidth * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: provider,
                    decode: nil,
                    shouldInterpolate: true,
                    intent: .defaultIntent
                  ) else { continue }

            let bounds = CGRect(
                x: CGFloat(minX) / CGFloat(outWidth),
                y: CGFloat(minY) / CGFloat(outHeight),
                width: CGFloat(maxX - minX + 1) / CGFloat(outWidth),
                height: CGFloat(maxY - minY + 1) / CGFloat(outHeight)
            )
            result.append(InstanceOverlay(id: id, outline: UIImage(cgImage: image), bounds: bounds))
        }
        return result
    }

    // MARK: - Final output

    /// Renders the sticker image: `render(size: 512)` of the model, or the
    /// cropped region fitted into the same 512 canvas.
    func renderFinal() async -> UIImage? {
        guard let snapshot = model else { return nil }
        let crop = hasCrop ? cropRect : nil
        return await Task.detached(priority: .userInitiated) {
            AdjustSession.compose(snapshot, crop: crop)
        }.value
    }

    nonisolated private static func compose(_ model: SubjectMaskModel, crop: CGRect?) -> UIImage? {
        guard let crop else {
            return model.render(size: Limits.canvas).map { UIImage(cgImage: $0) }
        }

        let full = CGSize(width: model.width, height: model.height)
        guard let composite = model.render(size: full) else { return nil }
        let pixelRect = CGRect(
            x: crop.minX * CGFloat(composite.width),
            y: crop.minY * CGFloat(composite.height),
            width: crop.width * CGFloat(composite.width),
            height: crop.height * CGFloat(composite.height)
        ).integral.intersection(CGRect(x: 0, y: 0, width: composite.width, height: composite.height))
        guard !pixelRect.isEmpty, let cropped = composite.cropping(to: pixelRect) else { return nil }

        let side = CGFloat(Limits.canvas)
        let aspect = CGFloat(cropped.width) / CGFloat(cropped.height)
        let drawSize = aspect >= 1
            ? CGSize(width: side, height: side / aspect)
            : CGSize(width: side * aspect, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            UIImage(cgImage: cropped).draw(in: CGRect(
                x: (side - drawSize.width) / 2,
                y: (side - drawSize.height) / 2,
                width: drawSize.width,
                height: drawSize.height
            ))
        }
    }

    /// Short description of what the user did, for the queue row.
    func summaryNote() -> String {
        var parts: [String] = []
        if usingAnalysis {
            parts.append(String(localized: "Intelligent Cut applied"))
        } else if canUndo {
            parts.append(String(localized: "Edited"))
        } else {
            parts.append(String(localized: "Original background"))
        }
        if hasCrop { parts.append(String(localized: "Cropped")) }
        return parts.joined(separator: ", ")
    }
}
