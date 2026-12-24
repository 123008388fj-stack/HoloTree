import AVFoundation
import Combine
import CoreMotion
import Foundation
import Metal
import QuartzCore
import SwiftUI
import UIKit
import simd

@MainActor
public final class AppState: ObservableObject {
    private enum PreferenceKey {
        static let theme = "com.holotree.pref.theme"
        static let lightingMode = "com.holotree.pref.lightingMode"
        static let look = "com.holotree.pref.look"
        static let snowEnabled = "com.holotree.pref.snowEnabled"
        static let greetingEnabled = "com.holotree.pref.greetingEnabled"
        static let greetingTitle = "com.holotree.pref.greetingTitle"
        static let greetingSubtitle = "com.holotree.pref.greetingSubtitle"
        static let autoSpinEnabled = "com.holotree.pref.autoSpinEnabled"
    }

    let device: MTLDevice?
    let renderer: StageRenderer?
    let calibrationStore: CalibrationStore
    let manualEyeProvider: ManualEyeProvider
    let arkitEyeProvider: ARKitFaceEyeProvider
    let posePredictor: PosePredictor
    let phoropterSession = PhoropterSession()
    public let treeContent = ChristmasTreeContent()
    private let musicBox = MusicBoxSynthesizer()
    private let userDefaults: UserDefaults

    @Published public var theme: TreeTheme {
        didSet {
            userDefaults.set(theme.rawValue, forKey: PreferenceKey.theme)
            treeContent.theme = theme
            noteUserInteraction()
        }
    }

    @Published public var lightingMode: TreeLightingMode {
        didSet {
            userDefaults.set(lightingMode.rawValue, forKey: PreferenceKey.lightingMode)
            treeContent.lightingMode = lightingMode
            noteUserInteraction()
        }
    }

    @Published public var look: StageLook {
        didSet {
            userDefaults.set(look.rawValue, forKey: PreferenceKey.look)
            noteUserInteraction()
        }
    }

    @Published public var snowEnabled: Bool {
        didSet {
            userDefaults.set(snowEnabled, forKey: PreferenceKey.snowEnabled)
            treeContent.showSnow = snowEnabled
            noteUserInteraction()
        }
    }

    @Published public var greetingEnabled: Bool {
        didSet {
            userDefaults.set(greetingEnabled, forKey: PreferenceKey.greetingEnabled)
            treeContent.showGreeting = greetingEnabled
            noteUserInteraction()
        }
    }

    @Published public var greetingTitle: String {
        didSet {
            userDefaults.set(greetingTitle, forKey: PreferenceKey.greetingTitle)
            treeContent.greetingTitle = greetingTitle
        }
    }

    @Published public var greetingSubtitle: String {
        didSet {
            userDefaults.set(greetingSubtitle, forKey: PreferenceKey.greetingSubtitle)
            treeContent.greetingSubtitle = greetingSubtitle
        }
    }

    @Published public var autoSpinEnabled: Bool {
        didSet {
            userDefaults.set(autoSpinEnabled, forKey: PreferenceKey.autoSpinEnabled)
            syncTreeAutoSpinState()
            noteUserInteraction()
        }
    }

    @Published public var musicEnabled: Bool = false {
        didSet {
            syncMusicBoxPlayback()
            noteUserInteraction()
        }
    }

    @Published public var pureDisplayMode: Bool = false {
        didSet {
            updateHUDAutoHideForModalState()
        }
    }

    @Published public var showGreetingEditor: Bool = false {
        didSet {
            updateHUDAutoHideForModalState()
        }
    }

    @Published public var showDiagnostics: Bool = false {
        didSet {
            updateHUDAutoHideForModalState()
        }
    }

    @Published public var isPhoropterActive: Bool = false {
        didSet {
            updateHUDAutoHideForModalState()
        }
    }

    @Published var trackingMode: TrackingMode = .manual
    @Published public var stageScale: Float = 1.0
    @Published public private(set) var isHUDAutoHidden: Bool = false
    @Published public var isPostureOverlayDismissed: Bool = false
    @Published public var isScenePaused: Bool = false
    @Published public private(set) var isCameraActive: Bool = false
    @Published public private(set) var cameraAccessDenied: Bool = false

    @Published public var rawHingeAngleDegrees: Float = 119.0
    @Published private(set) var stageGeometry: FoldedStageGeometry = FoldedStageGeometry()
    @Published private(set) var telemetry: TrackingTelemetry = TrackingTelemetry()
    @Published public private(set) var rendererStartupError: String?
    @Published public private(set) var trackingStatusMessage: String?

    @Published public private(set) var eyeExamDistanceCm: Float = 44.0
    @Published public private(set) var eyeExamBackendShortLabel: String = "Manual"
    @Published public private(set) var eyeExamDiagnosticsLine: String = ""

    static let motionDeliveryQueue: OperationQueue = .main
    static let hingeFlutterDeadbandDegrees: Float = 0.6
    private let motionManager = CMMotionManager()
    private let hudAutoHideIntervalNanoseconds: UInt64
    private var hasReceivedSystemHingeAngle: Bool = false
    private var isUserDraggingTurntable: Bool = false
    private var snapEyeOnNextFrame: Bool = false

    private var lastReservedRegions = ReservedRegionsSnapshot()
    private var latestGravity: SIMD3<Float>?
    private var animationTime: Float = 0.0
    private var lastFrameTargetTimestamp: CFTimeInterval?
    private var smoothedDisplayFPS: Double = 60.0
    private var lastTelemetryPublishTime: CFTimeInterval = 0.0
    private var lastEyeExamTelemetryPublishTime: CFTimeInterval = 0.0
    private var trackingStatusDismissTask: Task<Void, Never>?
    private var hudAutoHideTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    var activeRenderCalibration: CalibrationSettings {
        isPhoropterActive ? phoropterSession.previewSettings() : calibrationStore.settings
    }

    var activeStageAnchorMeters: SIMD3<Float> {
        SIMD3<Float>(0.0, 0.030, stageGeometry.stagePivot.z)
    }

    public var effectiveHingeAngleDegrees: Float {
        let settings = activeRenderCalibration
        if settings.manualFoldOverride {
            let baseAngle = Float(settings.manualHingeAngleDegrees)
            return min(
                max(baseAngle + settings.hingeAngleOffsetDegrees, FoldedStageGeometry.minimumActiveHingeAngleDegrees),
                180.0
            )
        }
        if rawHingeAngleDegrees < FoldedStageGeometry.closedCoverThresholdDegrees {
            return FoldedStageGeometry.closedCoverPreviewAngleDegrees
        }
        return min(
            max(rawHingeAngleDegrees + settings.hingeAngleOffsetDegrees, FoldedStageGeometry.minimumActiveHingeAngleDegrees),
            180.0
        )
    }

    public init(
        userDefaults: UserDefaults = .standard,
        hudAutoHideIntervalSeconds: TimeInterval = 6.0
    ) {
        self.userDefaults = userDefaults
        let clampedAutoHide = max(hudAutoHideIntervalSeconds, 0.02)
        self.hudAutoHideIntervalNanoseconds = UInt64(clampedAutoHide * 1_000_000_000)

        let savedTheme = userDefaults.string(forKey: PreferenceKey.theme).flatMap(TreeTheme.init(rawValue:)) ?? .classic
        let savedLighting = userDefaults.string(forKey: PreferenceKey.lightingMode).flatMap(TreeLightingMode.init(rawValue:)) ?? .twinkle
        let savedLook = userDefaults.string(forKey: PreferenceKey.look).flatMap(StageLook.init(rawValue:)) ?? .solid
        let savedSnow = userDefaults.object(forKey: PreferenceKey.snowEnabled) as? Bool ?? true
        let savedGreeting = userDefaults.object(forKey: PreferenceKey.greetingEnabled) as? Bool ?? true
        let savedTitle = userDefaults.string(forKey: PreferenceKey.greetingTitle) ?? "Merry Christmas"
        let savedSubtitle = userDefaults.string(forKey: PreferenceKey.greetingSubtitle) ?? "2026"
        let savedAutoSpin = userDefaults.object(forKey: PreferenceKey.autoSpinEnabled) as? Bool ?? true

        self.theme = savedTheme
        self.lightingMode = savedLighting
        self.look = savedLook
        self.snowEnabled = savedSnow
        self.greetingEnabled = savedGreeting
        self.greetingTitle = savedTitle
        self.greetingSubtitle = savedSubtitle
        self.autoSpinEnabled = savedAutoSpin

        let metalDevice = MTLCreateSystemDefaultDevice()
        self.device = metalDevice
        if let metalDevice {
            do {
                self.renderer = try StageRenderer(device: metalDevice)
                self.rendererStartupError = nil
            } catch {
                self.renderer = nil
                self.rendererStartupError = error.localizedDescription
            }
        } else {
            self.renderer = nil
            self.rendererStartupError = "Metal GPU device is unavailable on this device."
        }

        let store = CalibrationStore(userDefaults: userDefaults)
        self.calibrationStore = store
        self.manualEyeProvider = ManualEyeProvider(initialEyeMeters: store.settings.manualEyeMeters)
        self.arkitEyeProvider = ARKitFaceEyeProvider()
        self.posePredictor = PosePredictor()

        if ARKitFaceEyeProvider.isLiveTrackingCapable {
            self.trackingMode = .live
        } else {
            self.trackingMode = .manual
        }

        syncTreePreferencesToContent()
        syncGeometryFromState()
        configureBindings()
        syncLiveDiagnosticsSnapshot()
    }

    private func syncTreePreferencesToContent() {
        treeContent.theme = theme
        treeContent.lightingMode = lightingMode
        treeContent.showSnow = snowEnabled
        treeContent.showGreeting = greetingEnabled
        treeContent.greetingTitle = greetingTitle
        treeContent.greetingSubtitle = greetingSubtitle
        treeContent.stageScale = stageScale
        syncTreeAutoSpinState()
    }

    private func syncTreeAutoSpinState() {
        treeContent.turntableAutoSpin = autoSpinEnabled && !isUserDraggingTurntable && !isScenePaused
    }

    private func syncMusicBoxPlayback() {
        let shouldPlay = musicEnabled && !isScenePaused
        musicBox.setEnabled(shouldPlay)
    }

    private func configureBindings() {
        calibrationStore.objectWillChange
            .sink { [weak self] _ in
                guard let self else { return }
                self.objectWillChange.send()
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.syncGeometryFromState()
                    if !self.calibrationStore.settings.autoHideControls {
                        self.cancelHUDAutoHideAndWake()
                    } else if self.isHUDAutoHideAllowed && self.hudAutoHideTask == nil && !self.isHUDAutoHidden {
                        self.scheduleHUDAutoHide()
                    }
                }
            }
            .store(in: &cancellables)

        phoropterSession.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        arkitEyeProvider.$cameraAccessDenied
            .sink { [weak self] denied in
                guard let self else { return }
                self.cameraAccessDenied = denied
                if denied && self.trackingMode == .live {
                    self.showTrackingStatusMessage("摄像头权限未开启，已切换为手动视角")
                    self.setTrackingMode(.manual)
                }
            }
            .store(in: &cancellables)

        arkitEyeProvider.onCameraActiveChanged = { [weak self] active in
            self?.isCameraActive = active
        }
    }

    public func applyFoldOverrideIfNeeded() {
        let settings = activeRenderCalibration
        var updatedGeometry = stageGeometry
        updatedGeometry.manualFoldOverride = settings.manualFoldOverride
        if settings.manualFoldOverride {
            let manualAngle = min(
                max(Float(settings.manualHingeAngleDegrees) + settings.hingeAngleOffsetDegrees, FoldedStageGeometry.minimumActiveHingeAngleDegrees),
                180.0
            )
            let manualSplit = min(max(Float(settings.manualSplitFraction), 0.25), 0.75)
            updatedGeometry.hingeAngleDegrees = manualAngle
            updatedGeometry.splitFraction = manualSplit
            updatedGeometry.posture = .valid
        }
        if updatedGeometry != stageGeometry {
            stageGeometry = updatedGeometry
        }
        arkitEyeProvider.updateContext(geometry: stageGeometry, calibration: settings)
    }

    private func syncGeometryFromState() {
        let settings = activeRenderCalibration
        var updatedGeometry = stageGeometry
        updatedGeometry.manualFoldOverride = settings.manualFoldOverride
        updatedGeometry.panelScale = settings.panelScale
        updatedGeometry.creaseModel = settings.creaseModel
        updatedGeometry.backWallMode = settings.backWallMode

        if settings.manualFoldOverride {
            let manualAngle = min(
                max(Float(settings.manualHingeAngleDegrees) + settings.hingeAngleOffsetDegrees, FoldedStageGeometry.minimumActiveHingeAngleDegrees),
                180.0
            )
            let manualSplit = min(max(Float(settings.manualSplitFraction), 0.25), 0.75)
            updatedGeometry.hingeAngleDegrees = manualAngle
            updatedGeometry.splitFraction = manualSplit
            updatedGeometry.update(regions: lastReservedRegions, gravity: latestGravity)
            updatedGeometry.hingeAngleDegrees = manualAngle
            updatedGeometry.splitFraction = manualSplit
            updatedGeometry.posture = .valid
        } else {
            if rawHingeAngleDegrees < FoldedStageGeometry.closedCoverThresholdDegrees {
                updatedGeometry.hingeAngleDegrees = rawHingeAngleDegrees
            } else {
                updatedGeometry.hingeAngleDegrees = effectiveHingeAngleDegrees
            }
            if lastReservedRegions.divisionInsetRect == nil {
                updatedGeometry.splitFraction = 0.5
            }
            updatedGeometry.update(regions: lastReservedRegions, gravity: latestGravity)
        }

        if updatedGeometry != stageGeometry {
            let previousPosture = stageGeometry.posture
            stageGeometry = updatedGeometry
            if updatedGeometry.posture != previousPosture && updatedGeometry.posture == .valid {
                isPostureOverlayDismissed = false
            }
        }

        arkitEyeProvider.updateContext(geometry: stageGeometry, calibration: settings)
    }

    // MARK: - Scene Lifecycle

    public func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            isScenePaused = false
            UIApplication.shared.isIdleTimerDisabled = true
            syncTreeAutoSpinState()
            startMotionUpdates()
            resumeActiveTrackingProviderIfNeeded()
            syncMusicBoxPlayback()
            noteUserInteraction()
            syncLiveDiagnosticsSnapshot()
        case .inactive:
            isScenePaused = true
            UIApplication.shared.isIdleTimerDisabled = false
            syncTreeAutoSpinState()
            cancelHUDAutoHideAndWake()
            stopMotionUpdates()
            musicBox.stop()
            manualEyeProvider.stop()
            syncLiveDiagnosticsSnapshot()
        case .background:
            isScenePaused = true
            UIApplication.shared.isIdleTimerDisabled = false
            syncTreeAutoSpinState()
            cancelHUDAutoHideAndWake()
            stopMotionUpdates()
            musicBox.stop()
            arkitEyeProvider.stop()
            manualEyeProvider.stop()
            syncLiveDiagnosticsSnapshot()
        @unknown default:
            isScenePaused = true
            UIApplication.shared.isIdleTimerDisabled = false
            syncTreeAutoSpinState()
            stopMotionUpdates()
            musicBox.stop()
            arkitEyeProvider.stop()
            manualEyeProvider.stop()
            syncLiveDiagnosticsSnapshot()
        }
    }

    private func resumeActiveTrackingProviderIfNeeded() {
        switch trackingMode {
        case .live:
            arkitEyeProvider.updateContext(geometry: stageGeometry, calibration: activeRenderCalibration)
            if !arkitEyeProvider.isActive && !arkitEyeProvider.isAwaitingCameraPermission {
                startActiveTrackingProvider()
            }
        case .manual:
            startActiveTrackingProvider()
        }
    }

    private func startActiveTrackingProvider() {
        switch trackingMode {
        case .live:
            manualEyeProvider.stop()
            arkitEyeProvider.updateContext(geometry: stageGeometry, calibration: activeRenderCalibration)
            if ARKitFaceEyeProvider.isLiveTrackingCapable {
                arkitEyeProvider.start()
            } else {
                showTrackingStatusMessage("当前设备不支持实时相机追踪，已切至手动视角")
                trackingMode = .manual
                manualEyeProvider.start()
            }
        case .manual:
            arkitEyeProvider.stop()
            manualEyeProvider.setManualPositionMeters(calibrationStore.settings.manualEyeMeters)
            manualEyeProvider.start()
        }
        syncLiveDiagnosticsSnapshot()
    }

    func syncLiveDiagnosticsSnapshot(_ overrideDiagnostics: LiveTrackingDiagnostics? = nil) {
        let diagnostics = overrideDiagnostics ?? arkitEyeProvider.liveDiagnostics
        posePredictor.mergeLiveDiagnostics(diagnostics)
        telemetry = posePredictor.telemetry
    }

    private func showTrackingStatusMessage(_ message: String) {
        trackingStatusMessage = message
        trackingStatusDismissTask?.cancel()
        trackingStatusDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.trackingStatusMessage == message {
                self.trackingStatusMessage = nil
            }
        }
    }

    nonisolated static func makeDeviceMotionHandler(
        onGravity: @escaping @MainActor @Sendable (SIMD3<Float>) -> Void
    ) -> CMDeviceMotionHandler {
        return { motion, error in
            guard error == nil, let motion else { return }
            let gravityVec = SIMD3<Float>(
                Float(motion.gravity.x),
                Float(motion.gravity.y),
                Float(motion.gravity.z)
            )
            guard gravityVec.x.isFinite, gravityVec.y.isFinite, gravityVec.z.isFinite else { return }
            Task { @MainActor in
                onGravity(gravityVec)
            }
        }
    }

    private func startMotionUpdates() {
        guard motionManager.isDeviceMotionAvailable, !motionManager.isDeviceMotionActive else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
        let handler = Self.makeDeviceMotionHandler { [weak self] gravity in
            guard let self else { return }
            self.latestGravity = gravity
            self.syncGeometryFromState()
        }
        motionManager.startDeviceMotionUpdates(to: Self.motionDeliveryQueue, withHandler: handler)
    }

    private func stopMotionUpdates() {
        if motionManager.isDeviceMotionActive {
            motionManager.stopDeviceMotionUpdates()
        }
    }

    // MARK: - 120 Hz Metal Render Loop

    func handleRenderFrame(
        drawable: CAMetalDrawable,
        targetTimestamp: CFTimeInterval,
        targetPresentationTimestamp: CFTimeInterval
    ) {
        guard let device, let renderer else { return }

        let deltaTime: Float
        if let previous = lastFrameTargetTimestamp {
            let rawDelta = targetTimestamp - previous
            if rawDelta > 0.0005 && rawDelta < 0.25 {
                let instantFPS = 1.0 / rawDelta
                smoothedDisplayFPS = smoothedDisplayFPS * 0.90 + instantFPS * 0.10
            }
            deltaTime = Float(min(max(rawDelta, 1.0 / 240.0), 0.05))
        } else {
            deltaTime = 1.0 / 60.0
        }
        lastFrameTargetTimestamp = targetTimestamp
        animationTime += deltaTime

        let settings = activeRenderCalibration
        let shouldSnapEye = snapEyeOnNextFrame
        snapEyeOnNextFrame = false

        let isLive = (trackingMode == .live)
        let activeSample: EyeSample? = isLive ? arkitEyeProvider.latestSample : manualEyeProvider.latestSample
        let eyeStagePos = posePredictor.evaluateEyePosition(
            sample: activeSample,
            manualFallback: manualEyeProvider.currentEyeMeters,
            targetPresentationTimestamp: targetPresentationTimestamp,
            geometry: stageGeometry,
            calibration: settings,
            isLiveMode: isLive,
            snapImmediately: shouldSnapEye
        )
        posePredictor.mergeLiveDiagnostics(arkitEyeProvider.liveDiagnostics)

        let anchorStagePos = activeStageAnchorMeters
        let stageAnchorOffset = PosePredictor.computeStageAnchorOffset(
            eyeStagePos: eyeStagePos,
            anchorStagePos: anchorStagePos,
            geometry: stageGeometry,
            calibration: settings
        )

        treeContent.currentEyeStagePosition = eyeStagePos - stageAnchorOffset
        treeContent.turntableAutoSpin = autoSpinEnabled && !isUserDraggingTurntable && !isScenePaused
        treeContent.rebuildGeometryIfNeeded(device: device, geometry: stageGeometry)
        treeContent.update(
            time: animationTime,
            dt: deltaTime,
            geometry: stageGeometry,
            calibration: settings,
            look: look
        )

        if isPhoropterActive {
            updateEyeExamLiveTelemetryIfNeeded(
                eyeStagePos: eyeStagePos,
                anchorStagePos: anchorStagePos,
                stageAnchorOffset: stageAnchorOffset,
                timestamp: targetTimestamp
            )
        }

        let currentDisplayFPS = smoothedDisplayFPS
        renderer.render(
            drawable: drawable,
            geometry: stageGeometry,
            eyeStagePos: eyeStagePos,
            look: look,
            content: treeContent,
            calibration: settings,
            time: animationTime,
            dt: deltaTime,
            stageAnchorOffset: stageAnchorOffset,
            accentColor: theme.accentLinearRGB,
            hologramTint: theme.hologramTintRGB
        ) { [weak self] presentedTime in
            Task { @MainActor [weak self] in
                self?.recordGlassPresentation(
                    frameTimestamp: targetTimestamp,
                    presentedTime: presentedTime,
                    displayFPS: currentDisplayFPS
                )
            }
        }
    }

    private func recordGlassPresentation(
        frameTimestamp: CFTimeInterval,
        presentedTime: CFTimeInterval,
        displayFPS: Double
    ) {
        posePredictor.recordGlassPresentation(
            frameTimestamp: frameTimestamp,
            presentedTime: presentedTime,
            displayFPS: displayFPS
        )
        let now = CACurrentMediaTime()
        if now - lastTelemetryPublishTime >= 0.10 {
            lastTelemetryPublishTime = now
            telemetry = posePredictor.telemetry
        }
    }

    // MARK: - Hardware Hinge & Reserved Regions

    public func handleSystemHingeAngle(degrees: Float) {
        guard degrees.isFinite else { return }
        let clamped = min(max(degrees, 0.0), 180.0)
        let wasClosed = rawHingeAngleDegrees < FoldedStageGeometry.closedCoverThresholdDegrees
        let willBeClosed = clamped < FoldedStageGeometry.closedCoverThresholdDegrees
        let isFirstSystemReading = !hasReceivedSystemHingeAngle
        let crossesClosedThreshold = (wasClosed != willBeClosed)
        let exceedsDeadband = abs(clamped - rawHingeAngleDegrees) >= Self.hingeFlutterDeadbandDegrees

        guard isFirstSystemReading || crossesClosedThreshold || exceedsDeadband else { return }

        hasReceivedSystemHingeAngle = true
        rawHingeAngleDegrees = clamped
        guard !activeRenderCalibration.manualFoldOverride else {
            applyFoldOverrideIfNeeded()
            return
        }
        syncGeometryFromState()
    }

    public func setRawHingeAngleDegrees(_ degrees: Float) {
        guard degrees.isFinite else { return }
        rawHingeAngleDegrees = min(max(degrees, 0.0), 180.0)
        syncGeometryFromState()
    }

    func handleReservedRegionsChanged(_ snapshot: ReservedRegionsSnapshot) {
        lastReservedRegions = snapshot
        syncGeometryFromState()
    }

    // MARK: - Floor-Half Gestures

    func handleFloorDrag(point: SIMD2<Float>, delta: SIMD2<Float>, phase: DragPhase) {
        noteUserInteraction()
        if phase == .began {
            isUserDraggingTurntable = true
            syncTreeAutoSpinState()
        }

        let context = StageInteractionContext(
            geometry: stageGeometry,
            normalizedFloorPoint: point,
            normalizedFloorDelta: delta,
            phase: phase
        )
        let handled = treeContent.handleFloorDrag(context)
        if !handled && phase == .changed {
            treeContent.adjustTurntableYaw(deltaRadians: delta.x * 5.2)
        }

        if phase == .ended {
            isUserDraggingTurntable = false
            syncTreeAutoSpinState()
        }
    }

    func handleFloorPinch(scale: Float) {
        noteUserInteraction()
        guard scale.isFinite, scale > 0.05 else { return }
        treeContent.adjustStageScale(factor: scale)
        let syncedScale = treeContent.stageScale
        if abs(syncedScale - stageScale) > 1e-4 {
            stageScale = syncedScale
        }
    }

    public func handleFloorDoubleTap() {
        guard !isPhoropterActive else { return }
        resetTurntableAndScale()
        showTrackingStatusMessage("已重置视角与大小")
    }

    public func handleFloorSingleTap() {
        if pureDisplayMode {
            exitPureDisplayMode()
        } else {
            noteUserInteraction()
        }
    }

    public func setStageScale(_ scale: Float) {
        noteUserInteraction()
        guard scale.isFinite else { return }
        let clamped = min(max(scale, 0.55), 1.45)
        if abs(clamped - stageScale) > 1e-4 {
            stageScale = clamped
        }
        treeContent.stageScale = clamped
    }

    public func resetTurntableAndScale() {
        noteUserInteraction()
        treeContent.resetTurntable()
        stageScale = treeContent.stageScale
    }

    // MARK: - Everyday Tree Controls

    public func toggleLook() {
        look = (look == .hologram) ? .solid : .hologram
    }

    public func cycleTheme() {
        let themes = TreeTheme.allCases
        guard let currentIndex = themes.firstIndex(of: theme) else {
            theme = .classic
            return
        }
        theme = themes[(currentIndex + 1) % themes.count]
    }

    public func cycleLightingMode() {
        let modes = TreeLightingMode.allCases
        guard let currentIndex = modes.firstIndex(of: lightingMode) else {
            lightingMode = .twinkle
            return
        }
        lightingMode = modes[(currentIndex + 1) % modes.count]
    }

    public func toggleSnow() {
        snowEnabled.toggle()
    }

    public func toggleGreeting() {
        greetingEnabled.toggle()
    }

    public func applyGreetingTemplate(title: String, subtitle: String) {
        greetingTitle = title
        greetingSubtitle = subtitle
        greetingEnabled = true
    }

    public func toggleMusic() {
        musicEnabled.toggle()
    }

    public func enterPureDisplayMode() {
        withAnimation(.easeInOut(duration: 0.24)) {
            pureDisplayMode = true
        }
    }

    public func exitPureDisplayMode() {
        withAnimation(.easeOut(duration: 0.24)) {
            pureDisplayMode = false
        }
        noteUserInteraction()
    }

    func toggleTrackingMode() {
        let next: TrackingMode = (trackingMode == .live) ? .manual : .live
        setTrackingMode(next)
    }

    func setTrackingMode(_ mode: TrackingMode) {
        if mode == .live {
            if !ARKitFaceEyeProvider.isLiveTrackingCapable {
                showTrackingStatusMessage("模拟器不支持实时相机追踪")
                trackingMode = .manual
                startActiveTrackingProvider()
                return
            }
            #if os(iOS) && !targetEnvironment(simulator)
            let authStatus = AVCaptureDevice.authorizationStatus(for: .video)
            if authStatus == .authorized || authStatus == .notDetermined {
                cameraAccessDenied = false
            } else {
                cameraAccessDenied = true
            }
            #endif
            if cameraAccessDenied {
                showTrackingStatusMessage("请在系统设置中开启摄像头权限")
                trackingMode = .manual
                startActiveTrackingProvider()
                return
            }
            trackingStatusMessage = nil
        }
        trackingMode = mode
        if !isScenePaused {
            startActiveTrackingProvider()
        }
        noteUserInteraction()
    }

    // MARK: - Auto-Hiding Right-Edge Zoom Slider

    var isHUDAutoHideAllowed: Bool {
        calibrationStore.settings.autoHideControls
            && !isPhoropterActive
            && !showDiagnostics
            && !showGreetingEditor
            && !pureDisplayMode
            && !isScenePaused
    }

    public func noteUserInteraction() {
        if isHUDAutoHidden {
            withAnimation(.easeOut(duration: 0.25)) {
                isHUDAutoHidden = false
            }
        }
        if isHUDAutoHideAllowed {
            scheduleHUDAutoHide()
        } else {
            hudAutoHideTask?.cancel()
            hudAutoHideTask = nil
        }
    }

    private func scheduleHUDAutoHide() {
        hudAutoHideTask?.cancel()
        let delayNs = hudAutoHideIntervalNanoseconds
        hudAutoHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard let self, !Task.isCancelled else { return }
            guard self.isHUDAutoHideAllowed else { return }
            withAnimation(.easeInOut(duration: 0.35)) {
                self.isHUDAutoHidden = true
            }
        }
    }

    private func cancelHUDAutoHideAndWake() {
        hudAutoHideTask?.cancel()
        hudAutoHideTask = nil
        if isHUDAutoHidden {
            withAnimation(.easeOut(duration: 0.25)) {
                isHUDAutoHidden = false
            }
        }
    }

    private func updateHUDAutoHideForModalState() {
        if isPhoropterActive || showDiagnostics || showGreetingEditor || pureDisplayMode {
            cancelHUDAutoHideAndWake()
        } else {
            noteUserInteraction()
        }
    }

    // MARK: - Optometrist Eye Exam (Phoropter Calibration)

    func updateEyeExamLiveTelemetryIfNeeded(
        eyeStagePos: SIMD3<Float>,
        anchorStagePos: SIMD3<Float>,
        stageAnchorOffset: SIMD3<Float>,
        timestamp: CFTimeInterval,
        forcePublish: Bool = false
    ) {
        if !forcePublish && (timestamp - lastEyeExamTelemetryPublishTime < 0.055) {
            return
        }
        lastEyeExamTelemetryPublishTime = timestamp

        let worldTarget = anchorStagePos + stageAnchorOffset
        let drift = PosePredictor.projectedWallDriftMeters(
            eyeStagePos: eyeStagePos,
            worldTargetPos: worldTarget,
            geometry: stageGeometry
        )
        let headXMm = eyeStagePos.x * 1000.0
        let driftXMm = drift.x * 1000.0
        phoropterSession.ingestLiveTelemetry(headXMm: headXMm, driftXMm: driftXMm)

        let rawDistCm = simd_length(eyeStagePos - worldTarget) * 100.0
        let distCm = rawDistCm.isFinite ? min(max(rawDistCm, 5.0), 250.0) : 44.0
        if abs(eyeExamDistanceCm - distCm) >= 0.4 || forcePublish {
            eyeExamDistanceCm = distCm
        }

        let shortBackend = resolveShortTrackingBackendLabel()
        if eyeExamBackendShortLabel != shortBackend {
            eyeExamBackendShortLabel = shortBackend
        }

        let diagLine = String(format: "%@ · %.0fcm · 偏移 %+.1fmm", shortBackend, distCm, driftXMm)
        if eyeExamDiagnosticsLine != diagLine {
            eyeExamDiagnosticsLine = diagLine
        }
    }

    private func resolveShortTrackingBackendLabel() -> String {
        if trackingMode == .manual {
            return "手动"
        }
        let backend = posePredictor.telemetry.trackingBackend.lowercased()
        if backend.contains("vision") {
            return "Vision"
        }
        if backend.contains("arkit") {
            return "ARKit"
        }
        return isCameraActive ? "实时" : "手动"
    }

    func startEyeExam(initialTab: EyeExamTab = .guided) {
        let baselineRaw: SIMD3<Float>? = (telemetry.isFaceTracked || simd_length(telemetry.rawCameraEyeMm) > 1.0)
            ? telemetry.rawCameraEyeMm
            : nil
        phoropterSession.begin(
            from: calibrationStore.settings,
            baselineRawCamMm: baselineRaw,
            initialTab: initialTab
        )
        lastEyeExamTelemetryPublishTime = 0

        if ARKitFaceEyeProvider.isLiveTrackingCapable && !cameraAccessDenied && trackingMode != .live {
            setTrackingMode(.live)
        }

        eyeExamBackendShortLabel = resolveShortTrackingBackendLabel()
        pureDisplayMode = false
        showDiagnostics = false
        showGreetingEditor = false
        cancelHUDAutoHideAndWake()
        isPhoropterActive = true
        snapEyeOnNextFrame = true
        syncGeometryFromState()
    }

    func setPhoropterTab(_ tab: EyeExamTab) {
        phoropterSession.activeTab = tab
        if tab != .guided {
            phoropterSession.autoFlipEnabled = false
        }
        if phoropterSession.activeLens == .original {
            phoropterSession.selectLens(.lens1)
        }
        snapEyeOnNextFrame = true
        syncGeometryFromState()
        noteUserInteraction()
    }

    func jumpToPhoropterStage(_ stage: PhoropterStage) {
        phoropterSession.jumpToStage(stage)
        snapEyeOnNextFrame = true
        syncGeometryFromState()
        noteUserInteraction()
    }

    func selectPhoropterLens(_ lens: PhoropterLens) {
        phoropterSession.selectLens(lens)
        if phoropterSession.stage == .seatedMode && phoropterSession.previewSettings().autoCenterSeated {
            posePredictor.recenterAutoCenter()
        }
        snapEyeOnNextFrame = true
        syncGeometryFromState()
    }

    func togglePhoropterLens() {
        phoropterSession.toggleLens()
        if phoropterSession.stage == .seatedMode && phoropterSession.previewSettings().autoCenterSeated {
            posePredictor.recenterAutoCenter()
        }
        snapEyeOnNextFrame = true
        syncGeometryFromState()
    }

    func choosePhoropterOption(_ choice: PhoropterChoice) {
        let stageBefore = phoropterSession.stage
        phoropterSession.choose(choice)
        if (stageBefore == .seatedMode && phoropterSession.workingSettings.autoCenterSeated)
            || phoropterSession.isComplete
        {
            posePredictor.recenterAutoCenter()
        }
        snapEyeOnNextFrame = true
        syncGeometryFromState()
    }

    func undoPhoropterStep() {
        phoropterSession.undo()
        snapEyeOnNextFrame = true
        syncGeometryFromState()
    }

    func skipPhoropterStage() {
        phoropterSession.skipStage()
        snapEyeOnNextFrame = true
        syncGeometryFromState()
    }

    func beginPhoropterSliderEdit() {
        phoropterSession.beginSliderEdit()
        noteUserInteraction()
    }

    func endPhoropterSliderEdit() {
        phoropterSession.endSliderEdit()
        noteUserInteraction()
    }

    private func finishPhoropterLiveMutation() {
        if phoropterSession.activeLens == .original {
            phoropterSession.selectLens(.lens1)
        }
        snapEyeOnNextFrame = true
        syncGeometryFromState()
        noteUserInteraction()
    }

    func setPhoropterCenterLockStrength(_ value: Float) {
        phoropterSession.setCenterLockStrength(value)
        finishPhoropterLiveMutation()
    }

    func setPhoropterStageDepthOffsetMeters(_ meters: Float) {
        phoropterSession.setStageDepthOffsetMeters(meters)
        finishPhoropterLiveMutation()
    }

    func setPhoropterParallaxGainX(_ value: Float) {
        phoropterSession.setParallaxGainX(value)
        finishPhoropterLiveMutation()
    }

    func setPhoropterParallaxGainY(_ value: Float) {
        phoropterSession.setParallaxGainY(value)
        finishPhoropterLiveMutation()
    }

    func setPhoropterLinkParallaxXY(_ linked: Bool) {
        phoropterSession.setLinkParallaxXY(linked)
        finishPhoropterLiveMutation()
    }

    func setPhoropterRadialDepthScale(_ value: Float) {
        phoropterSession.setRadialDepthScale(value)
        finishPhoropterLiveMutation()
    }

    func setPhoropterFlipHorizontal(_ flipped: Bool) {
        phoropterSession.setFlipHorizontal(flipped)
        finishPhoropterLiveMutation()
    }

    func setPhoropterAutoCenterSeated(_ enabled: Bool) {
        phoropterSession.setAutoCenterSeated(enabled)
        if enabled {
            posePredictor.recenterAutoCenter()
        }
        finishPhoropterLiveMutation()
    }

    func setPhoropterCameraPitchDegrees(_ degrees: Float) {
        phoropterSession.setCameraPitchDegrees(degrees)
        finishPhoropterLiveMutation()
    }

    func setPhoropterCameraYawDegrees(_ degrees: Float) {
        phoropterSession.setCameraYawDegrees(degrees)
        finishPhoropterLiveMutation()
    }

    func setPhoropterHorizontalOffsetMeters(_ meters: Float) {
        phoropterSession.setHorizontalOffsetMeters(meters)
        finishPhoropterLiveMutation()
    }

    func setPhoropterHingeOffsetDegrees(_ degrees: Float) {
        phoropterSession.setHingeOffsetDegrees(degrees)
        finishPhoropterLiveMutation()
    }

    func setPhoropterBackWallMode(_ mode: BackWallMode) {
        phoropterSession.setBackWallMode(mode)
        finishPhoropterLiveMutation()
    }

    func setPhoropterShowExamReticle(_ show: Bool) {
        phoropterSession.setShowExamReticle(show)
        noteUserInteraction()
    }

    func applyPhoropterPreset(_ preset: CalibrationPreset) {
        phoropterSession.applyPreset(
            preset,
            anchorStagePos: activeStageAnchorMeters,
            geometry: stageGeometry
        )
        if phoropterSession.workingSettings.autoCenterSeated {
            posePredictor.recenterAutoCenter()
        }
        phoropterSession.resetSwayRecording()
        finishPhoropterLiveMutation()
    }

    func autoPinZeroParallaxDepth() {
        phoropterSession.autoPinToZeroParallaxDepth(
            anchorStagePos: activeStageAnchorMeters,
            geometry: stageGeometry
        )
        phoropterSession.resetSwayRecording()
        finishPhoropterLiveMutation()
    }

    func toggleSwayRecording() {
        noteUserInteraction()
        if phoropterSession.isRecordingSway {
            phoropterSession.stopSwayRecording()
        } else {
            phoropterSession.startSwayRecording()
        }
    }

    func recenterFromEyeExam() {
        recenterNow()
        phoropterSession.resetSwayRecording()
    }

    func currentFullEyeExamReport() -> String {
        phoropterSession.exportFullDiagnosticReport(
            winningStageMm: telemetry.activeEyeStageMm,
            hingeDegrees: effectiveHingeAngleDegrees,
            backend: eyeExamBackendShortLabel,
            eyeDistanceCm: eyeExamDistanceCm
        )
    }

    func applyPhoropterAndDismiss() {
        phoropterSession.stopSwayRecording()
        calibrationStore.settings = phoropterSession.workingSettings
        posePredictor.recenterAutoCenter()
        isPhoropterActive = false
        snapEyeOnNextFrame = true
        syncGeometryFromState()
        noteUserInteraction()
    }

    func cancelEyeExam() {
        phoropterSession.stopSwayRecording()
        isPhoropterActive = false
        snapEyeOnNextFrame = true
        syncGeometryFromState()
        noteUserInteraction()
    }

    public func currentPrescriptionLine() -> String {
        if isPhoropterActive {
            return phoropterSession.prescriptionLine(
                winningStageMm: telemetry.activeEyeStageMm,
                hingeDegrees: effectiveHingeAngleDegrees
            )
        }
        let rawCam: SIMD3<Float>? = (telemetry.isFaceTracked || simd_length(telemetry.rawCameraEyeMm) > 1.0)
            ? telemetry.rawCameraEyeMm
            : nil
        return calibrationStore.exportPrescriptionLine(
            baselineRawCamMm: rawCam,
            winningStageMm: telemetry.activeEyeStageMm,
            hingeDegrees: effectiveHingeAngleDegrees
        )
    }

    public func recenterNow() {
        posePredictor.recenterAutoCenter()
        if !activeRenderCalibration.autoCenterSeated && telemetry.isFaceTracked {
            let currentStageX = telemetry.activeEyeStageMm.x / 1000.0
            if isPhoropterActive {
                if !phoropterSession.workingSettings.autoCenterSeated {
                    let adjusted = phoropterSession.workingSettings.cameraOffsetMeters.x - currentStageX
                    phoropterSession.setHorizontalOffsetMeters(adjusted)
                }
            } else {
                let adjusted = calibrationStore.settings.cameraOffsetMeters.x - currentStageX
                calibrationStore.settings.cameraOffsetMeters.x = min(max(adjusted, -0.16), 0.16)
            }
        }
        snapEyeOnNextFrame = true
        syncGeometryFromState()
        showTrackingStatusMessage("已重新居中对齐")
        noteUserInteraction()
    }

    // MARK: - Calibration & Manual Tripod Helpers

    public func setManualEyeAxisMeters(x axisX: Float? = nil, y axisY: Float? = nil, z axisZ: Float? = nil) {
        var position = calibrationStore.settings.manualEyeMeters
        if let axisX { position.x = axisX }
        if let axisY { position.y = axisY }
        if let axisZ { position.z = axisZ }
        calibrationStore.settings.manualEyeMeters = position
        manualEyeProvider.setManualPositionMeters(position)
    }

    public func resetManualViewpoint() {
        manualEyeProvider.resetToNeutral(geometry: stageGeometry)
        calibrationStore.settings.manualEyeMeters = manualEyeProvider.currentEyeMeters
    }

    public func resetAllCalibration() {
        calibrationStore.reset()
        manualEyeProvider.setManualPositionMeters(calibrationStore.settings.manualEyeMeters)
        posePredictor.reset()
        syncGeometryFromState()
    }

    public func exportDiagnosticsJSON() -> String {
        calibrationStore.exportJSON(telemetry: posePredictor.telemetry, geometry: stageGeometry)
    }
}
