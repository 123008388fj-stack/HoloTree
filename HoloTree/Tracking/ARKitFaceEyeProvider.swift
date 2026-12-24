import Combine
import CoreFoundation
import CoreGraphics
import Foundation
import os
import QuartzCore
import simd

#if canImport(ARKit) && canImport(AVFoundation) && canImport(UIKit) && canImport(Vision) && !targetEnvironment(simulator)
import ARKit
import AVFoundation
import CoreMedia
import ImageIO
import UIKit
import Vision
#endif

// MARK: - Pure-Swift Vision 3D Eye Triangulator (Device + Simulator + Unit Tests)

/// Converts 2D oriented normalized Vision eye landmarks (`[0, 1] × [0, 1]`, bottom-left origin)
/// into 3D panel-aligned camera meters (`+X` viewer/screen right, `+Y` screen up, `+Z` out toward viewer)
/// using camera intrinsics (or horizontal FOV fallback) and an assumed human inter-pupillary distance.
enum VisionEyeTriangulator {
    static let defaultAssumedIPDMeters: Float = 0.063
    static let defaultHorizontalFOVDegrees: Float = 72.0
    static let minDepthMeters: Float = 0.16
    static let maxDepthMeters: Float = 1.15

    static func triangulateEyeInPanelCameraSpace(
        leftEyeOrientedNorm: SIMD2<Float>,
        rightEyeOrientedNorm: SIMD2<Float>,
        eyeSelection: EyeSelection,
        imageSize: CGSize,
        intrinsics: simd_float3x3?,
        fallbackHorizontalFOVDegrees: Float = defaultHorizontalFOVDegrees,
        assumedIPDMeters: Float = defaultAssumedIPDMeters,
        isMirroredOrientation: Bool
    ) -> SIMD3<Float>? {
        guard leftEyeOrientedNorm.x.isFinite, leftEyeOrientedNorm.y.isFinite,
              rightEyeOrientedNorm.x.isFinite, rightEyeOrientedNorm.y.isFinite,
              imageSize.width.isFinite, imageSize.height.isFinite,
              imageSize.width > 1.0, imageSize.height > 1.0,
              assumedIPDMeters.isFinite, assumedIPDMeters > 0.01
        else {
            return nil
        }

        let width = Float(imageSize.width)
        let height = Float(imageSize.height)

        let deltaPx = SIMD2<Float>(
            (rightEyeOrientedNorm.x - leftEyeOrientedNorm.x) * width,
            (rightEyeOrientedNorm.y - leftEyeOrientedNorm.y) * height
        )
        let ipdPx = simd_length(deltaPx)
        guard ipdPx.isFinite, ipdPx > 1e-3 else {
            return nil
        }

        let fx: Float
        let fy: Float
        if let matrix = intrinsics,
           matrix.columns.0.x.isFinite, matrix.columns.1.y.isFinite,
           abs(matrix.columns.0.x) > 10.0, abs(matrix.columns.1.y) > 10.0
        {
            let k00 = abs(matrix.columns.0.x)
            let k11 = abs(matrix.columns.1.y)
            let k02 = abs(matrix.columns.2.x)
            let k12 = abs(matrix.columns.2.y)
            let imageIsPortrait = height > width * 1.05
            let intrinsicsAreLandscape = k02 > k12 * 1.05
            let imageIsLandscape = width > height * 1.05
            let intrinsicsArePortrait = k12 > k02 * 1.05
            if (imageIsPortrait && intrinsicsAreLandscape) || (imageIsLandscape && intrinsicsArePortrait) {
                fx = k11
                fy = k00
            } else {
                fx = k00
                fy = k11
            }
        } else {
            let safeFovDeg = min(max(fallbackHorizontalFOVDegrees.isFinite ? fallbackHorizontalFOVDegrees : defaultHorizontalFOVDegrees, 20.0), 140.0)
            let halfFovRad = safeFovDeg * (.pi / 360.0)
            let focalLength = (width * 0.5) / max(tan(halfFovRad), 1e-3)
            fx = focalLength
            fy = focalLength
        }

        let selectedNorm: SIMD2<Float>
        switch eyeSelection {
        case .left:
            selectedNorm = leftEyeOrientedNorm
        case .right:
            selectedNorm = rightEyeOrientedNorm
        case .both:
            selectedNorm = 0.5 * (leftEyeOrientedNorm + rightEyeOrientedNorm)
        }

        let safeIpdPx = max(ipdPx, 4.0)
        let rawZ = (fx * assumedIPDMeters) / safeIpdPx
        let depthZ = min(max(rawZ, minDepthMeters), maxDepthMeters)

        let dxPx = (selectedNorm.x - 0.5) * width
        let dyPx = (selectedNorm.y - 0.5) * height
        let xSign: Float = isMirroredOrientation ? 1.0 : -1.0

        let posX = xSign * (dxPx / fx) * depthZ
        let posY = (dyPx / fy) * depthZ
        let result = SIMD3<Float>(posX, posY, depthZ)
        guard result.x.isFinite, result.y.isFinite, result.z.isFinite else {
            return nil
        }
        return result
    }
}

// MARK: - 3-Tier Face & Eye Tracking Provider (ARKit Face -> ARKit+Vision -> Inner UDC AVCapture+Vision)

/// Adaptive 3-tier face/eye tracking provider engineered for iPhone Duo (dual front cameras) and standard TrueDepth iPhones:
/// - **Tier 1 (`ARKit Face`)**: `ARFaceTrackingConfiguration` selecting `.builtInInnerUltraWideCamera` when unfolded
///   (or `.builtInOuterUltraWideCamera` when folded closed; default format on single-front-camera iPhones).
/// - **Tier 2 (`ARKit + Vision`)**: Throttled auto-probing `VNDetectFaceLandmarksRequest` on `ARFrame.capturedImage`
///   whenever ARKit delivers frames with 0 tracked `ARFaceAnchor`s.
/// - **Tier 3 (`Inner Cam + Vision`)**: `AVCaptureSession` directly on `.builtInInnerUltraWideCamera` (with safe
///   Center Stage save/restore) + auto-probing `VNDetectFaceLandmarksRequest` whenever ARKit is unsupported,
///   lacks the inner UDC while unfolded, fails, or stalls with 0 frames.
@MainActor
final class ARKitFaceEyeProvider: NSObject, ObservableObject, EyeTrackingProvider {
    let name: String = "ARKit Face"
    private(set) var isActive: Bool = false
    private(set) var latestSample: EyeSample?
    @Published var cameraAccessDenied: Bool = false
    private(set) var isAwaitingCameraPermission: Bool = false
    private(set) var liveDiagnostics = LiveTrackingDiagnostics()
    var onCameraActiveChanged: ((Bool) -> Void)?

    private var geometry: FoldedStageGeometry = FoldedStageGeometry()
    private var calibration: CalibrationSettings = CalibrationSettings()

    /// Converts an eye point in orientation-aligned ARKit camera-view space
    /// (`+X` camera-right / screen-left, `+Y` screen-up, `-Z` out toward user)
    /// into panel-aligned camera space (`+X` screen-right, `+Y` screen-up, `+Z` toward user),
    /// applies radial ray scaling (`*= radialDepthScale`), and transforms into stage space.
    nonisolated static func transformCameraViewEyeToStage(
        eyeInCameraViewSpace: SIMD3<Float>,
        geometry: FoldedStageGeometry,
        calibration: CalibrationSettings
    ) -> (panelCameraSpace: SIMD3<Float>, stageSpace: SIMD3<Float>) {
        let panelAligned = SIMD3<Float>(
            -eyeInCameraViewSpace.x,
            eyeInCameraViewSpace.y,
            -eyeInCameraViewSpace.z
        )
        return transformPanelCameraEyeToStage(
            eyeInPanelCameraSpace: panelAligned,
            geometry: geometry,
            calibration: calibration
        )
    }

    /// Applies optional horizontal flip (`flipHorizontalTracking`) and radial ray scaling (`*= radialDepthScale`)
    /// to a panel-aligned camera point (`+X` screen-right, `+Y` screen-up, `+Z` out toward viewer)
    /// and transforms into stage space.
    nonisolated static func transformPanelCameraEyeToStage(
        eyeInPanelCameraSpace: SIMD3<Float>,
        geometry: FoldedStageGeometry,
        calibration: CalibrationSettings
    ) -> (panelCameraSpace: SIMD3<Float>, stageSpace: SIMD3<Float>) {
        var oriented = eyeInPanelCameraSpace
        if calibration.flipHorizontalTracking {
            oriented.x = -oriented.x
        }
        let radialScale = max(calibration.radialDepthScale, 0.1)
        let scaledPanelCam = oriented * radialScale

        let cameraToStage = geometry.cameraToStageTransform(calibration: calibration)
        let stage4 = cameraToStage * SIMD4<Float>(scaledPanelCam, 1.0)
        let stagePos = SIMD3<Float>(stage4.x, stage4.y, stage4.z)
        return (scaledPanelCam, stagePos)
    }

    /// Projects a raw ARKit camera-space eye point (`inv(camera.transform) * faceAnchor.transform * eyeLocal`)
    /// directly into the upright panel-camera basis (`+X` screen-right, `+Y` screen-up, `+Z` out toward viewer)
    /// using gravity (`worldAlignment = .gravity`, world `+Y` = column 1 of `invCameraTransform`) and
    /// optional anatomical left-to-right eye vector (`rawRightEye - rawLeftEye`) to guarantee exact `+X` parity
    /// across mirrored/unmirrored front cameras and any sensor mounting rotation (`0°/90°/180°/270°`).
    nonisolated static func transformRawARKitCameraEyeToPanel(
        rawCamEye: SIMD3<Float>,
        invCameraTransform: simd_float4x4,
        fallbackUpInCam: SIMD3<Float> = SIMD3<Float>(0.0, -1.0, 0.0),
        faceLeftToRightInCam: SIMD3<Float>? = nil
    ) -> (panelCam: SIMD3<Float>, resolvedUpInCam: SIMD3<Float>, rightInCam: SIMD3<Float>) {
        let fwdInCam = SIMD3<Float>(0.0, 0.0, -1.0)
        let upInCam = SIMD3<Float>(
            invCameraTransform.columns.1.x,
            invCameraTransform.columns.1.y,
            invCameraTransform.columns.1.z
        )
        let upProj = upInCam - simd_dot(upInCam, fwdInCam) * fwdInCam
        let upProjLen = simd_length(upProj)

        let fallbackProj = fallbackUpInCam - simd_dot(fallbackUpInCam, fwdInCam) * fwdInCam
        let fallbackLen = simd_length(fallbackProj)
        let safeFallbackUp = (fallbackLen > 1e-4 && fallbackProj.x.isFinite && fallbackProj.y.isFinite && fallbackProj.z.isFinite)
            ? (fallbackProj / fallbackLen)
            : SIMD3<Float>(0.0, -1.0, 0.0)

        let upPanelInCam: SIMD3<Float>
        if upProjLen > 0.15 && upProj.x.isFinite && upProj.y.isFinite && upProj.z.isFinite {
            upPanelInCam = upProj / upProjLen
        } else {
            upPanelInCam = safeFallbackUp
        }

        let rightRaw = simd_cross(upPanelInCam, fwdInCam)
        let rightLen = simd_length(rightRaw)
        var rightInCam = rightLen > 1e-4 ? (rightRaw / rightLen) : SIMD3<Float>(1.0, 0.0, 0.0)

        if let leftToRight = faceLeftToRightInCam {
            let dotLR = simd_dot(leftToRight, rightInCam)
            if dotLR.isFinite && dotLR < -1e-4 {
                rightInCam = -rightInCam
            }
        }

        let panelCam = SIMD3<Float>(
            simd_dot(rawCamEye, rightInCam),
            simd_dot(rawCamEye, upPanelInCam),
            simd_dot(rawCamEye, fwdInCam)
        )
        return (panelCam, upPanelInCam, rightInCam)
    }

    /// Computes the orientation-aligned camera view matrix directly from `ARCamera.transform`
    /// (`R_z(viewRotationAngle) * inverse(cameraTransform)`), used as a safe fallback if
    /// `ARCamera.viewMatrix(viewRotationAngle:)` is unavailable on iOS 27.1+.
    nonisolated static func fallbackCameraViewMatrix(
        cameraTransform: simd_float4x4,
        viewRotationAngleDegrees: Float
    ) -> simd_float4x4 {
        let radians = viewRotationAngleDegrees * (.pi / 180.0)
        let cosAngle = cos(radians)
        let sinAngle = sin(radians)
        let rollZ = simd_float4x4(columns: (
            SIMD4<Float>(cosAngle, sinAngle, 0.0, 0.0),
            SIMD4<Float>(-sinAngle, cosAngle, 0.0, 0.0),
            SIMD4<Float>(0.0, 0.0, 1.0, 0.0),
            SIMD4<Float>(0.0, 0.0, 0.0, 1.0)
        ))
        return rollZ * simd_inverse(cameraTransform)
    }

    /// Normalizes a sensor timestamp onto `CACurrentMediaTime()` so any clock-domain offset
    /// (e.g. `mach_continuous_time` vs `mach_absolute_time` after sleep) never triggers false staleness rejection.
    nonisolated static func normalizeTimestampToMediaClock(
        rawTimestamp: CFTimeInterval,
        mediaNow: CFTimeInterval
    ) -> (normalizedTimestamp: CFTimeInterval, rawClockDeltaMs: Double) {
        guard mediaNow.isFinite else {
            return (rawTimestamp.isFinite ? rawTimestamp : 0.0, 0.0)
        }
        guard rawTimestamp.isFinite else {
            return (mediaNow, 0.0)
        }
        let rawDelta = mediaNow - rawTimestamp
        let normalized = abs(rawDelta) > 0.20 ? mediaNow : rawTimestamp
        return (normalized, rawDelta * 1000.0)
    }

    /// Test hook to populate `latestSample` when verifying lifecycle teardown off-device.
    func setSampleForTesting(_ sample: EyeSample?) {
        latestSample = sample
    }

    nonisolated static func debugLog(_ msg: String) {
        #if DEBUG
        print("[HoloTrack] \(msg)")
        fflush(stdout)
        #endif
    }

    #if canImport(ARKit) && canImport(AVFoundation) && canImport(UIKit) && canImport(Vision) && !targetEnvironment(simulator)
    private enum ActiveBackend: String {
        case none = "Idle"
        case arkitFace = "ARKit Face"
        case arkitVision = "ARKit + Vision"
        case captureVision = "Inner Cam + Vision"
    }

    static var isSupported: Bool {
        ARFaceTrackingConfiguration.isSupported
    }

    static var isLiveTrackingCapable: Bool {
        if ARFaceTrackingConfiguration.isSupported {
            return true
        }
        return !discoverFrontCameras().isEmpty
    }

    private var session: ARSession?
    private let delegateQueue = DispatchQueue(
        label: "com.holotree.app.arkit.delegate",
        qos: .userInteractive
    )
    private let delegateSharedState = OSAllocatedUnfairLock<ARKitDelegateSharedState>(
        initialState: ARKitDelegateSharedState()
    )
    private let arkitVisionProbe = AutoProbingVisionRunner()
    private var captureVisionEngine: CaptureVisionEngine?
    private var arkitWatchdogTask: Task<Void, Never>?

    private var activeBackend: ActiveBackend = .none
    private var wantsActive: Bool = false
    private var lastConfiguredForClosedCover: Bool?
    private var primaryFaceID: UUID?
    private var primaryMissingFrameCount: Int = 0
    private let primaryLossHysteresisFrames: Int = 18

    private var rawFrameCount: Int = 0
    private var arFramesWithoutFaceAnchor: Int = 0
    private let tier2ActivationFrameThreshold: Int = 180
    private var activeTier2Generation: UInt64 = 0
    private var recentFrameTimestamps: [CFTimeInterval] = []
    private var estimatedCameraFPS: Double = 0.0

    override init() {
        super.init()
        refreshBaseDiagnostics()
    }

    func updateContext(geometry: FoldedStageGeometry, calibration: CalibrationSettings) {
        let previousClosed = self.geometry.isClosedCoverDisplay
        self.geometry = geometry
        self.calibration = calibration
        refreshViewRotationAngle()

        let eyeSel = calibration.eyeSelection
        delegateSharedState.withLock { state in
            state.eyeSelection = eyeSel
        }
        captureVisionEngine?.updateEyeSelection(eyeSel)

        if geometry.isClosedCoverDisplay != previousClosed,
           wantsActive,
           !isAwaitingCameraPermission,
           lastConfiguredForClosedCover != geometry.isClosedCoverDisplay
        {
            startBestBackend()
        }
    }

    func start() {
        refreshBaseDiagnostics()
        let authStatus = AVCaptureDevice.authorizationStatus(for: .video)
        Self.debugLog(
            "ARKitProvider.start() isSupported=\(ARFaceTrackingConfiguration.isSupported) " +
            "isLiveCapable=\(Self.isLiveTrackingCapable) auth=\(Self.describeAuthStatus(authStatus)) " +
            "isClosedCover=\(geometry.isClosedCoverDisplay) hinge=\(String(format: "%.1f", geometry.hingeAngleDegrees))°"
        )
        guard Self.isLiveTrackingCapable else {
            isActive = false
            isAwaitingCameraPermission = false
            clearTrackingState(error: "No front camera available on this device")
            onCameraActiveChanged?(false)
            return
        }

        wantsActive = true
        refreshViewRotationAngle()

        liveDiagnostics.cameraAuthStatus = Self.describeAuthStatus(authStatus)

        switch authStatus {
        case .authorized:
            cameraAccessDenied = false
            isAwaitingCameraPermission = false
            startBestBackend()
        case .notDetermined:
            guard !isAwaitingCameraPermission else { return }
            isAwaitingCameraPermission = true
            liveDiagnostics.trackingQuality = "Requesting Permission"
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isAwaitingCameraPermission = false
                    self.cameraAccessDenied = !granted
                    self.liveDiagnostics.cameraAuthStatus = Self.describeAuthStatus(
                        AVCaptureDevice.authorizationStatus(for: .video)
                    )
                    if granted && self.wantsActive {
                        self.startBestBackend()
                    } else {
                        self.isActive = false
                        self.clearTrackingState(error: granted ? "" : "Camera access denied")
                        self.onCameraActiveChanged?(false)
                    }
                }
            }
        case .denied, .restricted:
            cameraAccessDenied = true
            isAwaitingCameraPermission = false
            isActive = false
            clearTrackingState(error: "Camera permission denied — enable in Settings")
            onCameraActiveChanged?(false)
        @unknown default:
            cameraAccessDenied = true
            isAwaitingCameraPermission = false
            isActive = false
            clearTrackingState(error: "Unknown camera permission state")
            onCameraActiveChanged?(false)
        }
    }

    func stop() {
        wantsActive = false
        isAwaitingCameraPermission = false
        arkitWatchdogTask?.cancel()
        arkitWatchdogTask = nil

        let wasActive = isActive
        session?.pause()
        captureVisionEngine?.stop()
        activeBackend = .none
        isActive = false
        lastConfiguredForClosedCover = nil

        delegateSharedState.withLock { state in
            state.shouldRunTier2Vision = false
            state.isARKitActive = false
            state.tier2Generation &+= 1
        }
        activeTier2Generation &+= 1

        clearTrackingState(error: "")
        if wasActive {
            onCameraActiveChanged?(false)
        }
    }

    private func refreshBaseDiagnostics() {
        liveDiagnostics.arKitSupported = ARFaceTrackingConfiguration.isSupported
        liveDiagnostics.cameraAuthStatus = Self.describeAuthStatus(
            AVCaptureDevice.authorizationStatus(for: .video)
        )
    }

    private func clearTrackingState(error: String? = nil) {
        latestSample = nil
        primaryFaceID = nil
        primaryMissingFrameCount = 0
        rawFrameCount = 0
        arFramesWithoutFaceAnchor = 0
        recentFrameTimestamps.removeAll(keepingCapacity: true)
        estimatedCameraFPS = 0.0
        arkitVisionProbe.reset()

        liveDiagnostics.isSessionRunning = isActive
        liveDiagnostics.rawFrameCount = 0
        liveDiagnostics.rawFaceCount = 0
        liveDiagnostics.rawCameraEyeMm = .zero
        liveDiagnostics.visionOrientationLabel = ""
        if !isActive {
            liveDiagnostics.trackingBackend = "Manual"
            liveDiagnostics.captureDeviceLabel = "None"
            liveDiagnostics.trackingQuality = "Idle"
        }
        if let error {
            liveDiagnostics.lastError = error
        }
    }

    // MARK: - 3-Tier Backend Selection

    private func startBestBackend() {
        arkitWatchdogTask?.cancel()
        arkitWatchdogTask = nil
        lastConfiguredForClosedCover = geometry.isClosedCoverDisplay
        refreshBaseDiagnostics()

        let wantInner = !geometry.isClosedCoverDisplay
        let discoveredFront = Self.discoverFrontCameras()

        #if DEBUG
        logHardwareInventory(wantInner: wantInner, discoveredFront: discoveredFront)
        #else
        _ = discoveredFront
        #endif

        if ARFaceTrackingConfiguration.isSupported {
            let formats = ARFaceTrackingConfiguration.supportedVideoFormats
            let selectedFormat = Self.selectBestARKitFormat(
                from: formats,
                wantInnerCamera: wantInner
            )

            switch selectedFormat {
            case .useFormat(let format):
                Self.debugLog("Tier selection -> Tier 1 ARKit Face (explicit format: \(Self.describeVideoFormat(format)))")
                startARKitTier1(preferredFormat: format)
                return
            case .useDefaultFormat:
                Self.debugLog("Tier selection -> Tier 1 ARKit Face (default logical front camera format)")
                startARKitTier1(preferredFormat: nil)
                return
            }
        }

        Self.debugLog("Tier selection -> Tier 3 Inner Cam + Vision (ARFaceTrackingConfiguration.isSupported=false)")
        startCaptureVisionTier3(wantInnerCamera: wantInner)
    }

    #if DEBUG
    private func logHardwareInventory(wantInner: Bool, discoveredFront: [AVCaptureDevice]) {
        let arFormats = ARFaceTrackingConfiguration.supportedVideoFormats
        Self.debugLog(
            "Inventory wantInner=\(wantInner) hinge=\(String(format: "%.1f", geometry.hingeAngleDegrees))° " +
            "arSupported=\(ARFaceTrackingConfiguration.isSupported) " +
            "supportedFaces=\(ARFaceTrackingConfiguration.supportedNumberOfTrackedFaces) " +
            "arFormatsCount=\(arFormats.count)"
        )
        for (idx, fmt) in arFormats.enumerated() {
            Self.debugLog(
                "  ARFormat[\(idx)]: type=\(fmt.captureDeviceType.rawValue) " +
                "pos=\(fmt.captureDevicePosition.rawValue) " +
                "\(Int(fmt.imageResolution.width))x\(Int(fmt.imageResolution.height))@\(fmt.framesPerSecond)fps"
            )
        }
        Self.debugLog("  Discovery(.front) count=\(discoveredFront.count)")
        for (idx, dev) in discoveredFront.enumerated() {
            Self.debugLog(
                "    FrontDev[\(idx)]: id=\(dev.uniqueID) name=\"\(dev.localizedName)\" " +
                "type=\(dev.deviceType.rawValue) pos=\(dev.position.rawValue)"
            )
        }
        let allDevices = Self.discoverCameras(position: .unspecified)
        Self.debugLog("  Discovery(.unspecified) count=\(allDevices.count)")
        for (idx, dev) in allDevices.enumerated() {
            Self.debugLog(
                "    AnyDev[\(idx)]: id=\(dev.uniqueID) name=\"\(dev.localizedName)\" " +
                "type=\(dev.deviceType.rawValue) pos=\(dev.position.rawValue)"
            )
        }
    }
    #endif

    private enum ARKitFormatDecision {
        case useFormat(ARConfiguration.VideoFormat)
        case useDefaultFormat
    }

    private static func selectBestARKitFormat(
        from formats: [ARConfiguration.VideoFormat],
        wantInnerCamera: Bool
    ) -> ARKitFormatDecision {
        guard !formats.isEmpty else {
            return .useDefaultFormat
        }

        if #available(iOS 27.1, *) {
            let innerFormats = formats.filter { $0.captureDeviceType == .builtInInnerUltraWideCamera }
            let outerFormats = formats.filter { $0.captureDeviceType == .builtInOuterUltraWideCamera }

            if wantInnerCamera, let bestInner = highestFPSHighestResolution(in: innerFormats) {
                return .useFormat(bestInner)
            } else if !wantInnerCamera, let bestOuter = highestFPSHighestResolution(in: outerFormats) {
                return .useFormat(bestOuter)
            }
        }

        if let firstHighFPS = formats.first(where: { $0.framesPerSecond >= 60 }) {
            return .useFormat(firstHighFPS)
        }
        return .useDefaultFormat
    }

    private static func highestFPSHighestResolution(
        in formats: [ARConfiguration.VideoFormat]
    ) -> ARConfiguration.VideoFormat? {
        formats.max { lhs, rhs in
            if lhs.framesPerSecond != rhs.framesPerSecond {
                return lhs.framesPerSecond < rhs.framesPerSecond
            }
            let lhsPixels = lhs.imageResolution.width * lhs.imageResolution.height
            let rhsPixels = rhs.imageResolution.width * rhs.imageResolution.height
            return lhsPixels < rhsPixels
        }
    }

    private func startARKitTier1(preferredFormat: ARConfiguration.VideoFormat?) {
        captureVisionEngine?.stop()
        clearTrackingState(error: "")

        let activeSession: ARSession
        if let existing = session {
            activeSession = existing
        } else {
            let created = ARSession()
            created.delegate = self
            created.delegateQueue = delegateQueue
            session = created
            activeSession = created
        }

        let configuration = ARFaceTrackingConfiguration()
        configuration.worldAlignment = .gravity
        configuration.isLightEstimationEnabled = false
        let maxFaces = ARFaceTrackingConfiguration.supportedNumberOfTrackedFaces
        if maxFaces >= 1 {
            configuration.maximumNumberOfTrackedFaces = min(2, maxFaces)
        }
        if let preferredFormat {
            configuration.videoFormat = preferredFormat
        }

        let appliedFormat = configuration.videoFormat
        let deviceLabel = Self.describeVideoFormat(appliedFormat)

        activeBackend = .arkitFace
        isActive = true
        let eyeSel = calibration.eyeSelection
        activeTier2Generation &+= 1
        let gen = activeTier2Generation
        delegateSharedState.withLock { state in
            state.shouldRunTier2Vision = false
            state.isARKitActive = true
            state.eyeSelection = eyeSel
            state.tier2Generation = gen
        }

        liveDiagnostics.trackingBackend = ActiveBackend.arkitFace.rawValue
        liveDiagnostics.captureDeviceLabel = deviceLabel
        liveDiagnostics.isSessionRunning = true
        liveDiagnostics.trackingQuality = "Starting ARKit"
        liveDiagnostics.visionOrientationLabel = ""

        Self.debugLog(
            "Starting ARSession (Tier 1) format=\(deviceLabel) rawType=\(appliedFormat.captureDeviceType.rawValue) " +
            "pos=\(appliedFormat.captureDevicePosition.rawValue) maxFaces=\(configuration.maximumNumberOfTrackedFaces)"
        )

        activeSession.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        onCameraActiveChanged?(true)

        let expectedClosedState = geometry.isClosedCoverDisplay
        arkitWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, !Task.isCancelled else { return }
            guard self.wantsActive,
                  self.isActive,
                  self.activeBackend == .arkitFace,
                  self.rawFrameCount == 0
            else {
                return
            }
            Self.debugLog("Watchdog triggered: ARKit delivered 0 frames in 2.0s -> failing over to Tier 3")
            self.liveDiagnostics.lastError = "ARKit stalled (0 frames / 2s) — switching to Vision"
            self.startCaptureVisionTier3(wantInnerCamera: !expectedClosedState)
        }
    }

    private func startCaptureVisionTier3(wantInnerCamera: Bool) {
        arkitWatchdogTask?.cancel()
        arkitWatchdogTask = nil

        session?.pause()
        delegateSharedState.withLock { state in
            state.shouldRunTier2Vision = false
            state.isARKitActive = false
            state.tier2Generation &+= 1
        }
        activeTier2Generation &+= 1

        let preservedError = liveDiagnostics.lastError
        clearTrackingState(error: preservedError)

        let engine: CaptureVisionEngine
        if let existing = captureVisionEngine {
            engine = existing
        } else {
            let created = CaptureVisionEngine()
            captureVisionEngine = created
            engine = created
        }

        engine.updateEyeSelection(calibration.eyeSelection)
        activeBackend = .captureVision
        isActive = true

        liveDiagnostics.trackingBackend = ActiveBackend.captureVision.rawValue
        liveDiagnostics.captureDeviceLabel = wantInnerCamera ? "Inner UDC (Starting)" : "Front Cam (Starting)"
        liveDiagnostics.isSessionRunning = true
        liveDiagnostics.trackingQuality = "Starting Vision"

        onCameraActiveChanged?(true)

        engine.start(
            preferInnerCamera: wantInnerCamera,
            onDeviceConfigured: { [weak self] deviceLabel, errorMessage in
                Task { @MainActor [weak self] in
                    guard let self, self.activeBackend == .captureVision else { return }
                    self.liveDiagnostics.captureDeviceLabel = deviceLabel
                    if let errorMessage, !errorMessage.isEmpty {
                        self.liveDiagnostics.lastError = errorMessage
                        self.liveDiagnostics.trackingQuality = "Unavailable"
                        self.liveDiagnostics.isSessionRunning = false
                        self.isActive = false
                        self.onCameraActiveChanged?(false)
                    } else {
                        self.liveDiagnostics.trackingQuality = "Searching"
                    }
                }
            },
            onFrameResult: { [weak self] result in
                Task { @MainActor [weak self] in
                    self?.processVisionResult(result, backend: .captureVision)
                }
            },
            onSessionInterrupted: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.activeBackend == .captureVision else { return }
                    self.handleCaptureSessionInterrupted()
                }
            },
            onSessionStopped: { [weak self] reason in
                Task { @MainActor [weak self] in
                    guard let self, self.activeBackend == .captureVision else { return }
                    self.handleCaptureSessionStopped(reason: reason)
                }
            }
        )
    }

    // MARK: - Orientation & Camera Discovery

    private func refreshViewRotationAngle() {
        let angle = Self.currentInterfaceViewRotationAngle()
        delegateSharedState.withLock { $0.viewRotationAngle = angle }
    }

    private static func currentInterfaceViewRotationAngle() -> CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let orientation = activeScene?.effectiveGeometry.interfaceOrientation ?? .portrait
        switch orientation {
        case .landscapeRight:
            return 0.0
        case .portrait:
            return 90.0
        case .landscapeLeft:
            return 180.0
        case .portraitUpsideDown:
            return 270.0
        default:
            return 90.0
        }
    }

    nonisolated static func discoverFrontCameras() -> [AVCaptureDevice] {
        discoverCameras(position: .front)
    }

    nonisolated static func discoverCameras(position: AVCaptureDevice.Position) -> [AVCaptureDevice] {
        var deviceTypes: [AVCaptureDevice.DeviceType] = []
        if #available(iOS 27.1, *) {
            deviceTypes.append(.builtInInnerUltraWideCamera)
            deviceTypes.append(.builtInOuterUltraWideCamera)
        }
        deviceTypes.append(contentsOf: [
            .builtInTrueDepthCamera,
            .builtInUltraWideCamera,
            .builtInWideAngleCamera,
        ])
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: deviceTypes,
            mediaType: .video,
            position: position
        )
        return discovery.devices
    }

    nonisolated static func hasInnerUltraWideCamera(in devices: [AVCaptureDevice]) -> Bool {
        if #available(iOS 27.1, *) {
            return devices.contains { $0.deviceType == .builtInInnerUltraWideCamera }
        }
        return false
    }

    nonisolated static func shortDeviceTypeName(_ type: AVCaptureDevice.DeviceType) -> String {
        if #available(iOS 27.1, *) {
            if type == .builtInInnerUltraWideCamera { return "InnerUltraWide" }
            if type == .builtInOuterUltraWideCamera { return "OuterUltraWide" }
        }
        if type == .builtInTrueDepthCamera { return "TrueDepth" }
        if type == .builtInUltraWideCamera { return "UltraWide" }
        if type == .builtInWideAngleCamera { return "Wide" }
        return type.rawValue
    }

    private static func describeVideoFormat(_ format: ARConfiguration.VideoFormat) -> String {
        let typeName = shortDeviceTypeName(format.captureDeviceType)
        let width = Int(format.imageResolution.width)
        let height = Int(format.imageResolution.height)
        return "\(typeName) \(width)x\(height)@\(format.framesPerSecond)"
    }

    private static func describeAuthStatus(_ status: AVAuthorizationStatus) -> String {
        switch status {
        case .authorized:
            return "Authorized"
        case .notDetermined:
            return "Not Determined"
        case .denied:
            return "Denied"
        case .restricted:
            return "Restricted"
        @unknown default:
            return "Unknown"
        }
    }

    // MARK: - MainActor Frame Processing (Tier 1, Tier 2, Tier 3)

    private func processExtractedARKitFrame(_ frame: ExtractedFaceFrame) {
        guard isActive, activeBackend == .arkitFace || activeBackend == .arkitVision else { return }

        rawFrameCount += 1
        let now = CACurrentMediaTime()
        let (normalizedTs, rawClockDeltaMs) = Self.normalizeTimestampToMediaClock(
            rawTimestamp: frame.timestamp,
            mediaNow: now
        )
        updateCameraFPS(rawTimestamp: frame.timestamp)

        let trackedFaces = frame.faces.filter(\.isTracked)
        liveDiagnostics.rawFrameCount = rawFrameCount
        liveDiagnostics.rawFaceCount = trackedFaces.count
        liveDiagnostics.rawClockDeltaMs = rawClockDeltaMs
        liveDiagnostics.trackingQuality = frame.trackingQuality
        liveDiagnostics.isSessionRunning = true

        if let selectedFace = selectPrimaryFace(from: trackedFaces) {
            arFramesWithoutFaceAnchor = 0
            if activeBackend != .arkitFace {
                Self.debugLog("Tier switch -> back to Tier 1 ARKit Face (tracked ARFaceAnchor acquired)")
                activeBackend = .arkitFace
                liveDiagnostics.trackingBackend = ActiveBackend.arkitFace.rawValue
                liveDiagnostics.visionOrientationLabel = ""
            }
            activeTier2Generation &+= 1
            let nextGen = activeTier2Generation
            delegateSharedState.withLock { state in
                state.shouldRunTier2Vision = false
                state.tier2Generation = nextGen
            }

            let eyeInPanel: SIMD3<Float>
            let rawEyeSelected: SIMD3<Float>
            switch calibration.eyeSelection {
            case .left:
                eyeInPanel = selectedFace.leftEyeInPanelCam
                rawEyeSelected = selectedFace.rawCameraLeftEye
            case .right:
                eyeInPanel = selectedFace.rightEyeInPanelCam
                rawEyeSelected = selectedFace.rawCameraRightEye
            case .both:
                eyeInPanel = selectedFace.midEyeInPanelCam
                rawEyeSelected = selectedFace.rawCameraMidEye
            }

            let (panelCamPos, stagePos) = Self.transformPanelCameraEyeToStage(
                eyeInPanelCameraSpace: eyeInPanel,
                geometry: geometry,
                calibration: calibration
            )

            liveDiagnostics.rawCameraEyeMm = panelCamPos * 1000.0
            latestSample = EyeSample(
                cameraSpacePosition: panelCamPos,
                stageSpacePosition: stagePos,
                timestamp: normalizedTs,
                isTracked: true,
                cameraFPS: estimatedCameraFPS,
                trackingQuality: frame.trackingQuality,
                providerName: ActiveBackend.arkitFace.rawValue,
                captureDeviceLabel: liveDiagnostics.captureDeviceLabel,
                rawFrameCount: rawFrameCount,
                rawFaceCount: trackedFaces.count,
                rawClockDeltaMs: rawClockDeltaMs,
                visionOrientationLabel: "",
                lastError: liveDiagnostics.lastError,
                rawPanelCameraPosition: eyeInPanel
            )
            if rawFrameCount == 1 || rawFrameCount % 20 == 0 {
                let rawL = selectedFace.rawCameraLeftEye * 1000.0
                let rawR = selectedFace.rawCameraRightEye * 1000.0
                let rawMm = rawEyeSelected * 1000.0
                let panelMm = panelCamPos * 1000.0
                let stageMm = stagePos * 1000.0
                let up = frame.upPanelInCam
                let rt = selectedFace.resolvedRightInCam
                Self.debugLog(
                    "Frame #\(rawFrameCount) backend=\(activeBackend.rawValue) cam=\(liveDiagnostics.captureDeviceLabel) " +
                    "arAnchors=\(frame.faces.count) trackedFaces=\(trackedFaces.count) quality=\(frame.trackingQuality) " +
                    "clockDeltaMs=\(String(format: "%.1f", rawClockDeltaMs)) " +
                    "upPanelInCam=(\(String(format: "%.2f,%.2f,%.2f", up.x, up.y, up.z))) " +
                    "rightInCam=(\(String(format: "%.2f,%.2f,%.2f", rt.x, rt.y, rt.z))) " +
                    "eyeSpanDot=\(String(format: "%.4f", selectedFace.eyeSpanDot)) " +
                    "rawLeftEye=(\(String(format: "%.1f,%.1f,%.1f", rawL.x, rawL.y, rawL.z)))mm " +
                    "rawRightEye=(\(String(format: "%.1f,%.1f,%.1f", rawR.x, rawR.y, rawR.z)))mm " +
                    "rawCamEye=(\(String(format: "%.1f,%.1f,%.1f", rawMm.x, rawMm.y, rawMm.z)))mm " +
                    "panelCamEye=(\(String(format: "%.1f,%.1f,%.1f", panelMm.x, panelMm.y, panelMm.z)))mm " +
                    "stageEye=(\(String(format: "%.1f,%.1f,%.1f", stageMm.x, stageMm.y, stageMm.z)))mm " +
                    "err=\"\(liveDiagnostics.lastError)\""
                )
            }
            return
        }

        if frame.faces.isEmpty {
            arFramesWithoutFaceAnchor += 1
        } else {
            arFramesWithoutFaceAnchor = 0
        }
        if arFramesWithoutFaceAnchor >= tier2ActivationFrameThreshold {
            if activeBackend != .arkitVision {
                Self.debugLog("Tier switch -> Tier 2 ARKit + Vision (\(arFramesWithoutFaceAnchor) ARFrames with 0 tracked ARFaceAnchors)")
                activeBackend = .arkitVision
                liveDiagnostics.trackingBackend = ActiveBackend.arkitVision.rawValue
            }
            delegateSharedState.withLock { $0.shouldRunTier2Vision = true }
            if rawFrameCount % 20 == 0 {
                Self.debugLog(
                    "Frame #\(rawFrameCount) backend=\(activeBackend.rawValue) cam=\(liveDiagnostics.captureDeviceLabel) " +
                    "arAnchors=\(frame.faces.count) trackedFaces=0 quality=\(frame.trackingQuality) " +
                    "visionOrient=\(liveDiagnostics.visionOrientationLabel) clockDeltaMs=\(String(format: "%.1f", rawClockDeltaMs)) " +
                    "err=\"\(liveDiagnostics.lastError)\""
                )
            }
            return
        }

        if activeBackend == .arkitVision {
            return
        }

        if rawFrameCount == 1 || rawFrameCount % 20 == 0 {
            Self.debugLog(
                "Frame #\(rawFrameCount) backend=\(activeBackend.rawValue) cam=\(liveDiagnostics.captureDeviceLabel) " +
                "arAnchors=\(frame.faces.count) trackedFaces=0 quality=\(frame.trackingQuality) " +
                "clockDeltaMs=\(String(format: "%.1f", rawClockDeltaMs)) err=\"\(liveDiagnostics.lastError)\""
            )
        }

        let fallbackStage = latestSample?.stageSpacePosition ?? calibration.manualEyeMeters
        latestSample = EyeSample(
            cameraSpacePosition: nil,
            stageSpacePosition: fallbackStage,
            timestamp: normalizedTs,
            isTracked: false,
            cameraFPS: estimatedCameraFPS,
            trackingQuality: frame.trackingQuality,
            providerName: liveDiagnostics.trackingBackend,
            captureDeviceLabel: liveDiagnostics.captureDeviceLabel,
            rawFrameCount: rawFrameCount,
            rawFaceCount: frame.faces.count,
            rawClockDeltaMs: rawClockDeltaMs,
            visionOrientationLabel: liveDiagnostics.visionOrientationLabel,
            lastError: liveDiagnostics.lastError
        )
    }

    private func processVisionResult(_ result: VisionFrameResult, backend: ActiveBackend, tier2Generation: UInt64? = nil) {
        guard isActive, activeBackend == backend else { return }
        if backend == .arkitVision, let gen = tier2Generation, gen != activeTier2Generation {
            return
        }

        if backend == .captureVision {
            rawFrameCount += 1
            updateCameraFPS(rawTimestamp: result.rawTimestamp)
        }

        let now = CACurrentMediaTime()
        let (normalizedTs, rawClockDeltaMs) = Self.normalizeTimestampToMediaClock(
            rawTimestamp: result.rawTimestamp,
            mediaNow: now
        )

        liveDiagnostics.trackingBackend = backend.rawValue
        liveDiagnostics.rawFrameCount = rawFrameCount
        liveDiagnostics.rawFaceCount = result.faceCount
        liveDiagnostics.rawClockDeltaMs = rawClockDeltaMs
        liveDiagnostics.visionOrientationLabel = result.orientationLabel
        liveDiagnostics.isSessionRunning = true
        if !result.errorMessage.isEmpty {
            liveDiagnostics.lastError = result.errorMessage
        }

        if let panelCamEye = result.eyeInPanelCameraSpace {
            let (scaledPanelCam, stagePos) = Self.transformPanelCameraEyeToStage(
                eyeInPanelCameraSpace: panelCamEye,
                geometry: geometry,
                calibration: calibration
            )

            liveDiagnostics.trackingQuality = "Vision Locked"
            liveDiagnostics.rawCameraEyeMm = scaledPanelCam * 1000.0

            latestSample = EyeSample(
                cameraSpacePosition: scaledPanelCam,
                stageSpacePosition: stagePos,
                timestamp: normalizedTs,
                isTracked: true,
                cameraFPS: estimatedCameraFPS,
                trackingQuality: "Vision Locked",
                providerName: backend.rawValue,
                captureDeviceLabel: liveDiagnostics.captureDeviceLabel,
                rawFrameCount: rawFrameCount,
                rawFaceCount: result.faceCount,
                rawClockDeltaMs: rawClockDeltaMs,
                visionOrientationLabel: result.orientationLabel,
                lastError: liveDiagnostics.lastError,
                rawPanelCameraPosition: panelCamEye
            )
            if rawFrameCount == 1 || rawFrameCount % 20 == 0 {
                let mm = scaledPanelCam * 1000.0
                Self.debugLog(
                    "Frame #\(rawFrameCount) backend=\(backend.rawValue) cam=\(liveDiagnostics.captureDeviceLabel) " +
                    "trackedFaces=\(result.faceCount) quality=VisionLocked visionOrient=\(result.orientationLabel) " +
                    "clockDeltaMs=\(String(format: "%.1f", rawClockDeltaMs)) " +
                    "camEyeMm=(\(String(format: "%.1f,%.1f,%.1f", mm.x, mm.y, mm.z))) err=\"\(liveDiagnostics.lastError)\""
                )
            }
        } else {
            liveDiagnostics.trackingQuality = result.faceCount > 0 ? "Vision No Eyes" : "Searching"
            let fallbackStage = latestSample?.stageSpacePosition ?? calibration.manualEyeMeters
            latestSample = EyeSample(
                cameraSpacePosition: nil,
                stageSpacePosition: fallbackStage,
                timestamp: normalizedTs,
                isTracked: false,
                cameraFPS: estimatedCameraFPS,
                trackingQuality: liveDiagnostics.trackingQuality,
                providerName: backend.rawValue,
                captureDeviceLabel: liveDiagnostics.captureDeviceLabel,
                rawFrameCount: rawFrameCount,
                rawFaceCount: result.faceCount,
                rawClockDeltaMs: rawClockDeltaMs,
                visionOrientationLabel: result.orientationLabel,
                lastError: liveDiagnostics.lastError,
                rawPanelCameraPosition: nil
            )
            if rawFrameCount == 1 || rawFrameCount % 20 == 0 {
                Self.debugLog(
                    "Frame #\(rawFrameCount) backend=\(backend.rawValue) cam=\(liveDiagnostics.captureDeviceLabel) " +
                    "trackedFaces=\(result.faceCount) quality=\(liveDiagnostics.trackingQuality) " +
                    "visionOrient=\(result.orientationLabel) clockDeltaMs=\(String(format: "%.1f", rawClockDeltaMs)) " +
                    "err=\"\(liveDiagnostics.lastError)\""
                )
            }
        }
    }

    private func selectPrimaryFace(from trackedFaces: [ExtractedFace]) -> ExtractedFace? {
        guard !trackedFaces.isEmpty else {
            primaryMissingFrameCount += 1
            if primaryMissingFrameCount >= primaryLossHysteresisFrames {
                primaryFaceID = nil
            }
            return nil
        }

        if let currentID = primaryFaceID {
            if let existing = trackedFaces.first(where: { $0.id == currentID }) {
                primaryMissingFrameCount = 0
                return existing
            }

            primaryMissingFrameCount += 1
            if primaryMissingFrameCount < primaryLossHysteresisFrames {
                return nil
            }
        }

        let closest = trackedFaces.min { lhs, rhs in
            simd_length_squared(lhs.midEyeInPanelCam) < simd_length_squared(rhs.midEyeInPanelCam)
        }
        primaryFaceID = closest?.id
        primaryMissingFrameCount = 0
        return closest
    }

    private func updateCameraFPS(rawTimestamp: CFTimeInterval) {
        let timestamp = rawTimestamp.isFinite ? rawTimestamp : CACurrentMediaTime()
        if let last = recentFrameTimestamps.last, timestamp <= last {
            recentFrameTimestamps.removeAll(keepingCapacity: true)
        }
        recentFrameTimestamps.append(timestamp)
        while recentFrameTimestamps.count > 30 {
            recentFrameTimestamps.removeFirst()
        }
        if recentFrameTimestamps.count >= 2,
           let first = recentFrameTimestamps.first,
           let last = recentFrameTimestamps.last,
           last > first
        {
            estimatedCameraFPS = Double(recentFrameTimestamps.count - 1) / (last - first)
        }
    }

    private nonisolated static func describeTrackingState(_ state: ARCamera.TrackingState) -> String {
        switch state {
        case .normal:
            return "Normal"
        case .notAvailable:
            return "Unavailable"
        case .limited(let reason):
            switch reason {
            case .initializing:
                return "Initializing"
            case .excessiveMotion:
                return "Excessive Motion"
            case .insufficientFeatures:
                return "Low Light / Features"
            case .relocalizing:
                return "Relocalizing"
            @unknown default:
                return "Limited"
            }
        }
    }
    #else
    static var isSupported: Bool { false }
    static var isLiveTrackingCapable: Bool { false }

    override init() {
        super.init()
        liveDiagnostics.trackingBackend = "Manual"
        liveDiagnostics.captureDeviceLabel = "Simulator"
        liveDiagnostics.cameraAuthStatus = "Unavailable"
        liveDiagnostics.arKitSupported = false
        liveDiagnostics.isSessionRunning = false
        liveDiagnostics.trackingQuality = "Unavailable"
    }

    func updateContext(geometry: FoldedStageGeometry, calibration: CalibrationSettings) {
        self.geometry = geometry
        self.calibration = calibration
    }

    func start() {
        isActive = false
        isAwaitingCameraPermission = false
        latestSample = nil
        liveDiagnostics.isSessionRunning = false
        liveDiagnostics.trackingQuality = "Unavailable"
        onCameraActiveChanged?(false)
    }

    func stop() {
        isActive = false
        isAwaitingCameraPermission = false
        latestSample = nil
        liveDiagnostics.isSessionRunning = false
        liveDiagnostics.trackingQuality = "Idle"
        onCameraActiveChanged?(false)
    }
    #endif

    /// Updates tracking diagnostics on a transient `AVCaptureSession` interruption
    /// (e.g. phone call / multitasking).
    func handleCaptureSessionInterrupted() {
        liveDiagnostics.trackingQuality = "Interrupted"
    }

    /// Marks the provider inactive after an unrecoverable capture session stop so callers such as
    /// `resumeActiveTrackingProviderIfNeeded()` can cleanly re-establish live tracking.
    func handleCaptureSessionStopped(reason: String) {
        isActive = false
        latestSample = nil
        liveDiagnostics.isSessionRunning = false
        liveDiagnostics.trackingQuality = "Camera Error"
        liveDiagnostics.lastError = reason
        onCameraActiveChanged?(false)
    }

    /// Rejects non-TrueDepth monocular `ARFaceAnchor` spikes when the user turns their head away
    /// (`facingDot < 0.55`, i.e. `> ~56°` off-axis) or when depth explodes outside `[0.18, 1.35] m`.
    nonisolated static func isValidFrontFacingFacePose(
        faceForwardInCam: SIMD3<Float>,
        rawMidInCam: SIMD3<Float>,
        panelCamDepthMeters: Float
    ) -> Bool {
        guard faceForwardInCam.x.isFinite, faceForwardInCam.y.isFinite, faceForwardInCam.z.isFinite,
              rawMidInCam.x.isFinite, rawMidInCam.y.isFinite, rawMidInCam.z.isFinite,
              panelCamDepthMeters.isFinite
        else {
            return false
        }
        guard panelCamDepthMeters >= 0.18 && panelCamDepthMeters <= 1.35 else {
            return false
        }
        let fwdLen = simd_length(faceForwardInCam)
        let toCamLen = simd_length(rawMidInCam)
        guard fwdLen > 1e-4, toCamLen > 1e-4 else {
            return false
        }
        let toCam = (-rawMidInCam) / toCamLen
        let facingDot = simd_dot(faceForwardInCam / fwdLen, toCam)
        return facingDot.isFinite && facingDot >= 0.55
    }
}

/// Recovery decision returned by `CaptureRecoveryPolicy` for `AVCaptureSession` runtime errors
/// and post-restart verification.
enum CaptureRecoveryAction: Equatable, Sendable {
    case ignore
    case restartAfterBackoff(delaySeconds: TimeInterval, attempt: Int)
    case stopAndReport(reason: String)
}

/// Bounded, nonisolated recovery state machine for Tier 3 `AVCaptureSession` runtime failures
/// (including `AVError.mediaServicesWereReset`) and interruption recovery.
struct CaptureRecoveryPolicy: Sendable {
    let maxConsecutiveRestartAttempts: Int
    let restartBackoffSeconds: TimeInterval
    private(set) var consecutiveFailures: Int = 0

    init(
        maxConsecutiveRestartAttempts: Int = 3,
        restartBackoffSeconds: TimeInterval = 0.25
    ) {
        self.maxConsecutiveRestartAttempts = max(maxConsecutiveRestartAttempts, 1)
        self.restartBackoffSeconds = max(restartBackoffSeconds, 0.0)
    }

    mutating func reset() {
        consecutiveFailures = 0
    }

    mutating func recordHealthyFrame() {
        consecutiveFailures = 0
    }

    mutating func evaluateRuntimeError(
        shouldBeRunning: Bool,
        isSessionRunning: Bool,
        isMediaServicesReset: Bool,
        errorDescription: String
    ) -> CaptureRecoveryAction {
        guard shouldBeRunning else { return .ignore }
        guard isMediaServicesReset || !isSessionRunning else { return .ignore }

        if consecutiveFailures < maxConsecutiveRestartAttempts {
            consecutiveFailures += 1
            return .restartAfterBackoff(
                delaySeconds: restartBackoffSeconds,
                attempt: consecutiveFailures
            )
        }

        return .stopAndReport(
            reason: "Camera capture stopped after \(consecutiveFailures) recovery attempts: \(errorDescription)"
        )
    }

    mutating func evaluatePostRestartState(
        shouldBeRunning: Bool,
        isSessionRunning: Bool,
        errorDescription: String
    ) -> CaptureRecoveryAction {
        guard shouldBeRunning else { return .ignore }
        if isSessionRunning {
            return .ignore
        }
        if consecutiveFailures < maxConsecutiveRestartAttempts {
            consecutiveFailures += 1
            return .restartAfterBackoff(
                delaySeconds: restartBackoffSeconds,
                attempt: consecutiveFailures
            )
        }
        return .stopAndReport(
            reason: "Camera capture stopped after \(consecutiveFailures) recovery attempts: \(errorDescription)"
        )
    }
}

// MARK: - Device-Only Nonisolated ARSessionDelegate, Auto-Probing Vision Runner & Tier 3 AVCapture Engine

#if canImport(ARKit) && canImport(AVFoundation) && canImport(UIKit) && canImport(Vision) && !targetEnvironment(simulator)
private struct ARKitDelegateSharedState: Sendable {
    var viewRotationAngle: CGFloat = 90.0
    var shouldRunTier2Vision: Bool = false
    var isARKitActive: Bool = false
    var eyeSelection: EyeSelection = .both
    var cachedUpInCam: SIMD3<Float> = SIMD3<Float>(0.0, -1.0, 0.0)
    var tier2Generation: UInt64 = 0
}

private struct ExtractedFace: Sendable {
    let id: UUID
    /// Eye-tracking gate (`faceAnchor.isTracked && isFrontFacing`) for off-axis parallax.
    let isTracked: Bool
    let leftEyeInPanelCam: SIMD3<Float>
    let rightEyeInPanelCam: SIMD3<Float>
    let midEyeInPanelCam: SIMD3<Float>
    let rawCameraLeftEye: SIMD3<Float>
    let rawCameraRightEye: SIMD3<Float>
    let rawCameraMidEye: SIMD3<Float>
    let resolvedRightInCam: SIMD3<Float>
    let eyeSpanDot: Float
}

private struct ExtractedFaceFrame: Sendable {
    let timestamp: CFTimeInterval
    let upPanelInCam: SIMD3<Float>
    let rightInCam: SIMD3<Float>
    let trackingQuality: String
    let faces: [ExtractedFace]
}

private struct VisionFrameResult: Sendable {
    let rawTimestamp: CFTimeInterval
    let faceCount: Int
    let eyeInPanelCameraSpace: SIMD3<Float>?
    let orientationLabel: String
    let errorMessage: String
}

private final class SendablePixelBuffer: @unchecked Sendable {
    let buffer: CVPixelBuffer
    init(_ buffer: CVPixelBuffer) {
        self.buffer = buffer
    }
}

/// Nonisolated, thread-safe Vision landmark runner that auto-probes `CGImagePropertyOrientation`
/// across `[.down, .up, .leftMirrored, .right]` until a face locks, then pins the winning orientation.
private final class AutoProbingVisionRunner: @unchecked Sendable {
    private struct ProbeOrientation {
        let orientation: CGImagePropertyOrientation
        let label: String
        let isMirrored: Bool
        let swapsWidthHeight: Bool
    }

    private static let candidates: [ProbeOrientation] = [
        ProbeOrientation(orientation: .down, label: "down", isMirrored: false, swapsWidthHeight: false),
        ProbeOrientation(orientation: .up, label: "up", isMirrored: false, swapsWidthHeight: false),
        ProbeOrientation(orientation: .leftMirrored, label: "leftMirrored", isMirrored: true, swapsWidthHeight: true),
        ProbeOrientation(orientation: .right, label: "right", isMirrored: false, swapsWidthHeight: true),
    ]

    private let visionQueue = DispatchQueue(
        label: "com.holotree.app.vision.landmarks",
        qos: .userInteractive
    )
    private let busyLock = OSAllocatedUnfairLock<Bool>(initialState: false)
    private let probeStateLock = OSAllocatedUnfairLock<(index: Int, emptyCount: Int, totalProbes: Int, hasLockedOrientation: Bool)>(
        initialState: (index: 0, emptyCount: 0, totalProbes: 0, hasLockedOrientation: false)
    )
    private let emptyFramesBeforeCycleUnlocked: Int = 6
    private let emptyFramesBeforeCycleLocked: Int = 45

    func reset() {
        probeStateLock.withLock { state in
            state.index = 0
            state.emptyCount = 0
            state.totalProbes = 0
            state.hasLockedOrientation = false
        }
    }

    /// Enqueues a single non-overlapping Vision pass on `visionQueue`. Drops the frame immediately if busy.
    func submitIfIdle(
        pixelBuffer: CVPixelBuffer,
        rawTimestamp: CFTimeInterval,
        intrinsics: simd_float3x3?,
        fallbackHorizontalFOVDegrees: Float,
        eyeSelection: EyeSelection,
        completion: @escaping @Sendable (VisionFrameResult) -> Void
    ) {
        let acquired = busyLock.withLock { isBusy -> Bool in
            if isBusy { return false }
            isBusy = true
            return true
        }
        guard acquired else { return }

        let boxed = SendablePixelBuffer(pixelBuffer)
        visionQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.busyLock.withLock { $0 = false }
            }
            let result = self.runLandmarks(
                pixelBuffer: boxed.buffer,
                rawTimestamp: rawTimestamp,
                intrinsics: intrinsics,
                fallbackHorizontalFOVDegrees: fallbackHorizontalFOVDegrees,
                eyeSelection: eyeSelection
            )
            completion(result)
        }
    }

    private func runLandmarks(
        pixelBuffer: CVPixelBuffer,
        rawTimestamp: CFTimeInterval,
        intrinsics: simd_float3x3?,
        fallbackHorizontalFOVDegrees: Float,
        eyeSelection: EyeSelection
    ) -> VisionFrameResult {
        let (candidateIndex, probeNumber) = probeStateLock.withLock { state -> (Int, Int) in
            state.totalProbes += 1
            return (state.index, state.totalProbes)
        }
        let probe = Self.candidates[candidateIndex % Self.candidates.count]
        let rawW = CVPixelBufferGetWidth(pixelBuffer)
        let rawH = CVPixelBufferGetHeight(pixelBuffer)
        let pixFmt = Self.fourCCString(CVPixelBufferGetPixelFormatType(pixelBuffer))

        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(
            cvPixelBuffer: pixelBuffer,
            orientation: probe.orientation,
            options: [:]
        )

        do {
            try handler.perform([request])
        } catch {
            ARKitFaceEyeProvider.debugLog(
                "Vision probe #\(probeNumber) ERROR buf=\(rawW)x\(rawH) fmt=\(pixFmt) orient=\(probe.label) err=\(error.localizedDescription)"
            )
            return VisionFrameResult(
                rawTimestamp: rawTimestamp,
                faceCount: 0,
                eyeInPanelCameraSpace: nil,
                orientationLabel: probe.label,
                errorMessage: "Vision error: \(error.localizedDescription)"
            )
        }

        let observations = request.results ?? []
        guard let primaryFace = observations.max(by: { lhs, rhs in
            (lhs.boundingBox.width * lhs.boundingBox.height) < (rhs.boundingBox.width * rhs.boundingBox.height)
        }) else {
            let cycled = probeStateLock.withLock { state -> Bool in
                state.emptyCount += 1
                let threshold = state.hasLockedOrientation ? emptyFramesBeforeCycleLocked : emptyFramesBeforeCycleUnlocked
                if state.emptyCount >= threshold {
                    state.emptyCount = 0
                    state.hasLockedOrientation = false
                    state.index = (state.index + 1) % Self.candidates.count
                    return true
                }
                return false
            }
            if probeNumber <= 12 || cycled || probeNumber % 20 == 0 {
                ARKitFaceEyeProvider.debugLog(
                    "Vision probe #\(probeNumber) buf=\(rawW)x\(rawH) fmt=\(pixFmt) orient=\(probe.label) " +
                    "obs=0 landmarks=false cycled=\(cycled)"
                )
            }
            return VisionFrameResult(
                rawTimestamp: rawTimestamp,
                faceCount: 0,
                eyeInPanelCameraSpace: nil,
                orientationLabel: probe.label,
                errorMessage: ""
            )
        }

        probeStateLock.withLock { state in
            state.emptyCount = 0
            state.hasLockedOrientation = true
        }

        let (leftNorm, rightNorm) = Self.extractEyePairNormalized(from: primaryFace)
        let hasLandmarks = (primaryFace.landmarks != nil)
        let rawWFloat = CGFloat(rawW)
        let rawHFloat = CGFloat(rawH)
        let orientedSize = probe.swapsWidthHeight
            ? CGSize(width: rawHFloat, height: rawWFloat)
            : CGSize(width: rawWFloat, height: rawHFloat)

        let effectiveIntrinsics: simd_float3x3?
        if let intrinsics {
            effectiveIntrinsics = intrinsics
        } else if probe.swapsWidthHeight && rawWFloat > 1 && rawHFloat > 1 {
            let safeFov = min(max(fallbackHorizontalFOVDegrees.isFinite ? fallbackHorizontalFOVDegrees : 72.0, 20.0), 140.0)
            let fPx = (Float(rawWFloat) * 0.5) / max(tan(safeFov * (.pi / 360.0)), 1e-3)
            effectiveIntrinsics = simd_float3x3(columns: (
                SIMD3<Float>(fPx, 0.0, 0.0),
                SIMD3<Float>(0.0, fPx, 0.0),
                SIMD3<Float>(Float(rawWFloat) * 0.5, Float(rawHFloat) * 0.5, 1.0)
            ))
        } else {
            effectiveIntrinsics = nil
        }

        let eyeCam = VisionEyeTriangulator.triangulateEyeInPanelCameraSpace(
            leftEyeOrientedNorm: leftNorm,
            rightEyeOrientedNorm: rightNorm,
            eyeSelection: eyeSelection,
            imageSize: orientedSize,
            intrinsics: effectiveIntrinsics,
            fallbackHorizontalFOVDegrees: fallbackHorizontalFOVDegrees,
            assumedIPDMeters: VisionEyeTriangulator.defaultAssumedIPDMeters,
            isMirroredOrientation: probe.isMirrored
        )

        if probeNumber <= 12 || probeNumber % 20 == 0 {
            let eyeStr = eyeCam.map { String(format: "(%.1f,%.1f,%.1f)mm", $0.x * 1000, $0.y * 1000, $0.z * 1000) } ?? "nil"
            ARKitFaceEyeProvider.debugLog(
                "Vision probe #\(probeNumber) buf=\(rawW)x\(rawH) fmt=\(pixFmt) orient=\(probe.label) " +
                "obs=\(observations.count) landmarks=\(hasLandmarks) eye=\(eyeStr)"
            )
        }

        return VisionFrameResult(
            rawTimestamp: rawTimestamp,
            faceCount: observations.count,
            eyeInPanelCameraSpace: eyeCam,
            orientationLabel: probe.label,
            errorMessage: ""
        )
    }

    private static func fourCCString(_ code: OSType) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF),
        ]
        if bytes.allSatisfy({ $0 >= 32 && $0 <= 126 }), let str = String(bytes: bytes, encoding: .ascii) {
            return str
        }
        return String(format: "0x%08x", code)
    }

    private static func extractEyePairNormalized(
        from face: VNFaceObservation
    ) -> (SIMD2<Float>, SIMD2<Float>) {
        let bbox = face.boundingBox

        func regionCentroidInImage(_ region: VNFaceLandmarkRegion2D?) -> SIMD2<Float>? {
            guard let region, region.pointCount > 0 else { return nil }
            let pts = region.normalizedPoints
            var sumX: CGFloat = 0.0
            var sumY: CGFloat = 0.0
            for index in 0..<region.pointCount {
                sumX += pts[index].x
                sumY += pts[index].y
            }
            let meanX = sumX / CGFloat(region.pointCount)
            let meanY = sumY / CGFloat(region.pointCount)
            let imgX = Float(bbox.origin.x + meanX * bbox.size.width)
            let imgY = Float(bbox.origin.y + meanY * bbox.size.height)
            guard imgX.isFinite, imgY.isFinite else { return nil }
            return SIMD2<Float>(imgX, imgY)
        }

        let leftEye = regionCentroidInImage(face.landmarks?.leftPupil)
            ?? regionCentroidInImage(face.landmarks?.leftEye)
            ?? SIMD2<Float>(
                Float(bbox.origin.x + 0.31 * bbox.size.width),
                Float(bbox.origin.y + 0.62 * bbox.size.height)
            )
        let rightEye = regionCentroidInImage(face.landmarks?.rightPupil)
            ?? regionCentroidInImage(face.landmarks?.rightEye)
            ?? SIMD2<Float>(
                Float(bbox.origin.x + 0.69 * bbox.size.width),
                Float(bbox.origin.y + 0.62 * bbox.size.height)
            )
        return (leftEye, rightEye)
    }
}

/// Nonisolated Tier 3 `AVCaptureSession` + Vision engine targeting `.builtInInnerUltraWideCamera`
/// (with safe Center Stage save/restore and zero `@MainActor` isolation on capture callbacks).
private final class CaptureVisionEngine: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let sessionQueue = DispatchQueue(
        label: "com.holotree.app.capture.session",
        qos: .userInitiated
    )
    private let sampleQueue = DispatchQueue(
        label: "com.holotree.app.capture.sample",
        qos: .userInteractive
    )
    private let visionRunner = AutoProbingVisionRunner()

    private let stateLock = OSAllocatedUnfairLock<SharedCaptureState>(
        initialState: SharedCaptureState()
    )
    private struct SharedCaptureState: Sendable {
        var eyeSelection: EyeSelection = .both
        var fallbackFOVDegrees: Float = 72.0
        var onFrameResult: (@Sendable (VisionFrameResult) -> Void)?
        var onSessionInterrupted: (@Sendable () -> Void)?
        var onSessionStopped: (@Sendable (String) -> Void)?
        var isRunning: Bool = false
        var shouldBeRunning: Bool = false
        var recoveryGeneration: UInt64 = 0
        var recoveryPolicy = CaptureRecoveryPolicy()
    }

    private var captureSession: AVCaptureSession?
    private var notificationTokens: [NSObjectProtocol] = []
    private var isRecoveryRestartScheduled: Bool = false
    private var didOverrideCenterStage: Bool = false
    private var savedCenterStageControlMode: AVCaptureDevice.CenterStageControlMode = .user
    private var savedCenterStageEnabled: Bool = false

    func updateEyeSelection(_ selection: EyeSelection) {
        stateLock.withLock { $0.eyeSelection = selection }
    }

    func start(
        preferInnerCamera: Bool,
        onDeviceConfigured: @escaping @Sendable (String, String?) -> Void,
        onFrameResult: @escaping @Sendable (VisionFrameResult) -> Void,
        onSessionInterrupted: @escaping @Sendable () -> Void,
        onSessionStopped: @escaping @Sendable (String) -> Void
    ) {
        visionRunner.reset()
        let generation = stateLock.withLock { state -> UInt64 in
            state.onFrameResult = onFrameResult
            state.onSessionInterrupted = onSessionInterrupted
            state.onSessionStopped = onSessionStopped
            state.isRunning = true
            state.shouldBeRunning = true
            state.recoveryGeneration &+= 1
            state.recoveryPolicy.reset()
            return state.recoveryGeneration
        }

        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureAndStartOnSessionQueue(
                preferInnerCamera: preferInnerCamera,
                expectedGeneration: generation,
                onDeviceConfigured: onDeviceConfigured
            )
        }
    }

    func stop() {
        stateLock.withLock { state in
            state.isRunning = false
            state.shouldBeRunning = false
            state.recoveryGeneration &+= 1
            state.recoveryPolicy.reset()
            state.onFrameResult = nil
            state.onSessionInterrupted = nil
            state.onSessionStopped = nil
        }
        sessionQueue.async { [weak self] in
            self?.stopOnSessionQueue()
        }
    }

    private func configureAndStartOnSessionQueue(
        preferInnerCamera: Bool,
        expectedGeneration: UInt64,
        onDeviceConfigured: @escaping @Sendable (String, String?) -> Void
    ) {
        stopOnSessionQueue()
        let stillActive = stateLock.withLock { $0.shouldBeRunning && $0.recoveryGeneration == expectedGeneration }
        guard stillActive else { return }

        let devices = ARKitFaceEyeProvider.discoverFrontCameras()
        guard let device = Self.pickFrontCamera(from: devices, preferInnerCamera: preferInnerCamera) else {
            onDeviceConfigured("None", "No front camera found for Vision capture")
            return
        }

        let session = AVCaptureSession()
        session.beginConfiguration()
        session.sessionPreset = .inputPriority

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            session.commitConfiguration()
            onDeviceConfigured(
                ARKitFaceEyeProvider.shortDeviceTypeName(device.deviceType),
                "Camera input error: \(error.localizedDescription)"
            )
            return
        }

        guard session.canAddInput(input) else {
            session.commitConfiguration()
            onDeviceConfigured(
                ARKitFaceEyeProvider.shortDeviceTypeName(device.deviceType),
                "Cannot attach front camera to AVCaptureSession"
            )
            return
        }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        ]
        output.setSampleBufferDelegate(self, queue: sampleQueue)

        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            onDeviceConfigured(
                ARKitFaceEyeProvider.shortDeviceTypeName(device.deviceType),
                "Cannot attach video output to AVCaptureSession"
            )
            return
        }
        session.addOutput(output)

        let (selectedLabel, fovDeg) = configureDeviceFormat(device)
        stateLock.withLock { $0.fallbackFOVDegrees = fovDeg }

        if let connection = output.connection(with: .video) {
            if connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = .off
            }
            if connection.isCameraIntrinsicMatrixDeliverySupported {
                connection.isCameraIntrinsicMatrixDeliveryEnabled = true
            }
        }

        session.commitConfiguration()

        disableCenterStageSafely(for: device)

        let center = NotificationCenter.default
        let sessionID = ObjectIdentifier(session)
        let errToken = center.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            let err = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError
            let errorCode = err?.code ?? -1
            let errorDesc = err?.localizedDescription ?? "unknown"
            let isMediaReset = (errorCode == AVError.Code.mediaServicesWereReset.rawValue)
            ARKitFaceEyeProvider.debugLog("AVCaptureSession runtimeError: \(errorDesc) (code=\(errorCode), mediaReset=\(isMediaReset))")
            guard let self else { return }
            self.sessionQueue.async { [weak self] in
                self?.handleRuntimeErrorOnSessionQueue(
                    expectedSessionID: sessionID,
                    isMediaServicesReset: isMediaReset,
                    errorDescription: errorDesc
                )
            }
        }
        let intToken = center.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            let reason = notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
            ARKitFaceEyeProvider.debugLog("AVCaptureSession wasInterrupted reason=\(reason.map(String.init) ?? "nil")")
            guard let self else { return }
            let onInterrupted = self.stateLock.withLock { $0.onSessionInterrupted }
            onInterrupted?()
        }
        let endToken = center.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: session,
            queue: nil
        ) { [weak self] _ in
            ARKitFaceEyeProvider.debugLog("AVCaptureSession interruptionEnded")
            guard let self else { return }
            self.sessionQueue.async { [weak self] in
                self?.handleInterruptionEndedOnSessionQueue(expectedSessionID: sessionID)
            }
        }
        notificationTokens = [errToken, intToken, endToken]

        ARKitFaceEyeProvider.debugLog(
            "Starting AVCaptureSession (Tier 3) device=\"\(device.localizedName)\" " +
            "type=\(device.deviceType.rawValue) format=\(selectedLabel) fov=\(String(format: "%.1f", fovDeg))° " +
            "centerStageSupported=\(device.activeFormat.isCenterStageSupported) centerStageActive=\(device.isCenterStageActive)"
        )

        captureSession = session
        session.startRunning()
        ARKitFaceEyeProvider.debugLog("AVCaptureSession startRunning returned isRunning=\(session.isRunning)")
        if session.isRunning {
            onDeviceConfigured(selectedLabel, nil)
        } else {
            stopOnSessionQueue()
            stateLock.withLock { state in
                if state.recoveryGeneration == expectedGeneration {
                    state.isRunning = false
                    state.shouldBeRunning = false
                    state.onFrameResult = nil
                    state.onSessionInterrupted = nil
                    state.onSessionStopped = nil
                }
            }
            onDeviceConfigured(selectedLabel, "Camera capture session failed to start")
        }
    }

    private func handleRuntimeErrorOnSessionQueue(
        expectedSessionID: ObjectIdentifier,
        isMediaServicesReset: Bool,
        errorDescription: String
    ) {
        guard let activeSession = captureSession,
              ObjectIdentifier(activeSession) == expectedSessionID
        else {
            return
        }
        guard !isRecoveryRestartScheduled else { return }

        let isSessionRunning = activeSession.isRunning
        let (action, generation) = stateLock.withLock { state -> (CaptureRecoveryAction, UInt64) in
            let decision = state.recoveryPolicy.evaluateRuntimeError(
                shouldBeRunning: state.shouldBeRunning,
                isSessionRunning: isSessionRunning,
                isMediaServicesReset: isMediaServicesReset,
                errorDescription: errorDescription
            )
            return (decision, state.recoveryGeneration)
        }

        switch action {
        case .ignore:
            break
        case .restartAfterBackoff(let delaySeconds, let attempt):
            scheduleRecoveryRestartOnSessionQueue(
                expectedSessionID: expectedSessionID,
                expectedGeneration: generation,
                delaySeconds: delaySeconds,
                attempt: attempt,
                errorDescription: errorDescription
            )
        case .stopAndReport(let reason):
            haltAndReportStoppedOnSessionQueue(reason: reason, expectedGeneration: generation)
        }
    }

    private func handleInterruptionEndedOnSessionQueue(expectedSessionID: ObjectIdentifier) {
        guard let activeSession = captureSession,
              ObjectIdentifier(activeSession) == expectedSessionID
        else {
            return
        }
        guard !isRecoveryRestartScheduled else { return }

        let (shouldRun, generation) = stateLock.withLock { ($0.shouldBeRunning, $0.recoveryGeneration) }
        guard shouldRun, !activeSession.isRunning else { return }

        ARKitFaceEyeProvider.debugLog("AVCaptureSession restarting after interruptionEnded")
        activeSession.startRunning()
        if !activeSession.isRunning {
            let action = stateLock.withLock { state in
                state.recoveryPolicy.evaluatePostRestartState(
                    shouldBeRunning: state.shouldBeRunning,
                    isSessionRunning: false,
                    errorDescription: "Capture session did not resume after interruption"
                )
            }
            switch action {
            case .ignore:
                break
            case .restartAfterBackoff(let delaySeconds, let attempt):
                scheduleRecoveryRestartOnSessionQueue(
                    expectedSessionID: expectedSessionID,
                    expectedGeneration: generation,
                    delaySeconds: delaySeconds,
                    attempt: attempt,
                    errorDescription: "Capture session did not resume after interruption"
                )
            case .stopAndReport(let reason):
                haltAndReportStoppedOnSessionQueue(reason: reason, expectedGeneration: generation)
            }
        }
    }

    private func scheduleRecoveryRestartOnSessionQueue(
        expectedSessionID: ObjectIdentifier,
        expectedGeneration: UInt64,
        delaySeconds: TimeInterval,
        attempt: Int,
        errorDescription: String
    ) {
        isRecoveryRestartScheduled = true
        ARKitFaceEyeProvider.debugLog(
            "AVCaptureSession scheduling recovery restart attempt #\(attempt) in \(String(format: "%.2f", delaySeconds))s"
        )
        sessionQueue.asyncAfter(deadline: .now() + delaySeconds) { [weak self] in
            guard let self else { return }
            self.isRecoveryRestartScheduled = false

            guard let activeSession = self.captureSession,
                  ObjectIdentifier(activeSession) == expectedSessionID
            else {
                return
            }

            let stillWanted = self.stateLock.withLock {
                $0.shouldBeRunning && $0.recoveryGeneration == expectedGeneration
            }
            guard stillWanted else { return }

            if !activeSession.isRunning {
                activeSession.startRunning()
            }
            ARKitFaceEyeProvider.debugLog(
                "AVCaptureSession recovery attempt #\(attempt) result isRunning=\(activeSession.isRunning)"
            )
            guard !activeSession.isRunning else { return }

            let nextAction = self.stateLock.withLock { state in
                state.recoveryPolicy.evaluatePostRestartState(
                    shouldBeRunning: state.shouldBeRunning,
                    isSessionRunning: false,
                    errorDescription: errorDescription
                )
            }
            switch nextAction {
            case .ignore:
                break
            case .restartAfterBackoff(let nextDelay, let nextAttempt):
                self.scheduleRecoveryRestartOnSessionQueue(
                    expectedSessionID: expectedSessionID,
                    expectedGeneration: expectedGeneration,
                    delaySeconds: nextDelay,
                    attempt: nextAttempt,
                    errorDescription: errorDescription
                )
            case .stopAndReport(let reason):
                self.haltAndReportStoppedOnSessionQueue(
                    reason: reason,
                    expectedGeneration: expectedGeneration
                )
            }
        }
    }

    private func haltAndReportStoppedOnSessionQueue(
        reason: String,
        expectedGeneration: UInt64
    ) {
        let onStopped = stateLock.withLock { state -> (@Sendable (String) -> Void)? in
            guard state.recoveryGeneration == expectedGeneration else { return nil }
            let callback = state.onSessionStopped
            state.isRunning = false
            state.shouldBeRunning = false
            state.onFrameResult = nil
            state.onSessionInterrupted = nil
            state.onSessionStopped = nil
            return callback
        }
        stopOnSessionQueue()
        ARKitFaceEyeProvider.debugLog("AVCaptureSession unrecoverable stop: \(reason)")
        onStopped?(reason)
    }

    private func stopOnSessionQueue() {
        isRecoveryRestartScheduled = false
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()
        if let existing = captureSession {
            if existing.isRunning {
                existing.stopRunning()
            }
            captureSession = nil
        }
        restoreCenterStageIfNeeded()
    }

    private func disableCenterStageSafely(for device: AVCaptureDevice) {
        guard device.activeFormat.isCenterStageSupported else { return }
        if !didOverrideCenterStage {
            savedCenterStageControlMode = AVCaptureDevice.centerStageControlMode
            savedCenterStageEnabled = AVCaptureDevice.isCenterStageEnabled
            didOverrideCenterStage = true
        }
        ARKitFaceEyeProvider.debugLog(
            "CenterStage override: savedMode=\(savedCenterStageControlMode.rawValue) savedEnabled=\(savedCenterStageEnabled) -> forcing .app / disabled"
        )
        AVCaptureDevice.centerStageControlMode = .app
        AVCaptureDevice.isCenterStageEnabled = false
    }

    private func restoreCenterStageIfNeeded() {
        guard didOverrideCenterStage else { return }
        AVCaptureDevice.centerStageControlMode = .app
        AVCaptureDevice.isCenterStageEnabled = savedCenterStageEnabled
        AVCaptureDevice.centerStageControlMode = savedCenterStageControlMode
        didOverrideCenterStage = false
    }

    private func configureDeviceFormat(_ device: AVCaptureDevice) -> (label: String, fovDegrees: Float) {
        let typeName = ARKitFaceEyeProvider.shortDeviceTypeName(device.deviceType)
        let candidateFormats = device.formats.filter { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let width = Int(dims.width)
            let height = Int(dims.height)
            let maxFPS = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
            return width >= 640 && width <= 1280 && height >= 480 && height <= 960 && maxFPS >= 29.0
        }

        let chosenFormat = candidateFormats.max { lhs, rhs in
            let lhsFPS = min(lhs.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0, 60.0)
            let rhsFPS = min(rhs.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0, 60.0)
            if abs(lhsFPS - rhsFPS) > 1.0 {
                return lhsFPS < rhsFPS
            }
            let lhsDims = CMVideoFormatDescriptionGetDimensions(lhs.formatDescription)
            let rhsDims = CMVideoFormatDescriptionGetDimensions(rhs.formatDescription)
            return (Int(lhsDims.width) * Int(lhsDims.height)) < (Int(rhsDims.width) * Int(rhsDims.height))
        }

        var chosenFPS = 30
        if let chosenFormat {
            do {
                try device.lockForConfiguration()
                device.activeFormat = chosenFormat
                let bestRange = chosenFormat.videoSupportedFrameRateRanges.max { $0.maxFrameRate < $1.maxFrameRate }
                if let bestRange {
                    let targetFPS = min(max(bestRange.minFrameRate, 30.0), min(bestRange.maxFrameRate, 60.0))
                    if targetFPS.isFinite && targetFPS >= 1.0 {
                        let fpsInt = max(1, Int32(targetFPS.rounded()))
                        let frameDuration = CMTime(value: 1, timescale: CMTimeScale(fpsInt))
                        device.activeVideoMinFrameDuration = frameDuration
                        device.activeVideoMaxFrameDuration = frameDuration
                        chosenFPS = Int(fpsInt)
                    }
                }
                device.unlockForConfiguration()
            } catch {
            }
        }

        let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let rawFov = device.activeFormat.videoFieldOfView
        let safeFov: Float = (rawFov.isFinite && rawFov >= 20.0 && rawFov <= 140.0) ? rawFov : 72.0
        let label = "\(typeName) \(dims.width)x\(dims.height)@\(chosenFPS)"
        return (label, safeFov)
    }

    private static func pickFrontCamera(
        from devices: [AVCaptureDevice],
        preferInnerCamera: Bool
    ) -> AVCaptureDevice? {
        if #available(iOS 27.1, *) {
            if preferInnerCamera {
                if let inner = devices.first(where: { $0.deviceType == .builtInInnerUltraWideCamera }) {
                    return inner
                }
            } else {
                if let outer = devices.first(where: { $0.deviceType == .builtInOuterUltraWideCamera }) {
                    return outer
                }
            }
        }
        return devices.first(where: { $0.deviceType == .builtInTrueDepthCamera })
            ?? devices.first(where: { $0.deviceType == .builtInUltraWideCamera })
            ?? devices.first(where: { $0.deviceType == .builtInWideAngleCamera })
            ?? devices.first
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let snapshot = stateLock.withLock { state -> SharedCaptureState in
            if state.isRunning {
                state.recoveryPolicy.recordHealthyFrame()
            }
            return state
        }
        guard snapshot.isRunning, let onFrameResult = snapshot.onFrameResult else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let rawTimestamp = pts.isNumeric ? CMTimeGetSeconds(pts) : CACurrentMediaTime()
        let intrinsics = Self.extractIntrinsics(from: sampleBuffer)

        visionRunner.submitIfIdle(
            pixelBuffer: pixelBuffer,
            rawTimestamp: rawTimestamp,
            intrinsics: intrinsics,
            fallbackHorizontalFOVDegrees: snapshot.fallbackFOVDegrees,
            eyeSelection: snapshot.eyeSelection,
            completion: onFrameResult
        )
    }

    private static func extractIntrinsics(from sampleBuffer: CMSampleBuffer) -> simd_float3x3? {
        guard let rawAttachment = CMGetAttachment(
            sampleBuffer,
            key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix,
            attachmentModeOut: nil
        ), let data = rawAttachment as? Data, data.count >= MemoryLayout<simd_float3x3>.size else {
            return nil
        }
        return data.withUnsafeBytes { ptr in
            ptr.loadUnaligned(as: simd_float3x3.self)
        }
    }
}

extension ARKitFaceEyeProvider: ARSessionDelegate {
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let shared = delegateSharedState.withLock { $0 }
        guard shared.isARKitActive else { return }

        let timestamp = frame.timestamp
        let quality = Self.describeTrackingState(frame.camera.trackingState)
        let invCameraTransform = simd_inverse(frame.camera.transform)

        let basisProbe = Self.transformRawARKitCameraEyeToPanel(
            rawCamEye: .zero,
            invCameraTransform: invCameraTransform,
            fallbackUpInCam: shared.cachedUpInCam
        )
        let resolvedUp = basisProbe.resolvedUpInCam
        let resolvedRight = basisProbe.rightInCam
        delegateSharedState.withLock { state in
            state.cachedUpInCam = resolvedUp
        }

        var extractedFaces: [ExtractedFace] = []
        extractedFaces.reserveCapacity(frame.anchors.count)

        let faceLocalMid = SIMD4<Float>(0.0, 0.025, 0.055, 1.0)
        let faceLocalLeft = SIMD4<Float>(0.0315, 0.025, 0.055, 1.0)
        let faceLocalRight = SIMD4<Float>(-0.0315, 0.025, 0.055, 1.0)

        for anchor in frame.anchors {
            guard let faceAnchor = anchor as? ARFaceAnchor else { continue }
            let faceInRawCam = invCameraTransform * faceAnchor.transform
            let rawMid4 = faceInRawCam * faceLocalMid
            let rawLeft4 = faceInRawCam * faceLocalLeft
            let rawRight4 = faceInRawCam * faceLocalRight

            let rawMid = SIMD3<Float>(rawMid4.x, rawMid4.y, rawMid4.z)
            let rawLeft = SIMD3<Float>(rawLeft4.x, rawLeft4.y, rawLeft4.z)
            let rawRight = SIMD3<Float>(rawRight4.x, rawRight4.y, rawRight4.z)
            let faceLeftToRight = rawRight - rawLeft
            let eyeSpanDot = simd_dot(faceLeftToRight, resolvedRight)

            let midProj = Self.transformRawARKitCameraEyeToPanel(
                rawCamEye: rawMid,
                invCameraTransform: invCameraTransform,
                fallbackUpInCam: resolvedUp,
                faceLeftToRightInCam: faceLeftToRight
            )
            let panelLeft = Self.transformRawARKitCameraEyeToPanel(
                rawCamEye: rawLeft,
                invCameraTransform: invCameraTransform,
                fallbackUpInCam: resolvedUp,
                faceLeftToRightInCam: faceLeftToRight
            ).panelCam
            let panelRight = Self.transformRawARKitCameraEyeToPanel(
                rawCamEye: rawRight,
                invCameraTransform: invCameraTransform,
                fallbackUpInCam: resolvedUp,
                faceLeftToRightInCam: faceLeftToRight
            ).panelCam

            let faceForwardInCam = SIMD3<Float>(
                faceInRawCam.columns.2.x,
                faceInRawCam.columns.2.y,
                faceInRawCam.columns.2.z
            )
            let isFrontFacing = Self.isValidFrontFacingFacePose(
                faceForwardInCam: faceForwardInCam,
                rawMidInCam: rawMid,
                panelCamDepthMeters: midProj.panelCam.z
            )
            let isTracked = faceAnchor.isTracked && isFrontFacing

            extractedFaces.append(
                ExtractedFace(
                    id: faceAnchor.identifier,
                    isTracked: isTracked,
                    leftEyeInPanelCam: panelLeft,
                    rightEyeInPanelCam: panelRight,
                    midEyeInPanelCam: midProj.panelCam,
                    rawCameraLeftEye: rawLeft,
                    rawCameraRightEye: rawRight,
                    rawCameraMidEye: rawMid,
                    resolvedRightInCam: midProj.rightInCam,
                    eyeSpanDot: eyeSpanDot
                )
            )
        }

        let hasTrackedFace = extractedFaces.contains(where: \.isTracked)

        if shared.shouldRunTier2Vision && !hasTrackedFace {
            let pixelBuffer = frame.capturedImage
            let intrinsics = frame.camera.intrinsics
            let capturedGen = shared.tier2Generation
            arkitVisionProbe.submitIfIdle(
                pixelBuffer: pixelBuffer,
                rawTimestamp: timestamp,
                intrinsics: intrinsics,
                fallbackHorizontalFOVDegrees: VisionEyeTriangulator.defaultHorizontalFOVDegrees,
                eyeSelection: shared.eyeSelection
            ) { [weak self] result in
                Task { @MainActor [weak self] in
                    self?.processVisionResult(result, backend: .arkitVision, tier2Generation: capturedGen)
                }
            }
        }

        let extracted = ExtractedFaceFrame(
            timestamp: timestamp,
            upPanelInCam: resolvedUp,
            rightInCam: resolvedRight,
            trackingQuality: quality,
            faces: extractedFaces
        )

        Task { @MainActor [weak self] in
            self?.processExtractedARKitFrame(extracted)
        }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        Self.debugLog("ARSession sessionWasInterrupted")
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.clearTrackingState(error: "ARSession interrupted")
            self.liveDiagnostics.trackingQuality = "Interrupted"
        }
    }

    nonisolated func sessionInterruptionEnded(_ session: ARSession) {
        Self.debugLog("ARSession sessionInterruptionEnded")
        Task { @MainActor [weak self] in
            guard let self, self.wantsActive, self.activeBackend == .arkitFace || self.activeBackend == .arkitVision else {
                return
            }
            self.liveDiagnostics.lastError = ""
            self.startBestBackend()
        }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        let message = error.localizedDescription
        let nsErr = error as NSError
        Self.debugLog("ARSession didFailWithError domain=\(nsErr.domain) code=\(nsErr.code) msg=\"\(message)\"")
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.liveDiagnostics.lastError = "ARKit failed: \(message)"
            if self.wantsActive && self.activeBackend != .captureVision {
                Self.debugLog("ARSession error failover -> Tier 3 Inner Cam + Vision")
                self.startCaptureVisionTier3(wantInnerCamera: !self.geometry.isClosedCoverDisplay)
            } else {
                self.isActive = false
                self.clearTrackingState(error: "ARKit failed: \(message)")
                self.onCameraActiveChanged?(false)
            }
        }
    }
}
#endif
