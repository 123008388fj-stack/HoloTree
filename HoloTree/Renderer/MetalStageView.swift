import Foundation
import Metal
import QuartzCore
import SwiftUI
import UIKit
import simd

@MainActor
final class MetalStageView: UIView {
    override class var layerClass: AnyClass {
        CAMetalLayer.self
    }

    var metalLayer: CAMetalLayer {
        layer as! CAMetalLayer
    }

    var onRenderFrame: ((CAMetalDrawable, CFTimeInterval, CFTimeInterval) -> Void)?
    var onReservedRegionsChanged: ((ReservedRegionsSnapshot) -> Void)?
    var onFloorDrag: ((SIMD2<Float>, SIMD2<Float>, DragPhase) -> Void)?
    var onFloorPinch: ((Float) -> Void)?
    var onFloorDoubleTap: (() -> Void)?
    var onFloorSingleTap: (() -> Void)?

    var splitFraction: Float = 0.5

    var manualFoldOverride: Bool = false {
        didSet {
            guard manualFoldOverride != oldValue else { return }
            if !manualFoldOverride {
                lastSnapshot = nil
                refreshReservedRegions()
            }
        }
    }

    var preferredMaxFPS: Int = 120 {
        didSet {
            guard preferredMaxFPS != oldValue else { return }
            updateFrameRateRange()
        }
    }

    var isPaused: Bool = false {
        didSet {
            displayLink?.isPaused = isPaused
        }
    }

    var isCameraActive: Bool = false {
        didSet {
            guard isCameraActive != oldValue else { return }
            refreshReservedRegions()
            if isCameraActive {
                cameraOcclusionRecheckTask?.cancel()
                cameraOcclusionRecheckTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    guard !Task.isCancelled else { return }
                    self?.refreshReservedRegions()
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard !Task.isCancelled else { return }
                    self?.refreshReservedRegions()
                }
            } else {
                cameraOcclusionRecheckTask?.cancel()
                cameraOcclusionRecheckTask = nil
            }
        }
    }

    private var displayLink: CAMetalDisplayLink?
    private var lastSnapshot: ReservedRegionsSnapshot?
    private var lastFloorDragPoint: SIMD2<Float>?
    private var cameraOcclusionRecheckTask: Task<Void, Never>?

    private var baselineOcclusionIDs: Set<AnyHashable> = []
    private var hasCapturedBaselineOcclusions: Bool = false

    private lazy var floorPanGesture: UIPanGestureRecognizer = {
        let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handleFloorPan(_:)))
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = self
        return recognizer
    }()

    private lazy var floorPinchGesture: UIPinchGestureRecognizer = {
        let recognizer = UIPinchGestureRecognizer(target: self, action: #selector(handleFloorPinch(_:)))
        recognizer.delegate = self
        return recognizer
    }()

    private lazy var floorDoubleTapGesture: UITapGestureRecognizer = {
        let recognizer = UITapGestureRecognizer(target: self, action: #selector(handleFloorDoubleTap(_:)))
        recognizer.numberOfTapsRequired = 2
        recognizer.delegate = self
        return recognizer
    }()

    private lazy var floorSingleTapGesture: UITapGestureRecognizer = {
        let recognizer = UITapGestureRecognizer(target: self, action: #selector(handleFloorSingleTap(_:)))
        recognizer.numberOfTapsRequired = 1
        recognizer.delegate = self
        return recognizer
    }()

    init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        super.init(frame: .zero)
        configureMetalLayer(device: device)
        configureGestures()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureMetalLayer(device: MTLDevice?) {
        backgroundColor = .black
        isOpaque = true
        isMultipleTouchEnabled = true

        let targetLayer = metalLayer
        targetLayer.device = device ?? MTLCreateSystemDefaultDevice()
        targetLayer.pixelFormat = .bgra8Unorm_srgb
        targetLayer.framebufferOnly = true
        targetLayer.maximumDrawableCount = 3
        targetLayer.isOpaque = true
        targetLayer.backgroundColor = UIColor.black.cgColor
        targetLayer.presentsWithTransaction = false
    }

    private func configureGestures() {
        floorSingleTapGesture.require(toFail: floorDoubleTapGesture)
        addGestureRecognizer(floorPanGesture)
        addGestureRecognizer(floorPinchGesture)
        addGestureRecognizer(floorDoubleTapGesture)
        addGestureRecognizer(floorSingleTapGesture)
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            stopDisplayLink()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            updateDrawableSize()
            startDisplayLinkIfNeeded()
            refreshReservedRegions()
        } else {
            stopDisplayLink()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateDrawableSize()
        refreshReservedRegions()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        refreshReservedRegions()
    }

    func startDisplayLinkIfNeeded() {
        guard displayLink == nil, window != nil, metalLayer.device != nil else { return }
        let link = CAMetalDisplayLink(metalLayer: metalLayer)
        link.delegate = self
        link.preferredFrameLatency = 1
        let maxFPS = Float(max(60, min(preferredMaxFPS, 120)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: maxFPS, preferred: maxFPS)
        link.isPaused = isPaused
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stopDisplayLink() {
        cameraOcclusionRecheckTask?.cancel()
        cameraOcclusionRecheckTask = nil
        displayLink?.invalidate()
        displayLink = nil
    }

    private func updateFrameRateRange() {
        let maxFPS = Float(max(60, min(preferredMaxFPS, 120)))
        displayLink?.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: maxFPS, preferred: maxFPS)
    }

    private func updateDrawableSize() {
        let rawScale = window?.windowScene?.screen.nativeScale ?? traitCollection.displayScale
        let scale: CGFloat = (rawScale.isFinite && rawScale > 0) ? max(rawScale, 1.0) : 1.0
        metalLayer.contentsScale = scale

        let safeWidth: CGFloat = (bounds.width.isFinite && bounds.width > 0) ? bounds.width : 0.0
        let safeHeight: CGFloat = (bounds.height.isFinite && bounds.height > 0) ? bounds.height : 0.0
        let widthPx = max(1, min(16_384, Int((safeWidth * scale).rounded())))
        let heightPx = max(1, min(16_384, Int((safeHeight * scale).rounded())))
        let targetSize = CGSize(width: widthPx, height: heightPx)
        if metalLayer.drawableSize != targetSize {
            metalLayer.drawableSize = targetSize
        }
    }

    private func handleDisplayLinkUpdate(_ update: MainThreadDisplayLinkUpdate) {
        guard !isPaused, bounds.width > 1, bounds.height > 1 else { return }
        onRenderFrame?(update.drawable, update.targetTimestamp, update.targetPresentationTimestamp)
    }

    func refreshReservedRegions() {
        guard window != nil,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 1, bounds.height > 1
        else {
            return
        }

        var snapshot = ReservedRegionsSnapshot()
        snapshot.viewBounds = bounds

        if #available(iOS 27.1, *) {
            let divisionRegions = reservedRegions(kind: .division, options: .includeInactive)
            if let primaryDivision = divisionRegions.max(by: { $0.frame.width < $1.frame.width }) {
                let insetDiv = safeInset(rect: primaryDivision.frame, by: primaryDivision.margins)
                snapshot.divisionInsetRect = insetDiv
                if !manualFoldOverride, bounds.height > 1 {
                    let fraction = Float(insetDiv.midY / bounds.height)
                    if fraction.isFinite && fraction > 0.15 && fraction < 0.85 {
                        splitFraction = fraction
                    }
                }
            }

            let activeOcclusions = reservedRegions(kind: .occlusion, options: [])
            let insetOcclusions: [(id: UIView.ReservedRegion.ID, rect: CGRect)] = activeOcclusions.map { region in
                (region.id, safeInset(rect: region.frame, by: region.margins))
            }
            snapshot.allOcclusionInsetRects = insetOcclusions.map(\.rect)

            if !isCameraActive {
                baselineOcclusionIDs = Set(insetOcclusions.map { AnyHashable($0.id) })
                hasCapturedBaselineOcclusions = true
                snapshot.cameraOcclusionInsetRect = nil
            } else {
                if hasCapturedBaselineOcclusions {
                    let newOcclusions = insetOcclusions.filter { !baselineOcclusionIDs.contains(AnyHashable($0.id)) }
                    if let cameraPatch = newOcclusions.first {
                        snapshot.cameraOcclusionInsetRect = cameraPatch.rect
                    }
                }
                if snapshot.cameraOcclusionInsetRect == nil && !insetOcclusions.isEmpty {
                    let nonPill = insetOcclusions.first { item in
                        let rect = item.rect
                        let aspect = rect.height > 0.5 ? (rect.width / rect.height) : 1.0
                        let isCenteredPill = aspect > 2.1 && abs(rect.midX - bounds.midX) < 18.0 && rect.minY < 32.0
                        return !isCenteredPill
                    }
                    snapshot.cameraOcclusionInsetRect = nonPill?.rect ?? insetOcclusions.first?.rect
                }
            }
        }

        if snapshot != lastSnapshot {
            lastSnapshot = snapshot
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onReservedRegionsChanged?(snapshot)
            }
        }
    }

    private func safeInset(rect: CGRect, by margins: UIEdgeInsets) -> CGRect {
        let inset = rect.inset(by: margins)
        if !inset.isNull {
            return inset
        }
        let left = rect.minX + margins.left
        let right = rect.maxX - margins.right
        let top = rect.minY + margins.top
        let bottom = rect.maxY - margins.bottom
        let originX = min(left, right)
        let originY = min(top, bottom)
        let width = max(0, right - left)
        let height = max(0, bottom - top)
        return CGRect(x: originX, y: originY, width: width, height: height)
    }

    private var currentSplitY: CGFloat {
        bounds.height * CGFloat(min(max(splitFraction, 0.15), 0.85))
    }

    private func isPointInFloorHalf(_ point: CGPoint) -> Bool {
        bounds.height > 1 && point.y > currentSplitY
    }

    private func areTouchesInFloorHalf(_ recognizer: UIGestureRecognizer) -> Bool {
        let touchCount = recognizer.numberOfTouches
        guard touchCount > 0 else {
            return isPointInFloorHalf(recognizer.location(in: self))
        }
        for index in 0..<touchCount {
            if !isPointInFloorHalf(recognizer.location(ofTouch: index, in: self)) {
                return false
            }
        }
        return true
    }

    private func normalizedFloorPoint(for point: CGPoint) -> SIMD2<Float> {
        let splitY = currentSplitY
        let floorHeight = max(bounds.height - splitY, 1.0)
        let width = max(bounds.width, 1.0)
        let normX = Float(min(max(point.x / width, 0.0), 1.0))
        let normY = Float(min(max((point.y - splitY) / floorHeight, 0.0), 1.0))
        return SIMD2<Float>(normX, normY)
    }

    @objc private func handleFloorPan(_ recognizer: UIPanGestureRecognizer) {
        let location = recognizer.location(in: self)
        let normPoint = normalizedFloorPoint(for: location)

        switch recognizer.state {
        case .began:
            lastFloorDragPoint = normPoint
            onFloorDrag?(normPoint, .zero, .began)
        case .changed:
            let prev = lastFloorDragPoint ?? normPoint
            let delta = normPoint - prev
            lastFloorDragPoint = normPoint
            onFloorDrag?(normPoint, delta, .changed)
        case .ended, .cancelled, .failed:
            let prev = lastFloorDragPoint ?? normPoint
            let delta = normPoint - prev
            lastFloorDragPoint = nil
            onFloorDrag?(normPoint, delta, .ended)
        default:
            break
        }
    }

    @objc private func handleFloorPinch(_ recognizer: UIPinchGestureRecognizer) {
        guard recognizer.state == .changed else { return }
        let scale = Float(recognizer.scale)
        recognizer.scale = 1.0
        if scale.isFinite && scale > 0.01 {
            onFloorPinch?(scale)
        }
    }

    @objc private func handleFloorDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let point = recognizer.location(in: self)
        if isPointInFloorHalf(point) {
            onFloorDoubleTap?()
        }
    }

    @objc private func handleFloorSingleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let point = recognizer.location(in: self)
        if isPointInFloorHalf(point) {
            onFloorSingleTap?()
        }
    }
}

private struct MainThreadDisplayLinkUpdate: @unchecked Sendable {
    let drawable: CAMetalDrawable
    let targetTimestamp: CFTimeInterval
    let targetPresentationTimestamp: CFTimeInterval
}

extension MetalStageView: CAMetalDisplayLinkDelegate {
    nonisolated func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        let payload = MainThreadDisplayLinkUpdate(
            drawable: update.drawable,
            targetTimestamp: update.targetTimestamp,
            targetPresentationTimestamp: update.targetPresentationTimestamp
        )
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.handleDisplayLinkUpdate(payload)
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.handleDisplayLinkUpdate(payload)
            }
        }
    }
}

extension MetalStageView: UIGestureRecognizerDelegate {
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        areTouchesInFloorHalf(gestureRecognizer)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if (gestureRecognizer === floorPanGesture && otherGestureRecognizer === floorPinchGesture) ||
            (gestureRecognizer === floorPinchGesture && otherGestureRecognizer === floorPanGesture) {
            return true
        }
        return false
    }
}

struct MetalStageRepresentable: UIViewRepresentable {
    let device: MTLDevice?
    let preferredMaxFPS: Int
    let isPaused: Bool
    let isCameraActive: Bool
    let splitFraction: Float
    let manualFoldOverride: Bool
    let onRenderFrame: (CAMetalDrawable, CFTimeInterval, CFTimeInterval) -> Void
    let onReservedRegionsChanged: (ReservedRegionsSnapshot) -> Void
    let onFloorDrag: (SIMD2<Float>, SIMD2<Float>, DragPhase) -> Void
    let onFloorPinch: (Float) -> Void
    let onFloorDoubleTap: () -> Void
    let onFloorSingleTap: () -> Void

    init(
        device: MTLDevice? = MTLCreateSystemDefaultDevice(),
        preferredMaxFPS: Int = 120,
        isPaused: Bool = false,
        isCameraActive: Bool = false,
        splitFraction: Float = 0.5,
        manualFoldOverride: Bool = false,
        onRenderFrame: @escaping (CAMetalDrawable, CFTimeInterval, CFTimeInterval) -> Void,
        onReservedRegionsChanged: @escaping (ReservedRegionsSnapshot) -> Void,
        onFloorDrag: @escaping (SIMD2<Float>, SIMD2<Float>, DragPhase) -> Void,
        onFloorPinch: @escaping (Float) -> Void = { _ in },
        onFloorDoubleTap: @escaping () -> Void = {},
        onFloorSingleTap: @escaping () -> Void = {}
    ) {
        self.device = device
        self.preferredMaxFPS = preferredMaxFPS
        self.isPaused = isPaused
        self.isCameraActive = isCameraActive
        self.splitFraction = splitFraction
        self.manualFoldOverride = manualFoldOverride
        self.onRenderFrame = onRenderFrame
        self.onReservedRegionsChanged = onReservedRegionsChanged
        self.onFloorDrag = onFloorDrag
        self.onFloorPinch = onFloorPinch
        self.onFloorDoubleTap = onFloorDoubleTap
        self.onFloorSingleTap = onFloorSingleTap
    }

    func makeUIView(context: Context) -> MetalStageView {
        let view = MetalStageView(device: device)
        applyConfiguration(to: view)
        return view
    }

    func updateUIView(_ uiView: MetalStageView, context: Context) {
        applyConfiguration(to: uiView)
    }

    static func dismantleUIView(_ uiView: MetalStageView, coordinator: ()) {
        uiView.stopDisplayLink()
    }

    private func applyConfiguration(to view: MetalStageView) {
        view.preferredMaxFPS = preferredMaxFPS
        view.isPaused = isPaused
        view.isCameraActive = isCameraActive
        view.splitFraction = splitFraction
        view.manualFoldOverride = manualFoldOverride
        view.onRenderFrame = onRenderFrame
        view.onReservedRegionsChanged = onReservedRegionsChanged
        view.onFloorDrag = onFloorDrag
        view.onFloorPinch = onFloorPinch
        view.onFloorDoubleTap = onFloorDoubleTap
        view.onFloorSingleTap = onFloorSingleTap
    }
}
