import SwiftUI
import UIKit

/// "Adjust" editor for a single still image.
///
/// The photo sits on a checkerboard canvas (zoom and pan) above one hint line,
/// a context row and a single glass tool strip. Everything is non-destructive
/// through `SubjectMaskModel` (owned by `AdjustSession`): Select toggles the
/// detected subjects, Rectangle, Lasso, Brush and Erase edit the mask, and
/// Undo and Redo are the model's own. Nothing is removed until the user asks:
/// the editor opens on the whole photo, and subject analysis only runs when
/// Select is used (or when the caller says Intelligent Cut was chosen).
@MainActor
struct StickerEditorView: View {
    let source: StickerSource
    /// What the Background step decided. `.aiCut` starts subject analysis at
    /// once; `.original` keeps the whole photo until Select is used.
    let initialBackground: StickerBackgroundChoice
    /// Analysis already finished by the Background step, so it is not repeated.
    let preAnalyzed: SubjectMaskModel?
    /// Receives a short description of the edit when Apply succeeds.
    let report: AdjustReport?
    let onDone: (StickerItem) -> Void

    init(
        source: StickerSource,
        initialBackground: StickerBackgroundChoice = .original,
        preAnalyzed: SubjectMaskModel? = nil,
        report: AdjustReport? = nil,
        onDone: @escaping (StickerItem) -> Void
    ) {
        self.source = source
        self.initialBackground = initialBackground
        self.preAnalyzed = preAnalyzed
        self.report = report
        self.onDone = onDone
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var session = AdjustSession()
    @State private var didStart = false

    @State private var tool: AdjustTool = .select
    @State private var mode: KeepRemove = .remove
    @State private var brushRadius: Double = 0.06

    // Canvas transform
    @State private var zoom: CGFloat = 1
    @State private var zoomStart: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var panStart: CGSize = .zero
    @State private var magnifying = false
    @State private var dragActive = false

    // Active drag state
    @State private var lastBrushPoint: CGPoint?
    @State private var rectStart: CGPoint?
    @State private var rectCurrent: CGRect?
    @State private var lassoPoints: [CGPoint] = []

    // Crop
    @State private var cropInitial = AdjustSession.fullCrop
    @State private var cropDragging = false
    @State private var cropHandleInUse: CropHandle?

    // Dialogs and saving
    @State private var showDiscard = false
    @State private var showFullConfirm = false
    @State private var isSaving = false
    @State private var saveStage: String?
    @State private var errorMessage: String?
    @State private var successPulse = 0
    @State private var selectionPulse = 0

    private let maxZoom: CGFloat = 6

    // MARK: - Body

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Adjust")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbarContent }
        }
        .task { await start() }
        .confirmationDialog("Discard changes?", isPresented: $showDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) { }
        }
        .confirmationDialog("Reset all mask edits?", isPresented: $showFullConfirm, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { restoreWholeImage() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("The whole photo comes back. You can undo this.")
        }
        .alert("Couldn't Apply", isPresented: errorBinding) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .haptic(.success, trigger: successPulse)
        .haptic(.selection, trigger: selectionPulse)
        .haptic(.selection, trigger: mode)
        .interactiveDismissDisabled(session.hasEdits || isSaving)
    }

    @ViewBuilder
    private var content: some View {
        if session.hasModel {
            VStack(spacing: 0) {
                canvasArea
                controlLayer
            }
        } else if session.loadFailed {
            EmptyState(
                symbol: "exclamationmark.triangle",
                title: String(localized: "Couldn't Open This Photo"),
                message: String(localized: "Try choosing a different photo.")
            ) {
                Button("Try Again") { retryLoad() }
                    .buttonStyle(.glassProminent)
                Button("Cancel", role: .cancel) { dismiss() }
            }
        } else {
            LoadingState(title: String(localized: "Preparing photo…"))
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { cancel() }
                .disabled(isSaving)
                .accessibilityIdentifier("adjust.cancel")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                session.undo()
                selectionPulse += 1
            } label: {
                Label("Undo", systemImage: "arrow.uturn.backward")
            }
            .disabled(!session.canUndo || isSaving)
            .accessibilityIdentifier("adjust.undo")

            Button {
                session.redo()
                selectionPulse += 1
            } label: {
                Label("Redo", systemImage: "arrow.uturn.forward")
            }
            .disabled(!session.canRedo || isSaving)
            .accessibilityIdentifier("adjust.redo")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .confirmationAction) {
            Button {
                apply()
            } label: {
                if isSaving {
                    ProgressView()
                } else {
                    Text("Apply")
                }
            }
            .buttonStyle(.glassProminent)
            .disabled(!session.hasModel || isSaving)
            .accessibilityIdentifier("adjust.apply")
        }
    }

    // MARK: - Canvas

    private var canvasArea: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let frame = StickerGeometry.imageFrame(
                canvas: size,
                imageSize: session.gridSize,
                zoom: zoom,
                pan: pan
            )

            ZStack {
                CheckerboardView()

                if let image = session.displayImage {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: max(frame.width, 1), height: max(frame.height, 1))
                        .position(x: frame.midX, y: frame.midY)
                        .accessibilityHidden(true)
                }

                canvasOverlays(frame: frame)
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(canvasGesture(frame: frame, canvas: size))
            .simultaneousGesture(magnifyGesture(canvas: size))
            .allowsHitTesting(!isSaving)
            .overlay(alignment: .top) { zoomChip(canvas: size) }
            .overlay(alignment: .topTrailing) { statusChip }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Image canvas"))
            .accessibilityValue(Text("Zoom \(Int((zoom * 100).rounded())) percent"))
            .accessibilityIdentifier("adjust.canvas")
            .accessibilityAction(named: Text("Zoom In")) { setZoom(zoom + 0.5, canvas: size) }
            .accessibilityAction(named: Text("Zoom Out")) { setZoom(zoom - 0.5, canvas: size) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func zoomChip(canvas: CGSize) -> some View {
        if zoom > 1.01 {
            Button {
                setZoom(1, canvas: canvas)
            } label: {
                Text("\(Int((zoom * 100).rounded()))%")
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, DS.Space.md)
                    .frame(minHeight: DS.minTapTarget)
                    .background(DS.ColorRole.mediaScrim, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, DS.Space.xs)
            .accessibilityLabel(Text("Zoom \(Int((zoom * 100).rounded())) percent"))
            .accessibilityHint(Text("Resets the zoom"))
            .accessibilityIdentifier("adjust.zoomChip")
        }
    }

    /// Non-blocking analysis status. Manual tools stay usable behind it.
    @ViewBuilder
    private var statusChip: some View {
        if session.analysis == .finding {
            chip {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
                Text("Finding subjects…")
            }
        } else if case .failed = session.analysis {
            chip {
                Image(systemName: "exclamationmark.triangle.fill")
                Text("Couldn't find subjects")
                Button {
                    session.analyze()
                } label: {
                    Text("Try Again")
                        .underline()
                        .frame(minHeight: DS.minTapTarget)
                }
                .buttonStyle(.plain)
            }
        } else if session.pendingFound != nil {
            chip {
                Image(systemName: "person.crop.rectangle")
                Text("Subjects found")
                Button {
                    session.useFoundSubjects()
                    selectionPulse += 1
                } label: {
                    Text("Use Subjects")
                        .underline()
                        .frame(minHeight: DS.minTapTarget)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func chip<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: DS.Space.sm) {
            content()
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.white)
        .padding(.horizontal, DS.Space.md)
        .frame(minHeight: DS.minTapTarget)
        .background(DS.ColorRole.mediaScrim, in: Capsule())
        .padding(DS.Space.sm)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("adjust.status")
    }

    // MARK: - Overlays

    @ViewBuilder
    private func canvasOverlays(frame: CGRect) -> some View {
        if tool == .select {
            ForEach(session.overlays) { overlay in
                let kept = session.isKept(overlay.id)
                Image(uiImage: overlay.outline)
                    .renderingMode(.template)
                    .resizable()
                    .foregroundStyle(kept ? DS.ColorRole.accent : Color.white.opacity(0.8))
                    .frame(width: max(frame.width, 1), height: max(frame.height, 1))
                    .position(x: frame.midX, y: frame.midY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            subjectElements(frame: frame)
        }

        regionOverlay(frame: frame)

        if tool == .crop || session.hasCrop {
            cropOverlay(frame: frame)
        }
    }

    /// One VoiceOver element per subject, so toggling never needs a touch.
    private func subjectElements(frame: CGRect) -> some View {
        ForEach(Array(session.overlays.enumerated()), id: \.element.id) { index, overlay in
            let rect = CGRect(
                x: frame.minX + overlay.bounds.minX * frame.width,
                y: frame.minY + overlay.bounds.minY * frame.height,
                width: overlay.bounds.width * frame.width,
                height: overlay.bounds.height * frame.height
            )
            Color.clear
                .frame(width: max(rect.width, 1), height: max(rect.height, 1))
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel(Text("Subject \(index + 1)"))
                .accessibilityValue(subjectValue(overlay.id))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { toggleSubject(overlay.id) }
                .accessibilityIdentifier("adjust.subject.\(index)")
        }
    }

    private func subjectValue(_ id: Int) -> String {
        session.isKept(id) ? String(localized: "Kept") : String(localized: "Removed")
    }

    @ViewBuilder
    private func regionOverlay(frame: CGRect) -> some View {
        if tool == .rectangle, let rect = rectCurrent {
            regionShape(Path(canvasRect(rect, in: frame)))
        } else if tool == .lasso, lassoPoints.count >= 2 {
            regionShape(lassoPath(frame: frame))
        }
    }

    private func regionShape(_ path: Path) -> some View {
        let tint: Color = mode == .keep ? DS.ColorRole.accent : .red
        return ZStack {
            path.fill(tint.opacity(0.2))
            path.stroke(tint, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func lassoPath(frame: CGRect) -> Path {
        var path = Path()
        let points = lassoPoints.map { StickerGeometry.canvasPoint($0, in: frame) }
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() { path.addLine(to: point) }
        path.closeSubpath()
        return path
    }

    /// Dims outside the crop, draws thirds and a border; corner knobs only
    /// while Crop is the active tool.
    private func cropOverlay(frame: CGRect) -> some View {
        let crop = cropFrame(frame: frame)
        let active = tool == .crop
        let corners = [
            CGPoint(x: crop.minX, y: crop.minY),
            CGPoint(x: crop.maxX, y: crop.minY),
            CGPoint(x: crop.minX, y: crop.maxY),
            CGPoint(x: crop.maxX, y: crop.maxY)
        ]

        return ZStack {
            Path { path in
                path.addRect(frame)
                path.addRect(crop)
            }
            .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))

            if active {
                Path { path in
                    for index in 1...2 {
                        let x = crop.minX + crop.width * CGFloat(index) / 3
                        path.move(to: CGPoint(x: x, y: crop.minY))
                        path.addLine(to: CGPoint(x: x, y: crop.maxY))
                        let y = crop.minY + crop.height * CGFloat(index) / 3
                        path.move(to: CGPoint(x: crop.minX, y: y))
                        path.addLine(to: CGPoint(x: crop.maxX, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.4), lineWidth: 1)
            }

            Rectangle()
                .stroke(Color.white, lineWidth: 2)
                .frame(width: max(crop.width, 1), height: max(crop.height, 1))
                .position(x: crop.midX, y: crop.midY)

            if active {
                ForEach(corners.indices, id: \.self) { index in
                    Circle()
                        .fill(Color.white)
                        .frame(width: 20, height: 20)
                        .overlay(Circle().stroke(DS.ColorRole.accent, lineWidth: 3))
                        .position(corners[index])
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Crop area"))
        .accessibilityValue(Text(cropAccessibilityValue))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjustCrop(expanding: true)
            case .decrement: adjustCrop(expanding: false)
            @unknown default: break
            }
        }
        .accessibilityIdentifier("adjust.cropArea")
    }

    // MARK: - Gestures

    private func canvasGesture(frame: CGRect, canvas: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard !magnifying, !isSaving else { return }
                switch tool {
                case .select:
                    if !dragActive {
                        dragActive = true
                        panStart = pan
                    }
                    let candidate = CGSize(
                        width: panStart.width + value.translation.width,
                        height: panStart.height + value.translation.height
                    )
                    pan = StickerGeometry.clampedPan(
                        candidate,
                        canvas: canvas,
                        imageSize: session.gridSize,
                        zoom: zoom
                    )
                case .brush, .erase:
                    paint(value, frame: frame)
                case .rectangle:
                    updateRectangle(value, frame: frame)
                case .lasso:
                    updateLasso(value, frame: frame)
                case .crop:
                    updateCrop(value, frame: frame)
                case .full:
                    break
                }
            }
            .onEnded { value in
                guard !magnifying, !isSaving else {
                    cancelActiveDrag()
                    return
                }
                switch tool {
                case .select:
                    let moved = hypot(value.translation.width, value.translation.height)
                    if dragActive && moved < 8 {
                        // A tap, not a pan: undo the tiny shift and pick.
                        pan = panStart
                        selectSubject(at: value.location, frame: frame)
                    }
                    dragActive = false
                case .brush, .erase:
                    if lastBrushPoint != nil { session.endStroke() }
                    lastBrushPoint = nil
                case .rectangle:
                    commitRectangle()
                case .lasso:
                    commitLasso()
                case .crop:
                    finishCrop()
                case .full:
                    break
                }
            }
    }

    private func magnifyGesture(canvas: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if !magnifying {
                    magnifying = true
                    zoomStart = zoom
                    cancelActiveDrag()
                }
                zoom = min(max(zoomStart * value.magnification, 1), maxZoom)
                pan = StickerGeometry.clampedPan(
                    pan,
                    canvas: canvas,
                    imageSize: session.gridSize,
                    zoom: zoom
                )
            }
            .onEnded { _ in
                magnifying = false
                zoomStart = zoom
            }
    }

    /// Drops a half-made stroke or region when a second finger arrives.
    private func cancelActiveDrag() {
        if lastBrushPoint != nil { session.endStroke() }
        lastBrushPoint = nil
        rectStart = nil
        rectCurrent = nil
        lassoPoints = []
        cropDragging = false
        cropHandleInUse = nil
        dragActive = false
    }

    private func setZoom(_ value: CGFloat, canvas: CGSize) {
        zoom = min(max(value, 1), maxZoom)
        zoomStart = zoom
        pan = StickerGeometry.clampedPan(pan, canvas: canvas, imageSize: session.gridSize, zoom: zoom)
    }

    // MARK: - Select

    private func selectSubject(at location: CGPoint, frame: CGRect) {
        guard frame.contains(location) else { return }
        if session.analysis == .idle {
            session.analyze()
            return
        }
        let point = StickerGeometry.normalized(location, in: frame)
        if let id = session.toggleInstance(atNormalized: point) {
            selectionPulse += 1
            announceToggle(id)
        }
    }

    private func toggleSubject(_ id: Int) {
        session.toggleInstance(id: id)
        selectionPulse += 1
        announceToggle(id)
    }

    private func announceToggle(_ id: Int) {
        let ordinal = (session.instanceIDs.firstIndex(of: id) ?? 0) + 1
        let state = session.isKept(id) ? String(localized: "kept") : String(localized: "removed")
        let message = String(
            localized: "Subject \(ordinal) \(state). \(session.keptCount) of \(session.instanceIDs.count) kept."
        )
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    // MARK: - Manual tools

    private func paint(_ value: DragGesture.Value, frame: CGRect) {
        let point = StickerGeometry.normalized(value.location, in: frame)
        if lastBrushPoint == nil { session.beginStroke() }
        session.stroke(
            from: lastBrushPoint ?? point,
            to: point,
            radius: brushRadius,
            restoring: tool == .brush
        )
        lastBrushPoint = point
    }

    private func updateRectangle(_ value: DragGesture.Value, frame: CGRect) {
        let start = rectStart ?? StickerGeometry.normalized(value.startLocation, in: frame)
        rectStart = start
        let current = StickerGeometry.normalized(value.location, in: frame)
        rectCurrent = CGRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        )
    }

    private func commitRectangle() {
        defer {
            rectStart = nil
            rectCurrent = nil
        }
        guard let rect = rectCurrent, rect.width > 0.01, rect.height > 0.01 else { return }
        if mode == .keep {
            session.keepOnly(rect: rect)
        } else {
            session.apply(.rectangle(rect, restoring: false))
        }
        selectionPulse += 1
    }

    private func updateLasso(_ value: DragGesture.Value, frame: CGRect) {
        let point = StickerGeometry.normalized(value.location, in: frame)
        if let last = lassoPoints.last {
            let dx = point.x - last.x
            let dy = point.y - last.y
            if dx * dx + dy * dy < 0.00002 { return }
        }
        lassoPoints.append(point)
    }

    private func commitLasso() {
        defer { lassoPoints = [] }
        guard lassoPoints.count >= 3 else { return }
        if mode == .keep {
            session.keepOnly(lasso: lassoPoints)
        } else {
            session.apply(.lasso(lassoPoints, restoring: false))
        }
        selectionPulse += 1
    }

    // MARK: - Crop

    private func updateCrop(_ value: DragGesture.Value, frame: CGRect) {
        if !cropDragging {
            cropDragging = true
            cropInitial = session.cropRect
            cropHandleInUse = cropHandle(at: value.startLocation, in: cropFrame(frame: frame))
        }
        let handle = cropHandleInUse ?? .new
        if handle == .new {
            let start = StickerGeometry.normalized(value.startLocation, in: frame)
            let current = StickerGeometry.normalized(value.location, in: frame)
            session.cropRect = CGRect(
                x: min(start.x, current.x),
                y: min(start.y, current.y),
                width: abs(current.x - start.x),
                height: abs(current.y - start.y)
            )
        } else {
            session.cropRect = updatedCropRect(
                handle: handle,
                initial: cropInitial,
                translation: value.translation,
                frame: frame
            )
        }
    }

    private func finishCrop() {
        cropDragging = false
        cropHandleInUse = nil
        let rect = session.cropRect
        if rect.width < 0.08 || rect.height < 0.08 {
            session.resetCrop()
        }
    }

    private func cropHandle(at point: CGPoint, in crop: CGRect) -> CropHandle {
        let corners: [(CropHandle, CGPoint)] = [
            (.topLeft, CGPoint(x: crop.minX, y: crop.minY)),
            (.topRight, CGPoint(x: crop.maxX, y: crop.minY)),
            (.bottomLeft, CGPoint(x: crop.minX, y: crop.maxY)),
            (.bottomRight, CGPoint(x: crop.maxX, y: crop.maxY))
        ]
        for (handle, corner) in corners {
            let dx = point.x - corner.x
            let dy = point.y - corner.y
            if (dx * dx + dy * dy).squareRoot() <= DS.minTapTarget { return handle }
        }
        if session.hasCrop, crop.insetBy(dx: -24, dy: -24).contains(point) { return .move }
        return .new
    }

    private func updatedCropRect(
        handle: CropHandle,
        initial: CGRect,
        translation: CGSize,
        frame: CGRect
    ) -> CGRect {
        guard frame.width > 0, frame.height > 0 else { return initial }
        let dx = translation.width / frame.width
        let dy = translation.height / frame.height
        let minSize: CGFloat = 0.08

        switch handle {
        case .move:
            let x = min(max(0, initial.minX + dx), 1 - initial.width)
            let y = min(max(0, initial.minY + dy), 1 - initial.height)
            return CGRect(x: x, y: y, width: initial.width, height: initial.height)

        case .topLeft:
            let x = min(max(0, initial.minX + dx), initial.maxX - minSize)
            let y = min(max(0, initial.minY + dy), initial.maxY - minSize)
            return CGRect(x: x, y: y, width: initial.maxX - x, height: initial.maxY - y)

        case .topRight:
            let maxX = max(min(1, initial.maxX + dx), initial.minX + minSize)
            let y = min(max(0, initial.minY + dy), initial.maxY - minSize)
            return CGRect(x: initial.minX, y: y, width: maxX - initial.minX, height: initial.maxY - y)

        case .bottomLeft:
            let x = min(max(0, initial.minX + dx), initial.maxX - minSize)
            let maxY = max(min(1, initial.maxY + dy), initial.minY + minSize)
            return CGRect(x: x, y: initial.minY, width: initial.maxX - x, height: maxY - initial.minY)

        case .bottomRight:
            let maxX = max(min(1, initial.maxX + dx), initial.minX + minSize)
            let maxY = max(min(1, initial.maxY + dy), initial.minY + minSize)
            return CGRect(
                x: initial.minX,
                y: initial.minY,
                width: maxX - initial.minX,
                height: maxY - initial.minY
            )

        case .new:
            return initial
        }
    }

    /// Largest centred crop with the given pixel aspect ratio (width / height).
    private func applyRatio(_ ratio: CGFloat?) {
        guard let ratio else {
            session.resetCrop()
            return
        }
        let grid = session.gridSize
        guard grid.width > 0, grid.height > 0 else { return }
        var width: CGFloat = 1
        var height = width * grid.width / (ratio * grid.height)
        if height > 1 {
            height = 1
            width = height * ratio * grid.height / grid.width
        }
        session.cropRect = CGRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height)
    }

    private func adjustCrop(expanding: Bool) {
        let rect = session.cropRect
        let delta: CGFloat = expanding ? 0.05 : -0.05
        let width = min(max(rect.width + delta, 0.1), 1)
        let height = min(max(rect.height + delta, 0.1), 1)
        let x = min(max(0, rect.midX - width / 2), 1 - width)
        let y = min(max(0, rect.midY - height / 2), 1 - height)
        session.cropRect = CGRect(x: x, y: y, width: width, height: height)
    }

    private var cropAccessibilityValue: String {
        let rect = session.cropRect
        let width = Int((rect.width * 100).rounded())
        let height = Int((rect.height * 100).rounded())
        return String(localized: "Crop \(width) percent by \(height) percent")
    }

    private func cropFrame(frame: CGRect) -> CGRect {
        canvasRect(session.cropRect, in: frame)
    }

    private func canvasRect(_ normalized: CGRect, in frame: CGRect) -> CGRect {
        CGRect(
            x: frame.minX + normalized.minX * frame.width,
            y: frame.minY + normalized.minY * frame.height,
            width: normalized.width * frame.width,
            height: normalized.height * frame.height
        )
    }

    // MARK: - Control layer

    private var controlLayer: some View {
        VStack(spacing: DS.Space.sm) {
            if isSaving {
                HStack(spacing: DS.Space.sm) {
                    ProgressView()
                    Text(saveStage ?? String(localized: "Saving"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: DS.minTapTarget)
                .accessibilityElement(children: .combine)
            } else {
                Text(hintText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("adjust.hint")

                contextRow
                    .transition(.opacity)
            }

            toolStrip
                .disabled(isSaving)
        }
        .padding(.horizontal, DS.Space.lg)
        .padding(.top, DS.Space.sm)
        .padding(.bottom, DS.Space.sm)
        .animation(reduceMotion ? nil : DS.Motion.quick, value: tool)
    }

    private var hintText: String {
        switch tool {
        case .select:
            switch session.analysis {
            case .idle:
                return String(localized: "Tap the photo to find its subjects. Apple Vision runs on this iPhone.")
            case .finding:
                return String(localized: "Finding subjects…")
            case .failed:
                return String(localized: "Couldn't find subjects. The manual tools still work.")
            case .noSubjects:
                return String(localized: "No subjects found. Use Rectangle or Lasso to mark what to keep.")
            case .found:
                if session.ladderSource == .visionKitSubject {
                    return String(localized: "One subject found. Tap it to keep or remove it.")
                }
                let kept = session.keptCount
                let total = session.instanceIDs.count
                return String(localized: "Tap a subject to keep or remove it. \(kept) of \(total) kept.")
            }
        case .rectangle:
            return mode == .keep
                ? String(localized: "Drag to mark the area to keep. Everything outside is removed.")
                : String(localized: "Drag to mark an area to remove.")
        case .lasso:
            return mode == .keep
                ? String(localized: "Draw around the area to keep. Everything outside is removed.")
                : String(localized: "Draw around an area to remove.")
        case .brush:
            return String(localized: "Paint to bring removed areas back. Use Select to move the photo.")
        case .erase:
            return String(localized: "Paint to remove areas. Use Select to move the photo.")
        case .crop:
            return String(localized: "Drag the corners to frame the sticker.")
        case .full:
            return ""
        }
    }

    @ViewBuilder
    private var contextRow: some View {
        switch tool {
        case .rectangle, .lasso:
            Picker("Mode", selection: $mode) {
                Text("Keep").tag(KeepRemove.keep)
                Text("Remove").tag(KeepRemove.remove)
            }
            .pickerStyle(.segmented)
            .controlSize(.large)
            .frame(minHeight: DS.minTapTarget)
            .accessibilityIdentifier("adjust.modePicker")

        case .brush, .erase:
            HStack(spacing: DS.Space.md) {
                Image(systemName: "circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Slider(value: $brushRadius, in: 0.02...0.25)
                    .frame(minHeight: DS.minTapTarget)
                    .accessibilityLabel(Text("Brush size"))
                    .accessibilityValue(Text("\(Int((brushRadius * 400).rounded())) percent"))
                    .accessibilityIdentifier("adjust.brushSize")
                Image(systemName: "circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }

        case .crop:
            HStack(spacing: DS.Space.md) {
                Menu {
                    Button("Free") { applyRatio(nil) }
                    Button("1:1") { applyRatio(1) }
                    Button("4:3") { applyRatio(4.0 / 3.0) }
                    Button("3:4") { applyRatio(3.0 / 4.0) }
                    Button("16:9") { applyRatio(16.0 / 9.0) }
                } label: {
                    Label("Ratio", systemImage: "aspectratio")
                        .frame(minHeight: DS.minTapTarget)
                }
                .accessibilityIdentifier("adjust.cropRatio")

                Spacer(minLength: 0)

                Button("Reset Crop") { session.resetCrop() }
                    .frame(minHeight: DS.minTapTarget)
                    .disabled(!session.hasCrop)
                    .accessibilityIdentifier("adjust.cropReset")
            }

        case .select, .full:
            EmptyView()
        }
    }

    // MARK: - Tool strip (the one custom glass control)

    @ViewBuilder
    private var toolStrip: some View {
        if typeSize >= .accessibility1 {
            toolsMenu
        } else {
            GlassEffectContainer {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: DS.Space.xs) {
                            ForEach(AdjustTool.allCases) { item in
                                toolButton(item)
                            }
                        }
                        .padding(DS.Space.xs)
                    }
                    .onChange(of: tool) { _, newTool in
                        withAnimation(reduceMotion ? nil : DS.Motion.quick) {
                            proxy.scrollTo(newTool, anchor: .center)
                        }
                    }
                }
                .modifier(StripChrome(solid: reduceTransparency))
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("adjust.toolStrip")
        }
    }

    private func toolButton(_ item: AdjustTool) -> some View {
        let selected = tool == item && item != .full
        return Button {
            choose(item)
        } label: {
            VStack(spacing: 2) {
                Image(systemName: item.symbol)
                    .symbolVariant(selected ? .fill : .none)
                    .font(.title3)
                    .frame(height: 24)
                Text(item.title)
                    .font(.caption)
                    .lineLimit(1)
            }
            .frame(minWidth: 60, minHeight: 56)
            .padding(.horizontal, 4)
            .foregroundStyle(selected ? DS.ColorRole.accent : Color.primary)
            .background {
                if selected {
                    Capsule().fill(DS.ColorRole.accent.opacity(0.16))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(item.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(item.identifier)
        .id(item)
    }

    /// Large text sizes: the strip becomes one menu listing every tool.
    private var toolsMenu: some View {
        Menu {
            ForEach(AdjustTool.allCases) { item in
                Button {
                    choose(item)
                } label: {
                    Label(
                        item.title,
                        systemImage: tool == item && item != .full ? "checkmark" : item.symbol
                    )
                }
            }
        } label: {
            Label(tool.title, systemImage: tool.symbol)
                .frame(maxWidth: .infinity, minHeight: 56)
        }
        .buttonStyle(.glass)
        .accessibilityLabel(Text("Tools"))
        .accessibilityValue(Text(tool.title))
        .accessibilityIdentifier("adjust.toolStrip")
    }

    private func choose(_ item: AdjustTool) {
        cancelActiveDrag()
        selectionPulse += 1
        switch item {
        case .full:
            if session.hasEdits {
                showFullConfirm = true
            } else if session.usingAnalysis {
                session.keepWholeImage()
            }
        case .select:
            tool = .select
            if session.analysis == .idle { session.analyze() }
        default:
            tool = item
        }
    }

    private func restoreWholeImage() {
        session.keepWholeImage()
        session.resetCrop()
    }

    // MARK: - Loading

    private func start() async {
        guard !didStart else { return }
        didStart = true
        let source = self.source
        let loaded = await Task.detached(priority: .userInitiated) {
            StickerSourceStore.image(for: source)
        }.value
        guard let loaded else {
            session.loadFailed = true
            return
        }
        await session.prepare(
            image: loaded,
            preAnalyzed: preAnalyzed,
            analyzeNow: initialBackground == .aiCut && preAnalyzed == nil
        )
    }

    private func retryLoad() {
        didStart = false
        session.loadFailed = false
        Task { await start() }
    }

    // MARK: - Finish

    private func cancel() {
        if session.hasEdits {
            showDiscard = true
        } else {
            dismiss()
        }
    }

    /// Renders the model at 512, encodes the sticker and hands it back. The
    /// source file is already in storage; the sticker keeps pointing at it.
    private func apply() {
        guard !isSaving else { return }
        isSaving = true
        saveStage = String(localized: "Preparing")
        let source = self.source

        Task {
            guard let image = await session.renderFinal() else {
                isSaving = false
                saveStage = nil
                errorMessage = String(localized: "Couldn't render the edited image.")
                return
            }
            do {
                saveStage = String(localized: "Optimizing WebP")
                let sticker = try await Task.detached(priority: .userInitiated) {
                    try StickerFactory.encodeStatic(image, source: source)
                }.value
                report?.note = session.summaryNote()
                isSaving = false
                saveStage = nil
                successPulse += 1
                onDone(sticker)
                dismiss()
            } catch {
                isSaving = false
                saveStage = nil
                errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    // MARK: - Types

    private enum KeepRemove: Hashable {
        case keep
        case remove
    }

    private enum CropHandle: Equatable {
        case new
        case move
        case topLeft
        case topRight
        case bottomLeft
        case bottomRight
    }
}

/// The strip's background: Liquid Glass, or a solid fill when Reduce
/// Transparency is on. One glass layer, never stacked.
private struct StripChrome: ViewModifier {
    let solid: Bool

    func body(content: Content) -> some View {
        if solid {
            content.background(Color(uiColor: .secondarySystemBackground), in: Capsule())
        } else {
            content.glassEffect(.regular.interactive(), in: Capsule())
        }
    }
}

// MARK: - Previews

private func previewEditorSource() -> StickerSource {
    .image(fileName: "preview.jpg")
}

#Preview("Light") {
    StickerEditorView(source: previewEditorSource()) { _ in }
}

#Preview("Dark, largest type") {
    StickerEditorView(source: previewEditorSource()) { _ in }
        .preferredColorScheme(.dark)
        .dynamicTypeSize(.accessibility5)
}
