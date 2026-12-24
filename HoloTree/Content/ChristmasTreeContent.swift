import CoreGraphics
import Foundation
import Metal
import simd

/// High-craft procedural 3D Christmas tree hero content for the folded iPhone Duo OLED stage.
/// Built in right-handed stage meters (`y = 0` at tabletop floor, default pivot `(0, 0, 0.031)`),
/// featuring 10 organic tiers of sculpted 3D pine frond lobes, lathe-turned stand, bark-fluted
/// trunk, double-helix catenary garlands, 46 metallic ornaments with gold caps, 116 self-emissive
/// fairy bulbs with 1:1 aligned additive halos, a faceted 8-point Star of Bethlehem with eye-facing
/// flare, 5 wrapped gifts with 4-loop ribbons, 220 cross-crease snowflakes, 44 ambient motes,
/// and a customizable floating 3D greeting card.
@MainActor
public final class ChristmasTreeContent: StageContent {

    // MARK: - Deterministic Layout Constants

    nonisolated private static let treeTierCount: Int = 10
    nonisolated private static let boughsPerTier: [Int] = [14, 13, 12, 11, 10, 10, 9, 8, 8, 7]
    nonisolated private static let ornamentsPerTier: [Int] = [8, 7, 7, 6, 5, 5, 4, 2, 2, 0]
    nonisolated private static let targetBulbCount: Int = 116
    nonisolated private static let targetSnowCount: Int = 220
    nonisolated private static let targetMoteCount: Int = 44

    nonisolated private static let defaultStagePivotZ: Float = 0.031
    nonisolated private static let baseBoundingRadiusXZ: Float = 0.0235
    nonisolated private static let starCenterLocalY: Float = 0.0604
    nonisolated private static let treeApexY: Float = 0.0645
    nonisolated private static let greetingBaseY: Float = 0.0690
    nonisolated private static let greetingBaseZ: Float = 0.0250
    nonisolated private static let autoSpinRadiansPerSecond: Float = 0.22
    nonisolated private static let manualDragPauseSeconds: Float = 4.0

    // MARK: - StageContent Identity & State

    public let id: String = "christmas-tree"
    public let title: String = "Christmas Tree"
    public let rootNode: StageNode = StageNode(
        name: "ChristmasTreeRoot",
        castsShadow: false,
        receivesReflection: false
    )

    public private(set) var glowCenterStageXZ: SIMD2<Float> = SIMD2<Float>(0, defaultStagePivotZ)
    public var glowRadiusMeters: Float {
        0.041 * min(max(stageScale, 0.55), 1.45)
    }
    public var accentColor: SIMD3<Float> {
        theme.accentLinearRGB
    }

    // MARK: - Public Interactive & Appearance API

    public var theme: TreeTheme = .classic {
        didSet {
            if theme != oldValue {
                needsGeometryRebuild = true
                needsGreetingRebuild = true
            }
        }
    }

    public var lightingMode: TreeLightingMode = .twinkle {
        didSet {
            if lightingMode != oldValue {
                applyLightingModeToMeshes()
            }
        }
    }

    public var showSnow: Bool = true {
        didSet {
            snowNode.isVisible = showSnow
        }
    }

    public var showGreeting: Bool = true {
        didSet {
            greetingBillboardNode.isVisible = showGreeting
        }
    }

    public var greetingTitle: String = "Merry Christmas" {
        didSet {
            if greetingTitle != oldValue {
                needsGreetingRebuild = true
            }
        }
    }

    public var greetingSubtitle: String = "2026" {
        didSet {
            if greetingSubtitle != oldValue {
                needsGreetingRebuild = true
            }
        }
    }

    public var turntableAutoSpin: Bool = true
    public var turntableYawRadians: Float = 0
    public var stageScale: Float = 1.0
    public var currentEyeStagePosition: SIMD3<Float> = SIMD3<Float>(0, 0.23, 0.42)

    // MARK: - Scene Graph Nodes

    private let turntableNode = StageNode(
        name: "TreeTurntablePivot",
        castsShadow: false,
        receivesReflection: false
    )
    private let standNode = StageNode(
        name: "TreeMetallicStand",
        castsShadow: true,
        receivesReflection: true,
        passTag: .opaque
    )
    private let trunkNode = StageNode(
        name: "TreeWoodTrunk",
        castsShadow: true,
        receivesReflection: true,
        passTag: .opaque
    )
    private let foliageNode = StageNode(
        name: "TreePineFoliage",
        castsShadow: true,
        receivesReflection: true,
        passTag: .opaque
    )
    private let garlandNode = StageNode(
        name: "TreeDoubleHelixGarland",
        castsShadow: true,
        receivesReflection: true,
        passTag: .opaque
    )
    private let ornamentsNode = StageNode(
        name: "TreeMetallicOrnaments",
        castsShadow: true,
        receivesReflection: true,
        passTag: .opaque
    )
    private let bulbsNode = StageNode(
        name: "TreeFairyBulbs",
        castsShadow: false,
        receivesReflection: true,
        passTag: .opaque
    )
    private let lightHalosNode = StageNode(
        name: "TreeFairyLightHalos",
        castsShadow: false,
        receivesReflection: false,
        passTag: .lightHalo
    )
    private let starNode = StageNode(
        name: "TreeTopStar",
        castsShadow: true,
        receivesReflection: true,
        passTag: .opaque
    )
    private let giftBoxesNode = StageNode(
        name: "TreeGiftBoxes",
        castsShadow: true,
        receivesReflection: true,
        passTag: .opaque
    )
    private let giftRibbonsNode = StageNode(
        name: "TreeGiftRibbons",
        castsShadow: true,
        receivesReflection: true,
        passTag: .opaque
    )

    // Stage-fixed / world-oriented sibling nodes under rootNode
    private let starFlareNode = StageNode(
        name: "TreeStarAdditiveFlare",
        castsShadow: false,
        receivesReflection: false,
        passTag: .translucent
    )
    private let snowNode = StageNode(
        name: "StageCrossCreaseSnow",
        castsShadow: false,
        receivesReflection: false,
        passTag: .snow
    )
    private let motesNode = StageNode(
        name: "StageAmbientMotes",
        castsShadow: false,
        receivesReflection: false,
        passTag: .mote
    )
    private let greetingBillboardNode = StageNode(
        name: "FloatingGreetingCard",
        castsShadow: false,
        receivesReflection: false,
        passTag: .billboard
    )

    // MARK: - Internal Caching & Animation State

    private var needsGeometryRebuild: Bool = true
    private var needsGreetingRebuild: Bool = true
    private var cachedDevice: MTLDevice? = nil
    private var stagePivotZ: Float = defaultStagePivotZ
    private var effectiveTreeScale: Float = 1.0
    private var autoSpinPauseRemaining: Float = 0.0
    private var smoothedFlareLookDir: SIMD3<Float>? = nil

    // MARK: - Lifecycle

    public init() {
        turntableNode.children = [
            standNode,
            trunkNode,
            foliageNode,
            garlandNode,
            ornamentsNode,
            giftBoxesNode,
            giftRibbonsNode,
            bulbsNode,
            lightHalosNode,
            starNode
        ]
        turntableNode.localTransform = Self.translationMatrix(SIMD3<Float>(0, 0, Self.defaultStagePivotZ))
        starNode.localTransform = Self.translationMatrix(SIMD3<Float>(0, Self.starCenterLocalY, 0))

        snowNode.isVisible = showSnow
        greetingBillboardNode.isVisible = showGreeting

        rootNode.children = [
            turntableNode,
            starFlareNode,
            snowNode,
            motesNode,
            greetingBillboardNode
        ]
    }

    // MARK: - Public Interactive Controls & Introspection

    public func adjustTurntableYaw(deltaRadians: Float) {
        guard deltaRadians.isFinite else { return }
        turntableYawRadians = Self.wrapAngle(turntableYawRadians + deltaRadians)
        autoSpinPauseRemaining = Self.manualDragPauseSeconds
    }

    public func adjustStageScale(factor: Float) {
        guard factor.isFinite, factor > 0.01 else { return }
        stageScale = min(max(stageScale * factor, 0.55), 1.45)
    }

    public func resetTurntable() {
        turntableYawRadians = 0.0
        stageScale = 1.0
        autoSpinPauseRemaining = 0.0
    }

    nonisolated public static func buildTreeStatistics(
        theme: TreeTheme
    ) -> (tierCount: Int, bulbCount: Int, ornamentCount: Int, giftCount: Int, snowCount: Int) {
        let bulbPlacements = Self.generateBulbPlacements(theme: theme)
        let ornamentPlacements = Self.generateOrnamentPlacements(theme: theme)
        let giftSpecs = Self.giftSpecifications()
        return (
            tierCount: Self.treeTierCount,
            bulbCount: bulbPlacements.count,
            ornamentCount: ornamentPlacements.count,
            giftCount: giftSpecs.count,
            snowCount: Self.targetSnowCount
        )
    }

    nonisolated public static func approximateTreeBounds() -> (min: SIMD3<Float>, max: SIMD3<Float>) {
        (
            min: SIMD3<Float>(-Self.baseBoundingRadiusXZ, 0.0, -Self.baseBoundingRadiusXZ),
            max: SIMD3<Float>(Self.baseBoundingRadiusXZ, Self.treeApexY, Self.baseBoundingRadiusXZ)
        )
    }

    // MARK: - StageContent Protocol Implementation

    func rebuildGeometryIfNeeded(device: MTLDevice, geometry: FoldedStageGeometry) {
        cachedDevice = device
        var didRebuildAny = false

        if needsGeometryRebuild || foliageNode.mesh == nil {
            buildStand(device: device)
            buildTrunk(device: device)
            buildPineFoliage(device: device)
            buildDoubleHelixGarland(device: device)
            buildOrnaments(device: device)
            buildFairyLightsAndHalos(device: device)
            buildStarAndFlare(device: device)
            buildGiftBoxes(device: device)
            buildSnow(device: device)
            buildMotes(device: device)
            needsGeometryRebuild = false
            didRebuildAny = true
        }

        if needsGreetingRebuild || greetingBillboardNode.mesh == nil {
            buildGreetingBillboard(device: device)
            needsGreetingRebuild = false
            didRebuildAny = true
        }

        if didRebuildAny {
            applyTurntableTransform(floorDepth: geometry.floorDepthMeters)
            updateStarFlareTransform(time: 0.0, dt: 0.0)
            updateGreetingTransform(time: 0.0, geometry: geometry)
        }
    }

    func update(
        time: Float,
        dt: Float,
        geometry: FoldedStageGeometry,
        calibration: CalibrationSettings,
        look: StageLook
    ) {
        _ = calibration
        _ = look

        if let device = cachedDevice {
            if needsGeometryRebuild {
                rebuildGeometryIfNeeded(device: device, geometry: geometry)
            } else if needsGreetingRebuild {
                buildGreetingBillboard(device: device)
                needsGreetingRebuild = false
            }
        }

        let safeDt: Float = dt.isFinite ? min(max(dt, 0.0), 0.05) : 0.0

        if autoSpinPauseRemaining > 0.0 {
            autoSpinPauseRemaining = max(0.0, autoSpinPauseRemaining - safeDt)
        } else if turntableAutoSpin {
            turntableYawRadians = Self.wrapAngle(turntableYawRadians + safeDt * Self.autoSpinRadiansPerSecond)
        }

        applyTurntableTransform(floorDepth: geometry.floorDepthMeters)

        // Slow regal axial rotation for the 8-point Star of Bethlehem
        let starSpin = Self.wrapAngle(time * 0.30)
        starNode.localTransform = Self.translationMatrix(SIMD3<Float>(0, Self.starCenterLocalY, 0))
            * Self.rotationYMatrix(starSpin)

        updateStarFlareTransform(time: time, dt: safeDt)
        updateGreetingTransform(time: time, geometry: geometry)

        snowNode.isVisible = showSnow
        greetingBillboardNode.isVisible = showGreeting
    }

    func handleFloorDrag(_ context: StageInteractionContext) -> Bool {
        _ = context
        return false
    }

    // MARK: - Live Transform Updates

    private func applyTurntableTransform(floorDepth: Float) {
        let clampedScale = min(max(stageScale, 0.55), 1.45)
        let clearanceMargin: Float = 0.0028
        let maxSafeRadius = max(0.018, (floorDepth - clearanceMargin * 2.0) * 0.5)
        let maxAllowedScale = max(0.55, maxSafeRadius / Self.baseBoundingRadiusXZ)
        let appliedScale = min(clampedScale, maxAllowedScale)
        effectiveTreeScale = appliedScale

        let scaledRadius = Self.baseBoundingRadiusXZ * appliedScale
        let minSafePivotZ = scaledRadius + clearanceMargin
        let maxSafePivotZ = max(minSafePivotZ, floorDepth - scaledRadius - clearanceMargin)
        stagePivotZ = min(max(Self.defaultStagePivotZ, minSafePivotZ), maxSafePivotZ)
        glowCenterStageXZ = SIMD2<Float>(0.0, stagePivotZ)

        turntableNode.localTransform = Self.translationMatrix(SIMD3<Float>(0.0, 0.0, stagePivotZ))
            * Self.rotationYMatrix(turntableYawRadians)
            * Self.scaleMatrix(SIMD3<Float>(repeating: appliedScale))
    }

    private func updateStarFlareTransform(time: Float, dt: Float) {
        let starWorldPos = SIMD3<Float>(0.0, Self.starCenterLocalY * effectiveTreeScale, stagePivotZ)
        let eyePos = (currentEyeStagePosition.x.isFinite && currentEyeStagePosition.y.isFinite && currentEyeStagePosition.z.isFinite)
            ? currentEyeStagePosition
            : SIMD3<Float>(0.0, 0.23, 0.42)

        let rawToEye = eyePos - starWorldPos
        let dist = simd_length(rawToEye)
        let targetDir = dist > 1e-5 ? (rawToEye / dist) : SIMD3<Float>(0.0, 0.25, 0.968)

        let lookDir: SIMD3<Float>
        if let previous = smoothedFlareLookDir, dt > 0.0 {
            let blend = 1.0 - exp(-18.0 * dt)
            let mixed = previous + (targetDir - previous) * blend
            let mixedLen = simd_length(mixed)
            lookDir = mixedLen > 1e-5 ? (mixed / mixedLen) : targetDir
        } else {
            lookDir = targetDir
        }
        smoothedFlareLookDir = lookDir

        let refUp: SIMD3<Float> = abs(lookDir.y) < 0.96 ? SIMD3<Float>(0.0, 1.0, 0.0) : SIMD3<Float>(1.0, 0.0, 0.0)
        let rightAxis = simd_normalize(simd_cross(refUp, lookDir))
        let upAxis = simd_cross(lookDir, rightAxis)

        let shimmerScale = effectiveTreeScale * (1.0 + 0.045 * sin(time * 2.6))
        starFlareNode.localTransform = simd_float4x4(columns: (
            SIMD4<Float>(rightAxis * shimmerScale, 0.0),
            SIMD4<Float>(upAxis * shimmerScale, 0.0),
            SIMD4<Float>(lookDir * shimmerScale, 0.0),
            SIMD4<Float>(starWorldPos, 1.0)
        ))
    }

    private func updateGreetingTransform(time: Float, geometry: FoldedStageGeometry) {
        let hoverOffset = sin(time * 1.15) * 0.00075
        let starWorldTopY = Self.treeApexY * effectiveTreeScale
        let gentleYaw = sin(time * 0.45) * 0.035

        let eyePos = (currentEyeStagePosition.x.isFinite && currentEyeStagePosition.y.isFinite && currentEyeStagePosition.z.isFinite)
            ? currentEyeStagePosition
            : SIMD3<Float>(0.0, 0.23, 0.42)
        let wallProjection = PanelProjection.compute(panel: geometry.wallPanel, eyePosition: eyePos)

        // Stay cleanly below the inner under-display camera occlusion region (~v = 0.92 -> NDC y ~ 0.84).
        let cameraV: Float
        if let patch = geometry.cameraPatchNormalizedCenter {
            let safeSplit = max(geometry.splitFraction, 0.25)
            let rawV = 1.0 - (patch.y / safeSplit)
            cameraV = min(max(rawV, 0.50), 0.98)
        } else {
            cameraV = 0.92
        }
        let cameraNdcV = cameraV * 2.0 - 1.0
        let maxSafeNdcY = min(0.78, cameraNdcV - 0.10)
        let minSafeNdcY: Float = -0.82
        let maxSafeNdcX: Float = 0.86

        let baseHalfW: Float = 0.020
        let baseHalfH: Float = 0.00625

        func projectedBounds(center: SIMD3<Float>, scale: Float) -> (minX: Float, maxX: Float, minY: Float, maxY: Float)? {
            let hw = baseHalfW * scale
            let hh = baseHalfH * scale
            let corners = [
                SIMD3<Float>(center.x - hw, center.y - hh, center.z),
                SIMD3<Float>(center.x + hw, center.y - hh, center.z),
                SIMD3<Float>(center.x - hw, center.y + hh, center.z),
                SIMD3<Float>(center.x + hw, center.y + hh, center.z)
            ]
            var minX = Float.greatestFiniteMagnitude
            var maxX = -Float.greatestFiniteMagnitude
            var minY = Float.greatestFiniteMagnitude
            var maxY = -Float.greatestFiniteMagnitude
            for corner in corners {
                let clip = wallProjection.viewProjectionMatrix * SIMD4<Float>(corner, 1.0)
                guard clip.w > 1e-4 else { return nil }
                let ndcX = clip.x / clip.w
                let ndcY = clip.y / clip.w
                minX = min(minX, ndcX)
                maxX = max(maxX, ndcX)
                minY = min(minY, ndcY)
                maxY = max(maxY, ndcY)
            }
            return (minX, maxX, minY, maxY)
        }

        var plaqueScale: Float = 1.0
        var centerPos = SIMD3<Float>(0.0, max(Self.greetingBaseY, starWorldTopY + 0.0065), Self.greetingBaseZ)

        if let bounds = projectedBounds(center: centerPos, scale: plaqueScale) {
            if bounds.maxY > maxSafeNdcY || bounds.minY < minSafeNdcY {
                let minAboveStar = starWorldTopY + 0.0045
                if centerPos.y > minAboveStar {
                    centerPos.y = minAboveStar
                }
                if let upperCheck = projectedBounds(center: centerPos, scale: plaqueScale),
                   upperCheck.maxY > maxSafeNdcY || upperCheck.minY < minSafeNdcY {
                    let frontZ = min(stagePivotZ + Self.baseBoundingRadiusXZ * effectiveTreeScale + 0.006, geometry.floorDepthMeters - 0.008)
                    centerPos = SIMD3<Float>(0.0, 0.0115, frontZ)
                    plaqueScale = 0.84
                }
            }
        }

        if let finalBounds = projectedBounds(center: centerPos, scale: plaqueScale) {
            let spanX = max(abs(finalBounds.minX), abs(finalBounds.maxX))
            if spanX > maxSafeNdcX, spanX > 1e-4 {
                plaqueScale *= (maxSafeNdcX / spanX)
            }
        }

        centerPos.y += hoverOffset
        greetingBillboardNode.localTransform = Self.translationMatrix(centerPos)
            * Self.rotationYMatrix(gentleYaw)
            * Self.scaleMatrix(SIMD3<Float>(repeating: plaqueScale))
    }

    private func applyLightingModeToMeshes() {
        let modeIndex = lightingMode.shaderModeIndex
        if let bulbMesh = bulbsNode.mesh {
            for subIdx in 0..<bulbMesh.submeshes.count {
                bulbMesh.submeshes[subIdx].material.lightingModeIndex = modeIndex
            }
        }
        if let haloMesh = lightHalosNode.mesh {
            for subIdx in 0..<haloMesh.submeshes.count {
                haloMesh.submeshes[subIdx].material.lightingModeIndex = modeIndex
            }
        }
    }

    // MARK: - Deterministic Pseudo-Random Generator (SplitMix64)

    private struct DeterministicRNG {
        private var state: UInt64

        init(seed: UInt64) {
            self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
        }

        mutating func nextUnitFloat() -> Float {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            mixed = mixed ^ (mixed >> 31)
            return Float(mixed & 0x00FF_FFFF) / Float(0x0100_0000)
        }

        mutating func nextRange(_ lower: Float, _ upper: Float) -> Float {
            lower + (upper - lower) * nextUnitFloat()
        }
    }

    // MARK: - Shared Tree Envelope Profile

    nonisolated private static func canopyRadius(at normalizedHeight: Float) -> Float {
        let clamped = min(max(normalizedHeight, 0.0), 1.0)
        return 0.0026 + 0.0188 * pow(1.0 - clamped, 0.88)
    }

    nonisolated private static func canopyY(at normalizedHeight: Float) -> Float {
        let clamped = min(max(normalizedHeight, 0.0), 1.0)
        return 0.0095 + 0.0448 * clamped
    }

    nonisolated private static func trunkRadius(at heightY: Float) -> Float {
        let frac = min(max((heightY - 0.003) / 0.052, 0.0), 1.0)
        return 0.00265 * (1.0 - frac) + 0.00048 * frac
    }

    nonisolated private static func smoothstep(_ edge0: Float, _ edge1: Float, _ value: Float) -> Float {
        let denom = max(edge1 - edge0, 1e-6)
        let norm = min(max((value - edge0) / denom, 0.0), 1.0)
        return norm * norm * (3.0 - 2.0 * norm)
    }

    // MARK: - 1. Lathe-Turned Metallic Tree Stand (y = 0 .. 0.0042 m, r = 0.0105 m)

    private func buildStand(device: MTLDevice) {
        let segments = 36
        let profile: [(radius: Float, heightY: Float)] = [
            (0.0099, 0.0000),
            (0.0105, 0.0004),
            (0.0105, 0.0010),
            (0.0095, 0.0015),
            (0.0074, 0.0021),
            (0.0080, 0.0026),
            (0.0077, 0.0031),
            (0.0052, 0.0035),
            (0.0036, 0.0040),
            (0.0025, 0.0042)
        ]

        var vertices: [StageVertex] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity((profile.count + 2) * (segments + 1))

        var profileNormals: [SIMD2<Float>] = []
        profileNormals.reserveCapacity(profile.count)
        for ringIdx in 0..<profile.count {
            let prevIdx = max(0, ringIdx - 1)
            let nextIdx = min(profile.count - 1, ringIdx + 1)
            let deltaR = profile[nextIdx].radius - profile[prevIdx].radius
            let deltaY = profile[nextIdx].heightY - profile[prevIdx].heightY
            let rawNorm = SIMD2<Float>(deltaY, -deltaR)
            let normLen = hypot(rawNorm.x, rawNorm.y)
            profileNormals.append(normLen > 1e-6 ? (rawNorm / normLen) : SIMD2<Float>(1.0, 0.0))
        }

        let ringStride = segments + 1
        for ringIdx in 0..<profile.count {
            let ringRad = profile[ringIdx].radius
            let ringY = profile[ringIdx].heightY
            let profNorm = profileNormals[ringIdx]
            let vCoord = Float(ringIdx) / Float(profile.count - 1)

            for segIdx in 0...segments {
                let uCoord = Float(segIdx) / Float(segments)
                let theta = uCoord * Float.pi * 2.0
                let cosTheta = cos(theta)
                let sinTheta = sin(theta)

                let position = SIMD3<Float>(ringRad * cosTheta, ringY, ringRad * sinTheta)
                let normal = simd_normalize(SIMD3<Float>(profNorm.x * cosTheta, profNorm.y, profNorm.x * sinTheta))
                let tangent = SIMD4<Float>(-sinTheta, 0.0, cosTheta, 1.0)
                vertices.append(StageVertex(
                    position: position,
                    normal: normal,
                    tangent: tangent,
                    uv0: SIMD2<Float>(uCoord, vCoord)
                ))
            }
        }

        for ringIdx in 0..<(profile.count - 1) {
            for segIdx in 0..<segments {
                let idxA = UInt32(ringIdx * ringStride + segIdx)
                let idxB = UInt32((ringIdx + 1) * ringStride + segIdx)
                let idxC = UInt32((ringIdx + 1) * ringStride + segIdx + 1)
                let idxD = UInt32(ringIdx * ringStride + segIdx + 1)
                indices.append(contentsOf: [idxA, idxB, idxC, idxA, idxC, idxD])
            }
        }

        // Watertight flat bottom plate planted cleanly at y = 0.0
        let botCenterIdx = UInt32(vertices.count)
        let botRadius = profile[0].radius
        vertices.append(StageVertex(
            position: SIMD3<Float>(0.0, 0.0, 0.0),
            normal: SIMD3<Float>(0.0, -1.0, 0.0),
            tangent: SIMD4<Float>(1.0, 0.0, 0.0, 1.0),
            uv0: SIMD2<Float>(0.5, 0.5)
        ))
        let botRingBase = UInt32(vertices.count)
        for segIdx in 0...segments {
            let theta = (Float(segIdx) / Float(segments)) * Float.pi * 2.0
            let cosTheta = cos(theta)
            let sinTheta = sin(theta)
            vertices.append(StageVertex(
                position: SIMD3<Float>(botRadius * cosTheta, 0.0, botRadius * sinTheta),
                normal: SIMD3<Float>(0.0, -1.0, 0.0),
                tangent: SIMD4<Float>(1.0, 0.0, 0.0, 1.0),
                uv0: SIMD2<Float>(0.5 + 0.5 * cosTheta, 0.5 + 0.5 * sinTheta)
            ))
        }
        for segIdx in 0..<segments {
            indices.append(contentsOf: [botCenterIdx, botRingBase + UInt32(segIdx), botRingBase + UInt32(segIdx + 1)])
        }

        var standMaterial = StageMaterial()
        standMaterial.baseColor = theme.standColor
        standMaterial.metallic = 0.86
        standMaterial.roughness = 0.22
        standMaterial.hologramTint = nil

        standNode.mesh = ProceduralPrimitives.makeMesh(
            device: device,
            vertices: vertices,
            indices: indices,
            primitiveType: .triangle,
            material: standMaterial
        )
    }

    // MARK: - 2. Bark-Fluted Tapered Wooden Trunk

    private func buildTrunk(device: MTLDevice) {
        let rings = 14
        let segments = 18
        let yStart: Float = 0.0030
        let yEnd: Float = 0.0552

        var vertices: [StageVertex] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity((rings + 2) * (segments + 1))

        let baseColor = theme.trunkColor
        let ringStride = segments + 1

        for ringIdx in 0...rings {
            let heightFrac = Float(ringIdx) / Float(rings)
            let posY = yStart + (yEnd - yStart) * heightFrac
            let nominalRadius = Self.trunkRadius(at: posY)

            for segIdx in 0...segments {
                let uCoord = Float(segIdx) / Float(segments)
                let theta = uCoord * Float.pi * 2.0
                let cosTheta = cos(theta)
                let sinTheta = sin(theta)

                let barkWave = sin(theta * 7.0 + posY * 140.0) * 0.045 + cos(theta * 11.0 - posY * 85.0) * 0.025
                let radius = nominalRadius * (1.0 + barkWave)
                let shade = 0.78 + 0.22 * (0.5 + 0.5 * barkWave / 0.07) * (0.65 + 0.35 * (1.0 - heightFrac))
                let vertColor = SIMD4<Float>(
                    baseColor.x * shade,
                    baseColor.y * shade,
                    baseColor.z * shade,
                    1.0
                )

                let normal = simd_normalize(SIMD3<Float>(cosTheta, 0.08, sinTheta))
                let tangent = SIMD4<Float>(-sinTheta, 0.0, cosTheta, 1.0)
                vertices.append(StageVertex(
                    position: SIMD3<Float>(radius * cosTheta, posY, radius * sinTheta),
                    normal: normal,
                    tangent: tangent,
                    uv0: SIMD2<Float>(uCoord, heightFrac),
                    color: vertColor
                ))
            }
        }

        for ringIdx in 0..<rings {
            for segIdx in 0..<segments {
                let idxA = UInt32(ringIdx * ringStride + segIdx)
                let idxB = UInt32((ringIdx + 1) * ringStride + segIdx)
                let idxC = UInt32((ringIdx + 1) * ringStride + segIdx + 1)
                let idxD = UInt32(ringIdx * ringStride + segIdx + 1)
                indices.append(contentsOf: [idxA, idxB, idxC, idxA, idxC, idxD])
            }
        }

        var trunkMaterial = StageMaterial()
        trunkMaterial.baseColor = SIMD4<Float>(1.0, 1.0, 1.0, 1.0)
        trunkMaterial.metallic = 0.02
        trunkMaterial.roughness = 0.86
        trunkMaterial.usesVertexColor = true
        trunkMaterial.hologramTint = nil

        trunkNode.mesh = ProceduralPrimitives.makeMesh(
            device: device,
            vertices: vertices,
            indices: indices,
            primitiveType: .triangle,
            material: trunkMaterial
        )
    }

    // MARK: - 3. 10-Tier Sculpted Organic Pine Foliage (~18,624 Triangles)

    private func buildPineFoliage(device: MTLDevice) {
        var rng = DeterministicRNG(seed: 0x2026_1225_0001)
        var vertices: [StageVertex] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity(56_000)
        indices.reserveCapacity(56_000)

        let deepColor = theme.foliageDeepColor
        let midColor = theme.foliageMidColor
        let tipColor = theme.foliageTipColor
        let goldenAngle: Float = 2.39996323

        for tierIdx in 0..<Self.treeTierCount {
            let tierNorm = Float(tierIdx) / Float(Self.treeTierCount - 1)
            let tierBaseY = 0.0110 + 0.0418 * pow(tierNorm, 0.96)
            let tierOuterRadius = 0.0026 + 0.0188 * pow(1.0 - tierNorm, 0.88)
            let boughCount = Self.boughsPerTier[tierIdx]
            let tierPhase = Float(tierIdx) * goldenAngle

            let lateralPairs: Int
            let upperFillerCount: Int
            if tierIdx <= 2 {
                lateralPairs = 3
                upperFillerCount = 2
            } else if tierIdx <= 5 {
                lateralPairs = 2
                upperFillerCount = 2
            } else if tierIdx <= 7 {
                lateralPairs = 2
                upperFillerCount = 1
            } else {
                lateralPairs = 1
                upperFillerCount = 1
            }

            for boughIdx in 0..<boughCount {
                let boughFrac = Float(boughIdx) / Float(boughCount)
                let azimuth = tierPhase + boughFrac * Float.pi * 2.0 + rng.nextRange(-0.08, 0.08)
                let radialDir = SIMD3<Float>(cos(azimuth), 0.0, sin(azimuth))
                let sideDir = SIMD3<Float>(-sin(azimuth), 0.0, cos(azimuth))

                let reachScale = rng.nextRange(0.94, 1.04)
                let boughReach = tierOuterRadius * reachScale
                let startRadius = max(0.00045, Self.trunkRadius(at: tierBaseY) * 0.65)
                let stemOrigin = radialDir * startRadius + SIMD3<Float>(0.0, tierBaseY + rng.nextRange(-0.0004, 0.0004), 0.0)

                let basePitch: Float
                if tierNorm < 0.72 {
                    basePitch = -0.115 * (1.0 - tierNorm) + rng.nextRange(-0.025, 0.025)
                } else {
                    basePitch = 0.14 + 0.42 * ((tierNorm - 0.72) / 0.28) + rng.nextRange(-0.04, 0.05)
                }

                let mainForward = simd_normalize(radialDir * cos(basePitch) + SIMD3<Float>(0.0, sin(basePitch), 0.0))
                let mainLength = max(boughReach - startRadius, 0.0022)
                let mainHalfWidth = max(0.0014, boughReach * (0.215 - 0.04 * tierNorm))
                let mainThickness = max(0.00065, mainHalfWidth * 0.46)
                let mainDroop: Float = tierNorm < 0.72 ? (-0.0015 * (1.0 - tierNorm)) : (0.0006 * tierNorm)
                let mainTipCurl: Float = 0.00105 * (1.0 - 0.35 * tierNorm)
                let boughShadeJitter = rng.nextRange(0.95, 1.05)

                Self.appendPineFrondLobe(
                    origin: stemOrigin,
                    forward: mainForward,
                    worldUpHint: SIMD3<Float>(0.0, 1.0, 0.0),
                    length: mainLength,
                    halfWidth: mainHalfWidth,
                    thickness: mainThickness,
                    midDroop: mainDroop,
                    tipLift: mainTipCurl,
                    ringCount: 4,
                    baseRadialNorm: 0.10,
                    tipRadialNorm: 1.00,
                    heightNorm: tierNorm,
                    shadeJitter: boughShadeJitter,
                    deepColor: deepColor,
                    midColor: midColor,
                    tipColor: tipColor,
                    vertices: &vertices,
                    indices: &indices
                )

                for pairIdx in 0..<lateralPairs {
                    let spineFrac = 0.24 + 0.50 * (Float(pairIdx) / Float(max(lateralPairs, 1)))
                    let spineDroopOffset = mainDroop * sin(spineFrac * Float.pi * 0.85) + mainTipCurl * pow(spineFrac, 3.0)
                    let attachPos = stemOrigin + mainForward * (mainLength * spineFrac) + SIMD3<Float>(0.0, spineDroopOffset, 0.0)

                    let lateralLength = mainLength * (0.64 - 0.11 * Float(pairIdx)) * rng.nextRange(0.92, 1.08)
                    let lateralHalfWidth = mainHalfWidth * (0.76 - 0.08 * Float(pairIdx))
                    let lateralThickness = lateralHalfWidth * 0.44
                    let splayAngle: Float = (0.58 + 0.10 * Float(pairIdx)) * rng.nextRange(0.92, 1.08)

                    for sideSign: Float in [-1.0, 1.0] {
                        let latDirRaw = mainForward * cos(splayAngle)
                            + sideDir * (sideSign * sin(splayAngle))
                            + SIMD3<Float>(0.0, -0.015 * (1.0 - tierNorm) + 0.08 * tierNorm, 0.0)
                        let latForward = simd_normalize(latDirRaw)
                        let rollAxis = simd_normalize(SIMD3<Float>(0.0, 1.0, 0.0) + sideDir * (sideSign * 0.16))

                        Self.appendPineFrondLobe(
                            origin: attachPos,
                            forward: latForward,
                            worldUpHint: rollAxis,
                            length: lateralLength,
                            halfWidth: lateralHalfWidth,
                            thickness: lateralThickness,
                            midDroop: mainDroop * 0.65,
                            tipLift: mainTipCurl * 0.85,
                            ringCount: 3,
                            baseRadialNorm: min(0.22 + spineFrac * 0.55, 0.85),
                            tipRadialNorm: min(0.55 + spineFrac * 0.48, 1.00),
                            heightNorm: tierNorm,
                            shadeJitter: boughShadeJitter * rng.nextRange(0.96, 1.04),
                            deepColor: deepColor,
                            midColor: midColor,
                            tipColor: tipColor,
                            vertices: &vertices,
                            indices: &indices
                        )
                    }
                }

                for fillerIdx in 0..<upperFillerCount {
                    let fillerFrac = (upperFillerCount == 1) ? 0.36 : (0.20 + 0.38 * Float(fillerIdx))
                    let attachPos = stemOrigin
                        + mainForward * (mainLength * fillerFrac)
                        + SIMD3<Float>(0.0, mainThickness * 0.45, 0.0)
                    let yawOffset = (fillerIdx % 2 == 0 ? 1.0 : -1.0) * Float(0.22) + rng.nextRange(-0.10, 0.10)
                    let fillerDir = simd_normalize(
                        mainForward * cos(yawOffset)
                            + sideDir * sin(yawOffset)
                            + SIMD3<Float>(0.0, 0.20 + 0.16 * tierNorm, 0.0)
                    )
                    let fillerLen = mainLength * (0.58 - 0.08 * Float(fillerIdx))
                    let fillerWidth = mainHalfWidth * 0.72

                    Self.appendPineFrondLobe(
                        origin: attachPos,
                        forward: fillerDir,
                        worldUpHint: SIMD3<Float>(0.0, 1.0, 0.0),
                        length: fillerLen,
                        halfWidth: fillerWidth,
                        thickness: fillerWidth * 0.42,
                        midDroop: mainDroop * 0.35,
                        tipLift: mainTipCurl * 0.75,
                        ringCount: 3,
                        baseRadialNorm: min(0.26 + fillerFrac * 0.50, 0.85),
                        tipRadialNorm: min(0.62 + fillerFrac * 0.42, 1.00),
                        heightNorm: min(tierNorm + 0.06, 1.0),
                        shadeJitter: boughShadeJitter * rng.nextRange(0.97, 1.05),
                        deepColor: deepColor,
                        midColor: midColor,
                        tipColor: tipColor,
                        vertices: &vertices,
                        indices: &indices
                    )
                }
            }
        }

        // 12 upright crown spire shoots embracing the treetop star socket (y = 0.052 .. 0.0566 m)
        let spireCount = 12
        for spireIdx in 0..<spireCount {
            let frac = Float(spireIdx) / Float(spireCount)
            let theta = frac * Float.pi * 2.0 + 0.24
            let isOuterRing = (spireIdx % 2 == 0)
            let tiltAngle: Float = isOuterRing ? 0.52 : 0.26
            let baseY: Float = isOuterRing ? 0.0522 : 0.0534
            let shootLen: Float = isOuterRing ? 0.0038 : 0.0033
            let shootDir = simd_normalize(SIMD3<Float>(
                cos(theta) * sin(tiltAngle),
                cos(tiltAngle),
                sin(theta) * sin(tiltAngle)
            ))
            let shootOrigin = SIMD3<Float>(cos(theta) * 0.0005, baseY, sin(theta) * 0.0005)
            let hintUp = simd_normalize(SIMD3<Float>(-cos(theta), 0.35, -sin(theta)))

            Self.appendPineFrondLobe(
                origin: shootOrigin,
                forward: shootDir,
                worldUpHint: hintUp,
                length: shootLen,
                halfWidth: 0.00105,
                thickness: 0.00050,
                midDroop: 0.0,
                tipLift: 0.00025,
                ringCount: 3,
                baseRadialNorm: 0.55,
                tipRadialNorm: 1.00,
                heightNorm: 1.00,
                shadeJitter: rng.nextRange(0.97, 1.05),
                deepColor: deepColor,
                midColor: midColor,
                tipColor: tipColor,
                vertices: &vertices,
                indices: &indices
            )
        }

        var foliageMaterial = StageMaterial()
        foliageMaterial.baseColor = SIMD4<Float>(1.0, 1.0, 1.0, 1.0)
        foliageMaterial.metallic = 0.04
        foliageMaterial.roughness = 0.62
        foliageMaterial.usesVertexColor = true
        foliageMaterial.hologramTint = nil

        foliageNode.mesh = ProceduralPrimitives.makeMesh(
            device: device,
            vertices: vertices,
            indices: indices,
            primitiveType: .triangle,
            material: foliageMaterial
        )
    }

    /// Appends one volumetric 3D serrated pine frond spray prism with per-vertex AO & frosted tip shading.
    private static func appendPineFrondLobe(
        origin: SIMD3<Float>,
        forward: SIMD3<Float>,
        worldUpHint: SIMD3<Float>,
        length: Float,
        halfWidth: Float,
        thickness: Float,
        midDroop: Float,
        tipLift: Float,
        ringCount: Int,
        baseRadialNorm: Float,
        tipRadialNorm: Float,
        heightNorm: Float,
        shadeJitter: Float,
        deepColor: SIMD4<Float>,
        midColor: SIMD4<Float>,
        tipColor: SIMD4<Float>,
        vertices: inout [StageVertex],
        indices: inout [UInt32]
    ) {
        let forwardAxis = simd_normalize(forward)
        let rawRight = simd_cross(worldUpHint, forwardAxis)
        let rightLen = simd_length(rawRight)
        let rightAxis = rightLen > 1e-5
            ? (rawRight / rightLen)
            : simd_normalize(simd_cross(SIMD3<Float>(1.0, 0.0, 0.0), forwardAxis))
        let upAxis = simd_cross(forwardAxis, rightAxis)

        let stations: [(uFrac: Float, widthMul: Float, thickMul: Float)]
        if ringCount >= 4 {
            stations = [
                (0.24, 0.72, 0.92),
                (0.48, 1.00, 1.00),
                (0.70, 0.84, 0.76),
                (0.88, 0.56, 0.46)
            ]
        } else {
            stations = [
                (0.30, 0.78, 0.95),
                (0.62, 1.00, 0.86),
                (0.86, 0.58, 0.48)
            ]
        }

        func centerPoint(at uFrac: Float) -> SIMD3<Float> {
            let droop = midDroop * sin(uFrac * Float.pi * 0.85) + tipLift * pow(uFrac, 3.0)
            return origin + forwardAxis * (length * uFrac) + SIMD3<Float>(0.0, droop, 0.0)
        }

        func shadeColor(uFrac: Float, surfaceBias: Float) -> SIMD4<Float> {
            let radialNorm = baseRadialNorm + (tipRadialNorm - baseRadialNorm) * uFrac
            let midMix = Self.smoothstep(0.08, 0.65, radialNorm * 0.72 + uFrac * 0.28)
            let tipMix = Self.smoothstep(0.56, 0.98, radialNorm * 0.45 + uFrac * 0.55) * (0.35 + 0.65 * surfaceBias)

            let baseMix = deepColor + (midColor - deepColor) * midMix
            let finalHue = baseMix + (tipColor - baseMix) * tipMix

            let radialAO = 0.44 + 0.56 * Self.smoothstep(0.06, 0.92, radialNorm * 0.70 + uFrac * 0.30)
            let verticalAO = 0.76 + 0.24 * surfaceBias
            let crownLift = 0.93 + 0.14 * heightNorm
            let lum = radialAO * verticalAO * crownLift * shadeJitter

            return SIMD4<Float>(
                min(finalHue.x * lum, 1.25),
                min(finalHue.y * lum, 1.25),
                min(finalHue.z * lum, 1.25),
                1.0
            )
        }

        let stemPos = centerPoint(at: 0.0)
        let tipPos = centerPoint(at: 1.0)
        let stemColor = shadeColor(uFrac: 0.0, surfaceBias: 0.35)
        let tipColorVal = shadeColor(uFrac: 1.0, surfaceBias: 1.00)

        var ringPoints: [[SIMD3<Float>]] = []
        var ringColors: [[SIMD4<Float>]] = []
        ringPoints.reserveCapacity(stations.count)
        ringColors.reserveCapacity(stations.count)

        for station in stations {
            let center = centerPoint(at: station.uFrac)
            let spanW = halfWidth * station.widthMul
            let spanT = thickness * station.thickMul

            let topRidge = center + upAxis * (spanT * 0.68)
            let rightEdge = center + rightAxis * spanW - upAxis * (spanT * 0.20)
            let bottomKeel = center - upAxis * (spanT * 0.54)
            let leftEdge = center - rightAxis * spanW - upAxis * (spanT * 0.20)

            ringPoints.append([topRidge, rightEdge, bottomKeel, leftEdge])
            ringColors.append([
                shadeColor(uFrac: station.uFrac, surfaceBias: 1.00),
                shadeColor(uFrac: station.uFrac, surfaceBias: 0.72),
                shadeColor(uFrac: station.uFrac, surfaceBias: 0.05),
                shadeColor(uFrac: station.uFrac, surfaceBias: 0.72)
            ])
        }

        let tangent = SIMD4<Float>(forwardAxis.x, forwardAxis.y, forwardAxis.z, 1.0)

        func emitTriangle(
            _ posA: SIMD3<Float>,
            _ posB: SIMD3<Float>,
            _ posC: SIMD3<Float>,
            _ colA: SIMD4<Float>,
            _ colB: SIMD4<Float>,
            _ colC: SIMD4<Float>
        ) {
            let rawNormal = simd_cross(posB - posA, posC - posA)
            let normLen = simd_length(rawNormal)
            let faceNormal = normLen > 1e-8 ? (rawNormal / normLen) : upAxis
            let baseIdx = UInt32(vertices.count)
            vertices.append(StageVertex(position: posA, normal: faceNormal, tangent: tangent, uv0: .zero, color: colA))
            vertices.append(StageVertex(position: posB, normal: faceNormal, tangent: tangent, uv0: SIMD2<Float>(1, 0), color: colB))
            vertices.append(StageVertex(position: posC, normal: faceNormal, tangent: tangent, uv0: SIMD2<Float>(0.5, 1), color: colC))
            indices.append(contentsOf: [baseIdx, baseIdx + 1, baseIdx + 2])
        }

        for corner in 0..<4 {
            let nextCorner = (corner + 1) & 3
            emitTriangle(
                stemPos,
                ringPoints[0][corner],
                ringPoints[0][nextCorner],
                stemColor,
                ringColors[0][corner],
                ringColors[0][nextCorner]
            )
        }

        for ringIdx in 0..<(stations.count - 1) {
            for corner in 0..<4 {
                let nextCorner = (corner + 1) & 3
                let p00 = ringPoints[ringIdx][corner]
                let p01 = ringPoints[ringIdx][nextCorner]
                let p10 = ringPoints[ringIdx + 1][corner]
                let p11 = ringPoints[ringIdx + 1][nextCorner]
                let c00 = ringColors[ringIdx][corner]
                let c01 = ringColors[ringIdx][nextCorner]
                let c10 = ringColors[ringIdx + 1][corner]
                let c11 = ringColors[ringIdx + 1][nextCorner]

                emitTriangle(p00, p10, p11, c00, c10, c11)
                emitTriangle(p00, p11, p01, c00, c11, c01)
            }
        }

        let lastRing = stations.count - 1
        for corner in 0..<4 {
            let nextCorner = (corner + 1) & 3
            emitTriangle(
                ringPoints[lastRing][corner],
                tipPos,
                ringPoints[lastRing][nextCorner],
                ringColors[lastRing][corner],
                tipColorVal,
                ringColors[lastRing][nextCorner]
            )
        }
    }

    // MARK: - 4. Double-Helix Metallic Garland (4.5 Turns with Catenary Drape)

    private func buildDoubleHelixGarland(device: MTLDevice) {
        let strandCount = 2
        let sampleCount = 144
        let sides = 6
        let totalTurns: Float = 4.5
        let swagsPerTurn: Float = 7.0

        var vertices: [StageVertex] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity(strandCount * (sampleCount + 4) * (sides + 1))

        for strandIdx in 0..<strandCount {
            let phaseOffset = Float(strandIdx) * Float.pi
            var spinePoints: [SIMD3<Float>] = []
            var spineRadii: [Float] = []
            spinePoints.reserveCapacity(sampleCount)
            spineRadii.reserveCapacity(sampleCount)

            for sampleIdx in 0..<sampleCount {
                let frac = Float(sampleIdx) / Float(sampleCount - 1)
                let theta = phaseOffset + frac * totalTurns * Float.pi * 2.0
                let swagCount = frac * totalTurns * swagsPerTurn
                let swagPhase = swagCount - floor(swagCount)
                let catenaryArc = sin(swagPhase * Float.pi)

                let baseY = 0.0108 + 0.0408 * frac
                let sagY = -0.00105 * (1.0 - 0.55 * frac) * catenaryArc
                let posY = baseY + sagY

                let baseRadius = Self.canopyRadius(at: frac) + 0.00068 + 0.00048 * (1.0 - 0.5 * frac) * catenaryArc
                spinePoints.append(SIMD3<Float>(baseRadius * cos(theta), posY, baseRadius * sin(theta)))
                spineRadii.append(0.00056 * (1.0 - frac) + 0.00032 * frac)
            }

            Self.appendHexTube(
                points: spinePoints,
                radii: spineRadii,
                sides: sides,
                color: theme.garlandColor,
                vertices: &vertices,
                indices: &indices
            )
        }

        var garlandMaterial = StageMaterial()
        garlandMaterial.baseColor = theme.garlandColor
        garlandMaterial.metallic = 0.88
        garlandMaterial.roughness = 0.18
        garlandMaterial.emissive = SIMD3<Float>(
            theme.garlandColor.x,
            theme.garlandColor.y,
            theme.garlandColor.z
        ) * 0.08
        garlandMaterial.hologramTint = nil

        garlandNode.mesh = ProceduralPrimitives.makeMesh(
            device: device,
            vertices: vertices,
            indices: indices,
            primitiveType: .triangle,
            material: garlandMaterial
        )
    }

    private static func appendHexTube(
        points: [SIMD3<Float>],
        radii: [Float],
        sides: Int,
        color: SIMD4<Float>,
        vertices: inout [StageVertex],
        indices: inout [UInt32]
    ) {
        guard points.count >= 2, points.count == radii.count else { return }
        let ringStride = sides + 1
        let baseVertexOffset = UInt32(vertices.count)

        var previousNormal = SIMD3<Float>(0.0, 1.0, 0.0)
        var ringPositions: [[SIMD3<Float>]] = []
        ringPositions.reserveCapacity(points.count)

        for pointIdx in 0..<points.count {
            let prevPt = points[max(0, pointIdx - 1)]
            let nextPt = points[min(points.count - 1, pointIdx + 1)]
            let tangentDir = simd_normalize(nextPt - prevPt)

            var frameNormal = previousNormal - tangentDir * simd_dot(previousNormal, tangentDir)
            if simd_length(frameNormal) < 1e-5 {
                let fallback: SIMD3<Float> = abs(tangentDir.y) < 0.9 ? SIMD3<Float>(0.0, 1.0, 0.0) : SIMD3<Float>(1.0, 0.0, 0.0)
                frameNormal = simd_normalize(simd_cross(fallback, tangentDir))
            } else {
                frameNormal = simd_normalize(frameNormal)
            }
            let frameBinormal = simd_cross(tangentDir, frameNormal)
            previousNormal = frameNormal

            let center = points[pointIdx]
            let tubeRadius = radii[pointIdx]
            let uAlong = Float(pointIdx) / Float(points.count - 1)
            var currentRing: [SIMD3<Float>] = []
            currentRing.reserveCapacity(sides)

            for sideIdx in 0...sides {
                let vAround = Float(sideIdx) / Float(sides)
                let angle = vAround * Float.pi * 2.0
                let radial = frameNormal * cos(angle) + frameBinormal * sin(angle)
                let vertPos = center + radial * tubeRadius
                if sideIdx < sides {
                    currentRing.append(vertPos)
                }
                vertices.append(StageVertex(
                    position: vertPos,
                    normal: radial,
                    tangent: SIMD4<Float>(tangentDir.x, tangentDir.y, tangentDir.z, 1.0),
                    uv0: SIMD2<Float>(uAlong, vAround),
                    color: color
                ))
            }
            ringPositions.append(currentRing)
        }

        for pointIdx in 0..<(points.count - 1) {
            for sideIdx in 0..<sides {
                let idx00 = baseVertexOffset + UInt32(pointIdx * ringStride + sideIdx)
                let idx01 = idx00 + 1
                let idx10 = baseVertexOffset + UInt32((pointIdx + 1) * ringStride + sideIdx)
                let idx11 = idx10 + 1
                indices.append(contentsOf: [idx00, idx01, idx11, idx00, idx11, idx10])
            }
        }

        let startTangent = simd_normalize(points[1] - points[0])
        let startCenterIdx = UInt32(vertices.count)
        vertices.append(StageVertex(position: points[0], normal: -startTangent, uv0: SIMD2<Float>(0.5, 0.5), color: color))
        let startRingBase = UInt32(vertices.count)
        for sideIdx in 0..<sides {
            vertices.append(StageVertex(position: ringPositions[0][sideIdx], normal: -startTangent, uv0: .zero, color: color))
        }
        for sideIdx in 0..<sides {
            let curIdx = startRingBase + UInt32(sideIdx)
            let nxtIdx = startRingBase + UInt32((sideIdx + 1) % sides)
            indices.append(contentsOf: [startCenterIdx, nxtIdx, curIdx])
        }

        let lastIdx = points.count - 1
        let endTangent = simd_normalize(points[lastIdx] - points[lastIdx - 1])
        let endCenterIdx = UInt32(vertices.count)
        vertices.append(StageVertex(position: points[lastIdx], normal: endTangent, uv0: SIMD2<Float>(0.5, 0.5), color: color))
        let endRingBase = UInt32(vertices.count)
        for sideIdx in 0..<sides {
            vertices.append(StageVertex(position: ringPositions[lastIdx][sideIdx], normal: endTangent, uv0: .zero, color: color))
        }
        for sideIdx in 0..<sides {
            let curIdx = endRingBase + UInt32(sideIdx)
            let nxtIdx = endRingBase + UInt32((sideIdx + 1) % sides)
            indices.append(contentsOf: [endCenterIdx, curIdx, nxtIdx])
        }
    }

    // MARK: - 5. 46 Glossy Metallic Ornaments + Gold Crown Caps

    private struct OrnamentPlacement {
        let center: SIMD3<Float>
        let radius: Float
        let color: SIMD4<Float>
    }

    nonisolated private static func generateOrnamentPlacements(theme: TreeTheme) -> [OrnamentPlacement] {
        var rng = DeterministicRNG(seed: 0x2026_1225_0002)
        let palette = theme.ornamentColors
        let goldenAngle: Float = 2.39996323
        var placements: [OrnamentPlacement] = []
        placements.reserveCapacity(48)

        var runningIndex = 0
        for tierIdx in 0..<Self.treeTierCount {
            let count = Self.ornamentsPerTier[tierIdx]
            guard count > 0 else { continue }
            let tierNorm = Float(tierIdx) / Float(Self.treeTierCount - 1)
            let tierBaseY = 0.0110 + 0.0418 * pow(tierNorm, 0.96)
            let tierOuterRadius = 0.0026 + 0.0188 * pow(1.0 - tierNorm, 0.88)
            let phase = Float(tierIdx) * goldenAngle + 0.55

            for slotIdx in 0..<count {
                let azimuth = phase + (Float(slotIdx) / Float(count)) * Float.pi * 2.0 + rng.nextRange(-0.12, 0.12)
                let radius = (0.00215 - 0.00078 * tierNorm) * rng.nextRange(0.90, 1.07)
                let clampedRadius = min(max(radius, 0.00130), 0.00230)

                let radialDist = tierOuterRadius * rng.nextRange(0.88, 0.98) + clampedRadius * 0.25
                let hangY = max(0.0086, tierBaseY - 0.0013 * (1.0 - tierNorm) - clampedRadius * 0.55 + rng.nextRange(-0.0003, 0.0003))

                let colorIdx = (runningIndex + Int(rng.nextUnitFloat() * 2.0)) % max(palette.count, 1)
                let color = palette.isEmpty ? SIMD4<Float>(0.9, 0.2, 0.2, 1.0) : palette[colorIdx]

                placements.append(OrnamentPlacement(
                    center: SIMD3<Float>(radialDist * cos(azimuth), hangY, radialDist * sin(azimuth)),
                    radius: clampedRadius,
                    color: color
                ))
                runningIndex += 1
            }
        }
        return placements
    }

    private func buildOrnaments(device: MTLDevice) {
        let placements = Self.generateOrnamentPlacements(theme: theme)
        var vertices: [StageVertex] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity(placements.count * 120)
        indices.reserveCapacity(placements.count * 480)

        let capColor = theme.standColor
        for placement in placements {
            Self.appendColoredSphere(
                center: placement.center,
                radius: placement.radius,
                rings: 7,
                segments: 12,
                color: placement.color,
                vertices: &vertices,
                indices: &indices
            )

            let capRadius = placement.radius * 0.36
            let capHeight = placement.radius * 0.34
            let capBaseCenter = placement.center + SIMD3<Float>(0.0, placement.radius * 0.88, 0.0)
            Self.appendColoredCylinder(
                baseCenter: capBaseCenter,
                radius: capRadius,
                height: capHeight,
                segments: 8,
                color: capColor,
                vertices: &vertices,
                indices: &indices
            )
        }

        var ornamentMaterial = StageMaterial()
        ornamentMaterial.baseColor = SIMD4<Float>(1.0, 1.0, 1.0, 1.0)
        ornamentMaterial.metallic = 0.90
        ornamentMaterial.roughness = 0.13
        ornamentMaterial.usesVertexColor = true
        ornamentMaterial.hologramTint = nil

        ornamentsNode.mesh = ProceduralPrimitives.makeMesh(
            device: device,
            vertices: vertices,
            indices: indices,
            primitiveType: .triangle,
            material: ornamentMaterial
        )
    }

    // MARK: - 6. 116 Self-Emissive Fairy Bulbs + 116 Aligned Additive Light Halos

    private struct BulbPlacement {
        let position: SIMD3<Float>
        let colorRGB: SIMD3<Float>
        let phase: Float
        let heightNorm: Float
        let haloPointSize: Float
    }

    nonisolated private static func generateBulbPlacements(theme: TreeTheme) -> [BulbPlacement] {
        var rng = DeterministicRNG(seed: 0x2026_1225_0003)
        let lightPalette = theme.lightColors
        let goldenAngle: Float = 2.39996323
        var placements: [BulbPlacement] = []
        placements.reserveCapacity(Self.targetBulbCount)

        for bulbIdx in 0..<Self.targetBulbCount {
            let linearFrac = (Float(bulbIdx) + 0.5) / Float(Self.targetBulbCount)
            let heightNorm = min(max(0.02 + 0.96 * (1.0 - sqrt(max(0.0, 1.0 - linearFrac))), 0.02), 0.98)
            let posY = Self.canopyY(at: heightNorm) + rng.nextRange(-0.0007, 0.0007)
            let nominalRadius = Self.canopyRadius(at: heightNorm)
            let radial = nominalRadius * rng.nextRange(0.95, 1.06) + 0.0004
            let azimuth = Float(bulbIdx) * goldenAngle + rng.nextRange(-0.18, 0.18)

            let colorRGB = lightPalette.isEmpty
                ? SIMD3<Float>(1.0, 0.85, 0.45)
                : lightPalette[bulbIdx % lightPalette.count]
            let phase = rng.nextRange(0.0, Float.pi * 2.0)
            let haloSize = rng.nextRange(18.0, 24.0)

            placements.append(BulbPlacement(
                position: SIMD3<Float>(radial * cos(azimuth), posY, radial * sin(azimuth)),
                colorRGB: colorRGB,
                phase: phase,
                heightNorm: heightNorm,
                haloPointSize: haloSize
            ))
        }
        return placements
    }

    private func buildFairyLightsAndHalos(device: MTLDevice) {
        let placements = Self.generateBulbPlacements(theme: theme)

        var bulbVertices: [StageVertex] = []
        var bulbIndices: [UInt32] = []
        bulbVertices.reserveCapacity(placements.count * 24)
        bulbIndices.reserveCapacity(placements.count * 24)

        var haloVertices: [StageVertex] = []
        var haloIndices: [UInt32] = []
        haloVertices.reserveCapacity(placements.count)
        haloIndices.reserveCapacity(placements.count)

        let bulbRadXZ: Float = 0.00072
        let bulbRadY: Float = 0.00088

        for (index, placement) in placements.enumerated() {
            let center = placement.position
            let bulbColor = SIMD4<Float>(placement.colorRGB.x, placement.colorRGB.y, placement.colorRGB.z, 1.0)
            let uvPad = SIMD4<Float>(0.5, 0.5, placement.phase, placement.heightNorm)

            let topPt = center + SIMD3<Float>(0.0, bulbRadY, 0.0)
            let botPt = center - SIMD3<Float>(0.0, bulbRadY, 0.0)
            let eqPts: [SIMD3<Float>] = [
                center + SIMD3<Float>(bulbRadXZ, 0.0, 0.0),
                center + SIMD3<Float>(0.0, 0.0, -bulbRadXZ),
                center + SIMD3<Float>(-bulbRadXZ, 0.0, 0.0),
                center + SIMD3<Float>(0.0, 0.0, bulbRadXZ)
            ]

            func emitBulbTri(_ ptA: SIMD3<Float>, _ ptB: SIMD3<Float>, _ ptC: SIMD3<Float>) {
                let normal = simd_normalize(simd_cross(ptB - ptA, ptC - ptA))
                let baseIdx = UInt32(bulbVertices.count)
                bulbVertices.append(StageVertex(
                    position: SIMD4<Float>(ptA, 1.0),
                    normal: SIMD4<Float>(normal, 0.0),
                    tangent: SIMD4<Float>(1.0, 0.0, 0.0, 1.0),
                    uvAndPad: uvPad,
                    color: bulbColor
                ))
                bulbVertices.append(StageVertex(
                    position: SIMD4<Float>(ptB, 1.0),
                    normal: SIMD4<Float>(normal, 0.0),
                    tangent: SIMD4<Float>(1.0, 0.0, 0.0, 1.0),
                    uvAndPad: uvPad,
                    color: bulbColor
                ))
                bulbVertices.append(StageVertex(
                    position: SIMD4<Float>(ptC, 1.0),
                    normal: SIMD4<Float>(normal, 0.0),
                    tangent: SIMD4<Float>(1.0, 0.0, 0.0, 1.0),
                    uvAndPad: uvPad,
                    color: bulbColor
                ))
                bulbIndices.append(contentsOf: [baseIdx, baseIdx + 1, baseIdx + 2])
            }

            for faceIdx in 0..<4 {
                let nextIdx = (faceIdx + 1) & 3
                emitBulbTri(eqPts[faceIdx], eqPts[nextIdx], topPt)
                emitBulbTri(eqPts[nextIdx], eqPts[faceIdx], botPt)
            }

            haloVertices.append(StageVertex(
                position: SIMD4<Float>(center, 1.0),
                normal: SIMD4<Float>(placement.haloPointSize, 0.0, 0.0, 0.0),
                tangent: SIMD4<Float>(1.0, 0.0, 0.0, 1.0),
                uvAndPad: uvPad,
                color: SIMD4<Float>(placement.colorRGB.x, placement.colorRGB.y, placement.colorRGB.z, 0.82)
            ))
            haloIndices.append(UInt32(index))
        }

        var bulbMaterial = StageMaterial()
        bulbMaterial.baseColor = SIMD4<Float>(1.0, 1.0, 1.0, 1.0)
        bulbMaterial.emissive = SIMD3<Float>(1.65, 1.65, 1.65)
        bulbMaterial.usesVertexColor = true
        bulbMaterial.unlit = true
        bulbMaterial.twinkleEnabled = true
        bulbMaterial.lightingModeIndex = lightingMode.shaderModeIndex
        bulbMaterial.hologramTint = nil

        bulbsNode.mesh = ProceduralPrimitives.makeMesh(
            device: device,
            vertices: bulbVertices,
            indices: bulbIndices,
            primitiveType: .triangle,
            material: bulbMaterial
        )

        var haloMaterial = StageMaterial()
        haloMaterial.baseColor = SIMD4<Float>(1.0, 1.0, 1.0, 1.0)
        haloMaterial.usesVertexColor = true
        haloMaterial.unlit = true
        haloMaterial.blendMode = .additive
        haloMaterial.twinkleEnabled = true
        haloMaterial.lightingModeIndex = lightingMode.shaderModeIndex

        lightHalosNode.mesh = ProceduralPrimitives.makeMesh(
            device: device,
            vertices: haloVertices,
            indices: haloIndices,
            primitiveType: .point,
            material: haloMaterial
        )
    }

    // MARK: - 7. 8-Point Faceted 3D Star of Bethlehem + Eye-Facing Additive Star Flare

    private func buildStarAndFlare(device: MTLDevice) {
        var vertices: [StageVertex] = []
        var indices: [UInt32] = []

        let tipTopY: Float = 0.0041
        let tipBotY: Float = 0.0040
        let tipSideX: Float = 0.0036
        let tipDiag: Float = 0.00235
        let valleyRadius: Float = 0.00102
        let centerDepthZ: Float = 0.00125

        var perimeter: [SIMD3<Float>] = []
        perimeter.reserveCapacity(16)
        for slot in 0..<16 {
            let angle = (Float(slot) / 16.0) * Float.pi * 2.0
            let radius: Float
            switch slot {
            case 0:
                radius = tipTopY
            case 8:
                radius = tipBotY
            case 4, 12:
                radius = tipSideX
            case 2, 6, 10, 14:
                radius = tipDiag
            default:
                radius = valleyRadius
            }
            perimeter.append(SIMD3<Float>(-radius * sin(angle), radius * cos(angle), 0.0))
        }

        let frontApex = SIMD3<Float>(0.0, 0.0, centerDepthZ)
        let backApex = SIMD3<Float>(0.0, 0.0, -centerDepthZ)
        let starColor = theme.starBaseColor

        func emitStarFacet(_ ptA: SIMD3<Float>, _ ptB: SIMD3<Float>, _ ptC: SIMD3<Float>) {
            let normal = simd_normalize(simd_cross(ptB - ptA, ptC - ptA))
            let baseIdx = UInt32(vertices.count)
            vertices.append(StageVertex(position: ptA, normal: normal, uv0: SIMD2<Float>(0.5, 0.5), color: starColor))
            vertices.append(StageVertex(position: ptB, normal: normal, uv0: SIMD2<Float>(0, 1), color: starColor))
            vertices.append(StageVertex(position: ptC, normal: normal, uv0: SIMD2<Float>(1, 1), color: starColor))
            indices.append(contentsOf: [baseIdx, baseIdx + 1, baseIdx + 2])
        }

        for slot in 0..<16 {
            let nextSlot = (slot + 1) % 16
            emitStarFacet(frontApex, perimeter[slot], perimeter[nextSlot])
            emitStarFacet(backApex, perimeter[nextSlot], perimeter[slot])
        }

        // Raised crystalline central diamond star jewel
        let coreRad: Float = 0.00108
        let coreDepthZ: Float = 0.00155
        let coreRing: [SIMD3<Float>] = [
            SIMD3<Float>(0.0, coreRad, 0.0),
            SIMD3<Float>(-coreRad, 0.0, 0.0),
            SIMD3<Float>(0.0, -coreRad, 0.0),
            SIMD3<Float>(coreRad, 0.0, 0.0)
        ]
        let coreFront = SIMD3<Float>(0.0, 0.0, coreDepthZ)
        let coreBack = SIMD3<Float>(0.0, 0.0, -coreDepthZ)
        for slot in 0..<4 {
            let nextSlot = (slot + 1) & 3
            emitStarFacet(coreFront, coreRing[slot], coreRing[nextSlot])
            emitStarFacet(coreBack, coreRing[nextSlot], coreRing[slot])
        }

        // Ornate metallic finial socket joining the bottom ray to the treetop apex
        Self.appendColoredCylinder(
            baseCenter: SIMD3<Float>(0.0, -0.0046, 0.0),
            radius: 0.00055,
            height: 0.0014,
            segments: 10,
            color: theme.standColor,
            vertices: &vertices,
            indices: &indices
        )

        var starMaterial = StageMaterial()
        starMaterial.baseColor = theme.starBaseColor
        starMaterial.emissive = theme.starEmissive
        starMaterial.metallic = 0.88
        starMaterial.roughness = 0.16
        starMaterial.hologramTint = SIMD3<Float>(theme.starBaseColor.x, theme.starBaseColor.y, theme.starBaseColor.z)

        starNode.mesh = ProceduralPrimitives.makeMesh(
            device: device,
            vertices: vertices,
            indices: indices,
            primitiveType: .triangle,
            material: starMaterial
        )

        // 0.017 m × 0.017 m 3D additive eye-facing diffraction star flare quad
        let flareHalf: Float = 0.0085
        let flareNormal = SIMD3<Float>(0.0, 0.0, 1.0)
        let flareTangent = SIMD4<Float>(1.0, 0.0, 0.0, 1.0)
        let flareVerts: [StageVertex] = [
            StageVertex(position: SIMD3<Float>(-flareHalf, -flareHalf, 0.0), normal: flareNormal, tangent: flareTangent, uv0: SIMD2<Float>(0.0, 1.0), color: starColor),
            StageVertex(position: SIMD3<Float>(flareHalf, -flareHalf, 0.0), normal: flareNormal, tangent: flareTangent, uv0: SIMD2<Float>(1.0, 1.0), color: starColor),
            StageVertex(position: SIMD3<Float>(flareHalf, flareHalf, 0.0), normal: flareNormal, tangent: flareTangent, uv0: SIMD2<Float>(1.0, 0.0), color: starColor),
            StageVertex(position: SIMD3<Float>(-flareHalf, flareHalf, 0.0), normal: flareNormal, tangent: flareTangent, uv0: SIMD2<Float>(0.0, 0.0), color: starColor)
        ]
        let flareInds: [UInt32] = [0, 1, 2, 0, 2, 3]

        var flareMaterial = StageMaterial()
        flareMaterial.baseColor = theme.starBaseColor
        flareMaterial.emissive = theme.starEmissive
        flareMaterial.opacity = 0.92
        flareMaterial.alphaMode = .blend
        flareMaterial.blendMode = .additive
        flareMaterial.starFlareEnabled = true
        flareMaterial.doubleSided = true
        flareMaterial.unlit = true
        flareMaterial.hologramTint = SIMD3<Float>(theme.starBaseColor.x, theme.starBaseColor.y, theme.starBaseColor.z)

        starFlareNode.mesh = ProceduralPrimitives.makeMesh(
            device: device,
            vertices: flareVerts,
            indices: flareInds,
            primitiveType: .triangle,
            material: flareMaterial
        )
    }

    // MARK: - 8. Five Wrapped Gift Boxes with Metallic Cross Ribbons & 3D 4-Loop Bows

    private struct GiftSpecification {
        let angleDegrees: Float
        let radialDistance: Float
        let size: SIMD3<Float>
        let yawDegrees: Float
    }

    nonisolated private static func giftSpecifications() -> [GiftSpecification] {
        [
            GiftSpecification(angleDegrees: 52.0, radialDistance: 0.0166, size: SIMD3<Float>(0.0068, 0.0054, 0.0060), yawDegrees: 22.0),
            GiftSpecification(angleDegrees: 128.0, radialDistance: 0.0168, size: SIMD3<Float>(0.0074, 0.0048, 0.0056), yawDegrees: -28.0),
            GiftSpecification(angleDegrees: 200.0, radialDistance: 0.0172, size: SIMD3<Float>(0.0058, 0.0062, 0.0058), yawDegrees: 14.0),
            GiftSpecification(angleDegrees: 274.0, radialDistance: 0.0170, size: SIMD3<Float>(0.0072, 0.0050, 0.0062), yawDegrees: 8.0),
            GiftSpecification(angleDegrees: 342.0, radialDistance: 0.0164, size: SIMD3<Float>(0.0060, 0.0044, 0.0054), yawDegrees: -35.0)
        ]
    }

    private func buildGiftBoxes(device: MTLDevice) {
        let specs = Self.giftSpecifications()
        let palettes = theme.giftPalettes

        var boxVertices: [StageVertex] = []
        var boxIndices: [UInt32] = []
        var ribbonVertices: [StageVertex] = []
        var ribbonIndices: [UInt32] = []

        for (giftIdx, spec) in specs.enumerated() {
            let palette = palettes[giftIdx % max(palettes.count, 1)]
            let angleRad = spec.angleDegrees * (.pi / 180.0)
            let yawRad = spec.yawDegrees * (.pi / 180.0)
            let centerXZ = SIMD3<Float>(spec.radialDistance * cos(angleRad), 0.0, spec.radialDistance * sin(angleRad))
            let giftTransform = Self.translationMatrix(centerXZ) * Self.rotationYMatrix(yawRad)

            let boxW = spec.size.x
            let boxH = spec.size.y
            let boxD = spec.size.z

            let lidHeight = boxH * 0.22
            let bodyHeight = boxH - lidHeight
            Self.appendTransformedBox(
                center: SIMD3<Float>(0.0, bodyHeight * 0.5, 0.0),
                size: SIMD3<Float>(boxW, bodyHeight, boxD),
                color: palette.box,
                transform: giftTransform,
                vertices: &boxVertices,
                indices: &boxIndices
            )
            let lidColor = SIMD4<Float>(
                min(palette.box.x * 1.07, 1.0),
                min(palette.box.y * 1.07, 1.0),
                min(palette.box.z * 1.07, 1.0),
                1.0
            )
            Self.appendTransformedBox(
                center: SIMD3<Float>(0.0, bodyHeight + lidHeight * 0.5, 0.0),
                size: SIMD3<Float>(boxW + 0.00038, lidHeight, boxD + 0.00038),
                color: lidColor,
                transform: giftTransform,
                vertices: &boxVertices,
                indices: &boxIndices
            )

            let ribbonWidth = min(boxW, boxD) * 0.19
            let ribbonOutset: Float = 0.00028
            Self.appendTransformedBox(
                center: SIMD3<Float>(0.0, boxH * 0.5 + 0.00012, 0.0),
                size: SIMD3<Float>(ribbonWidth, boxH + 0.00020, boxD + 0.00038 + ribbonOutset),
                color: palette.ribbon,
                transform: giftTransform,
                vertices: &ribbonVertices,
                indices: &ribbonIndices
            )
            Self.appendTransformedBox(
                center: SIMD3<Float>(0.0, boxH * 0.5 + 0.00012, 0.0),
                size: SIMD3<Float>(boxW + 0.00038 + ribbonOutset, boxH + 0.00020, ribbonWidth),
                color: palette.ribbon,
                transform: giftTransform,
                vertices: &ribbonVertices,
                indices: &ribbonIndices
            )

            let knotSize = ribbonWidth * 1.05
            Self.appendTransformedBox(
                center: SIMD3<Float>(0.0, boxH + knotSize * 0.42, 0.0),
                size: SIMD3<Float>(knotSize, knotSize * 0.72, knotSize),
                color: palette.ribbon,
                transform: giftTransform,
                vertices: &ribbonVertices,
                indices: &ribbonIndices
            )

            let loopReach = min(boxW, boxD) * 0.30
            let loopHeight = min(boxW, boxD) * 0.24
            let loopBandWidth = ribbonWidth * 0.78
            let loopBandThick: Float = 0.00022
            for loopIdx in 0..<4 {
                let loopYaw = (Float(loopIdx) * 0.5 + 0.25) * Float.pi
                let loopTransform = giftTransform
                    * Self.translationMatrix(SIMD3<Float>(0.0, boxH + 0.00020, 0.0))
                    * Self.rotationYMatrix(loopYaw)
                Self.appendBowLoop(
                    reach: loopReach,
                    archHeight: loopHeight,
                    bandWidth: loopBandWidth,
                    bandThick: loopBandThick,
                    color: palette.ribbon,
                    transform: loopTransform,
                    vertices: &ribbonVertices,
                    indices: &ribbonIndices
                )
            }
        }

        var boxMaterial = StageMaterial()
        boxMaterial.baseColor = SIMD4<Float>(1.0, 1.0, 1.0, 1.0)
        boxMaterial.metallic = 0.14
        boxMaterial.roughness = 0.34
        boxMaterial.usesVertexColor = true
        boxMaterial.hologramTint = nil

        giftBoxesNode.mesh = ProceduralPrimitives.makeMesh(
            device: device,
            vertices: boxVertices,
            indices: boxIndices,
            primitiveType: .triangle,
            material: boxMaterial
        )

        var ribbonMaterial = StageMaterial()
        ribbonMaterial.baseColor = SIMD4<Float>(1.0, 1.0, 1.0, 1.0)
        ribbonMaterial.metallic = 0.82
        ribbonMaterial.roughness = 0.20
        ribbonMaterial.usesVertexColor = true
        ribbonMaterial.hologramTint = nil

        giftRibbonsNode.mesh = ProceduralPrimitives.makeMesh(
            device: device,
            vertices: ribbonVertices,
            indices: ribbonIndices,
            primitiveType: .triangle,
            material: ribbonMaterial
        )
    }

    private static func appendBowLoop(
        reach: Float,
        archHeight: Float,
        bandWidth: Float,
        bandThick: Float,
        color: SIMD4<Float>,
        transform: simd_float4x4,
        vertices: inout [StageVertex],
        indices: inout [UInt32]
    ) {
        let segCount = 6
        var centers: [SIMD3<Float>] = []
        centers.reserveCapacity(segCount + 1)
        for segIdx in 0...segCount {
            let angle = (Float(segIdx) / Float(segCount)) * Float.pi
            let radialX = sin(angle) * reach
            let heightY = (0.5 - 0.5 * cos(angle * 2.0)) * archHeight * 0.72 + sin(angle) * archHeight * 0.55
            centers.append(SIMD3<Float>(radialX, heightY, 0.0))
        }

        for segIdx in 0..<segCount {
            let startPt = centers[segIdx]
            let endPt = centers[segIdx + 1]
            let midPt = 0.5 * (startPt + endPt)
            let segVec = endPt - startPt
            let segLen = simd_length(segVec)
            guard segLen > 1e-6 else { continue }
            let segDir = segVec / segLen
            let segPitch = atan2(segDir.y, segDir.x)
            let localRotZ = simd_float4x4(columns: (
                SIMD4<Float>(cos(segPitch), sin(segPitch), 0.0, 0.0),
                SIMD4<Float>(-sin(segPitch), cos(segPitch), 0.0, 0.0),
                SIMD4<Float>(0.0, 0.0, 1.0, 0.0),
                SIMD4<Float>(midPt, 1.0)
            ))
            Self.appendTransformedBox(
                center: .zero,
                size: SIMD3<Float>(segLen * 1.12, bandThick, bandWidth),
                color: color,
                transform: transform * localRotZ,
                vertices: &vertices,
                indices: &indices
            )
        }
    }

    // MARK: - 9. Cross-Crease 3D Snow (220 Crystal Snowflakes Matching `snowVertex`)

    private func buildSnow(device: MTLDevice) {
        var rng = DeterministicRNG(seed: 0x2026_1225_0004)
        var vertices: [StageVertex] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity(Self.targetSnowCount)
        indices.reserveCapacity(Self.targetSnowCount)

        for flakeIdx in 0..<Self.targetSnowCount {
            let posX = rng.nextRange(-0.054, 0.054)
            let posY = rng.nextRange(0.001, 0.088)
            let posZ = rng.nextRange(-0.036, 0.068)

            // Exact `snowVertex` channel layout:
            // normal = (fallSpeed, swayFreq, swayAmp, 0)
            // tangent = (spinSpeed, initialAngle, basePixelSize, 1)
            // uvAndPad = (phase, flakeStyle, 0, 0)
            let fallSpeed = rng.nextRange(0.0085, 0.0175)
            let swayFreq = rng.nextRange(0.90, 2.15)
            let swayAmp = rng.nextRange(0.0018, 0.0046)

            let spinSpeed = rng.nextRange(-1.35, 1.35)
            let initialAngle = rng.nextRange(0.0, Float.pi * 2.0)
            let basePixelSize = rng.nextRange(6.5, 14.5)

            let phase = rng.nextRange(0.0, Float.pi * 2.0)
            let flakeStyle = rng.nextUnitFloat()
            let brightness = rng.nextRange(0.80, 1.00)
            let alphaScale = rng.nextRange(0.65, 1.00)

            vertices.append(StageVertex(
                position: SIMD4<Float>(posX, posY, posZ, 1.0),
                normal: SIMD4<Float>(fallSpeed, swayFreq, swayAmp, 0.0),
                tangent: SIMD4<Float>(spinSpeed, initialAngle, basePixelSize, 1.0),
                uvAndPad: SIMD4<Float>(phase, flakeStyle, 0.0, 0.0),
                color: SIMD4<Float>(brightness, brightness, brightness, alphaScale)
            ))
            indices.append(UInt32(flakeIdx))
        }

        var snowMaterial = StageMaterial()
        snowMaterial.baseColor = theme.snowTint
        snowMaterial.opacity = 1.0
        snowMaterial.usesVertexColor = true
        snowMaterial.unlit = true
        snowMaterial.doubleSided = true
        snowMaterial.snowBoxParams = SIMD2<Float>(0.001, 0.087)

        snowNode.mesh = ProceduralPrimitives.makeMesh(
            device: device,
            vertices: vertices,
            indices: indices,
            primitiveType: .point,
            material: snowMaterial
        )
    }

    // MARK: - 10. Ambient Floating Motes (44 Motes)

    private func buildMotes(device: MTLDevice) {
        guard let mesh = ProceduralPrimitives.makeMotes(
            device: device,
            count: Self.targetMoteCount,
            seed: 0x2026_1225
        ) else {
            return
        }
        let accent = theme.accentLinearRGB
        for subIdx in 0..<mesh.submeshes.count {
            mesh.submeshes[subIdx].material.baseColor = SIMD4<Float>(accent.x, accent.y, accent.z, 0.80)
            mesh.submeshes[subIdx].material.blendMode = .additive
        }
        motesNode.mesh = mesh
    }

    // MARK: - 11. Customizable 3D Floating Greeting Card Billboard

    private func buildGreetingBillboard(device: MTLDevice) {
        guard let texture = ProceduralPrimitives.makeGreetingCardTexture(
            device: device,
            title: greetingTitle,
            subtitle: greetingSubtitle,
            accentRGBA: theme.greetingAccentRGBA
        ) else {
            return
        }
        greetingBillboardNode.mesh = ProceduralPrimitives.makeBillboardQuad(
            device: device,
            width: 0.040,
            height: 0.0125,
            texture: texture
        )
    }

    // MARK: - Low-Level Geometry & Matrix Helpers

    private static func appendColoredSphere(
        center: SIMD3<Float>,
        radius: Float,
        rings: Int,
        segments: Int,
        color: SIMD4<Float>,
        vertices: inout [StageVertex],
        indices: inout [UInt32]
    ) {
        let ringCount = max(4, rings)
        let segCount = max(6, segments)
        let baseIdx = UInt32(vertices.count)
        let stride = segCount + 1

        for ringIdx in 0...ringCount {
            let vCoord = Float(ringIdx) / Float(ringCount)
            let phi = vCoord * Float.pi
            let sinPhi = sin(phi)
            let cosPhi = cos(phi)

            for segIdx in 0...segCount {
                let uCoord = Float(segIdx) / Float(segCount)
                let theta = uCoord * Float.pi * 2.0
                let cosTheta = cos(theta)
                let sinTheta = sin(theta)

                let normal = SIMD3<Float>(sinPhi * cosTheta, cosPhi, sinPhi * sinTheta)
                let tangent = SIMD4<Float>(-sinTheta, 0.0, cosTheta, 1.0)
                vertices.append(StageVertex(
                    position: center + normal * radius,
                    normal: normal,
                    tangent: tangent,
                    uv0: SIMD2<Float>(uCoord, vCoord),
                    color: color
                ))
            }
        }

        for ringIdx in 0..<ringCount {
            for segIdx in 0..<segCount {
                let idxA = baseIdx + UInt32(ringIdx * stride + segIdx)
                let idxB = baseIdx + UInt32((ringIdx + 1) * stride + segIdx)
                let idxC = baseIdx + UInt32((ringIdx + 1) * stride + segIdx + 1)
                let idxD = baseIdx + UInt32(ringIdx * stride + segIdx + 1)
                indices.append(contentsOf: [idxA, idxD, idxB, idxD, idxC, idxB])
            }
        }
    }

    private static func appendColoredCylinder(
        baseCenter: SIMD3<Float>,
        radius: Float,
        height: Float,
        segments: Int,
        color: SIMD4<Float>,
        vertices: inout [StageVertex],
        indices: inout [UInt32]
    ) {
        let segCount = max(6, segments)
        let sideBase = UInt32(vertices.count)
        let yMin = baseCenter.y
        let yMax = baseCenter.y + height

        for segIdx in 0...segCount {
            let uCoord = Float(segIdx) / Float(segCount)
            let theta = uCoord * Float.pi * 2.0
            let cosTheta = cos(theta)
            let sinTheta = sin(theta)
            let normal = SIMD3<Float>(cosTheta, 0.0, sinTheta)
            let tangent = SIMD4<Float>(-sinTheta, 0.0, cosTheta, 1.0)

            vertices.append(StageVertex(
                position: SIMD3<Float>(baseCenter.x + radius * cosTheta, yMin, baseCenter.z + radius * sinTheta),
                normal: normal,
                tangent: tangent,
                uv0: SIMD2<Float>(uCoord, 1.0),
                color: color
            ))
            vertices.append(StageVertex(
                position: SIMD3<Float>(baseCenter.x + radius * cosTheta, yMax, baseCenter.z + radius * sinTheta),
                normal: normal,
                tangent: tangent,
                uv0: SIMD2<Float>(uCoord, 0.0),
                color: color
            ))
        }

        for segIdx in 0..<segCount {
            let idx0 = sideBase + UInt32(segIdx * 2)
            let idx1 = idx0 + 1
            let idx2 = idx0 + 2
            let idx3 = idx0 + 3
            indices.append(contentsOf: [idx0, idx1, idx3, idx0, idx3, idx2])
        }

        let topCenterIdx = UInt32(vertices.count)
        vertices.append(StageVertex(
            position: SIMD3<Float>(baseCenter.x, yMax, baseCenter.z),
            normal: SIMD3<Float>(0.0, 1.0, 0.0),
            tangent: SIMD4<Float>(1.0, 0.0, 0.0, 1.0),
            uv0: SIMD2<Float>(0.5, 0.5),
            color: color
        ))
        let topRingBase = UInt32(vertices.count)
        for segIdx in 0...segCount {
            let theta = (Float(segIdx) / Float(segCount)) * Float.pi * 2.0
            vertices.append(StageVertex(
                position: SIMD3<Float>(baseCenter.x + radius * cos(theta), yMax, baseCenter.z + radius * sin(theta)),
                normal: SIMD3<Float>(0.0, 1.0, 0.0),
                tangent: SIMD4<Float>(1.0, 0.0, 0.0, 1.0),
                uv0: SIMD2<Float>(0.5, 0.5),
                color: color
            ))
        }
        for segIdx in 0..<segCount {
            indices.append(contentsOf: [topCenterIdx, topRingBase + UInt32(segIdx + 1), topRingBase + UInt32(segIdx)])
        }
    }

    private static func appendTransformedBox(
        center: SIMD3<Float>,
        size: SIMD3<Float>,
        color: SIMD4<Float>,
        transform: simd_float4x4,
        vertices: inout [StageVertex],
        indices: inout [UInt32]
    ) {
        let halfX = size.x * 0.5
        let halfY = size.y * 0.5
        let halfZ = size.z * 0.5
        let minX = center.x - halfX
        let maxX = center.x + halfX
        let minY = center.y - halfY
        let maxY = center.y + halfY
        let minZ = center.z - halfZ
        let maxZ = center.z + halfZ

        let rot3 = simd_float3x3(columns: (
            SIMD3<Float>(transform.columns.0.x, transform.columns.0.y, transform.columns.0.z),
            SIMD3<Float>(transform.columns.1.x, transform.columns.1.y, transform.columns.1.z),
            SIMD3<Float>(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z)
        ))

        func transformPoint(_ localPos: SIMD3<Float>) -> SIMD3<Float> {
            let world4 = transform * SIMD4<Float>(localPos, 1.0)
            return SIMD3<Float>(world4.x, world4.y, world4.z)
        }

        func emitFace(
            _ pt0: SIMD3<Float>,
            _ pt1: SIMD3<Float>,
            _ pt2: SIMD3<Float>,
            _ pt3: SIMD3<Float>,
            localNormal: SIMD3<Float>,
            shade: Float
        ) {
            let worldNormal = simd_normalize(rot3 * localNormal)
            let faceColor = SIMD4<Float>(
                min(color.x * shade, 1.0),
                min(color.y * shade, 1.0),
                min(color.z * shade, 1.0),
                color.w
            )
            let baseIdx = UInt32(vertices.count)
            vertices.append(StageVertex(position: transformPoint(pt0), normal: worldNormal, uv0: SIMD2<Float>(0, 1), color: faceColor))
            vertices.append(StageVertex(position: transformPoint(pt1), normal: worldNormal, uv0: SIMD2<Float>(1, 1), color: faceColor))
            vertices.append(StageVertex(position: transformPoint(pt2), normal: worldNormal, uv0: SIMD2<Float>(1, 0), color: faceColor))
            vertices.append(StageVertex(position: transformPoint(pt3), normal: worldNormal, uv0: SIMD2<Float>(0, 0), color: faceColor))
            indices.append(contentsOf: [baseIdx, baseIdx + 1, baseIdx + 2, baseIdx, baseIdx + 2, baseIdx + 3])
        }

        emitFace(SIMD3(minX, minY, maxZ), SIMD3(maxX, minY, maxZ), SIMD3(maxX, maxY, maxZ), SIMD3(minX, maxY, maxZ), localNormal: SIMD3(0, 0, 1), shade: 1.00)
        emitFace(SIMD3(maxX, minY, minZ), SIMD3(minX, minY, minZ), SIMD3(minX, maxY, minZ), SIMD3(maxX, maxY, minZ), localNormal: SIMD3(0, 0, -1), shade: 0.94)
        emitFace(SIMD3(maxX, minY, maxZ), SIMD3(maxX, minY, minZ), SIMD3(maxX, maxY, minZ), SIMD3(maxX, maxY, maxZ), localNormal: SIMD3(1, 0, 0), shade: 0.96)
        emitFace(SIMD3(minX, minY, minZ), SIMD3(minX, minY, maxZ), SIMD3(minX, maxY, maxZ), SIMD3(minX, maxY, minZ), localNormal: SIMD3(-1, 0, 0), shade: 0.96)
        emitFace(SIMD3(minX, maxY, maxZ), SIMD3(maxX, maxY, maxZ), SIMD3(maxX, maxY, minZ), SIMD3(minX, maxY, minZ), localNormal: SIMD3(0, 1, 0), shade: 1.05)
        emitFace(SIMD3(minX, minY, minZ), SIMD3(maxX, minY, minZ), SIMD3(maxX, minY, maxZ), SIMD3(minX, minY, maxZ), localNormal: SIMD3(0, -1, 0), shade: 0.78)
    }

    private static func wrapAngle(_ radians: Float) -> Float {
        let twoPi = Float.pi * 2.0
        var wrapped = radians.truncatingRemainder(dividingBy: twoPi)
        if wrapped > Float.pi {
            wrapped -= twoPi
        } else if wrapped < -Float.pi {
            wrapped += twoPi
        }
        return wrapped
    }

    private static func translationMatrix(_ offset: SIMD3<Float>) -> simd_float4x4 {
        var mat = matrix_identity_float4x4
        mat.columns.3 = SIMD4<Float>(offset.x, offset.y, offset.z, 1.0)
        return mat
    }

    private static func scaleMatrix(_ scale: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(diagonal: SIMD4<Float>(scale.x, scale.y, scale.z, 1.0))
    }

    private static func rotationYMatrix(_ radians: Float) -> simd_float4x4 {
        let cosVal = cos(radians)
        let sinVal = sin(radians)
        return simd_float4x4(columns: (
            SIMD4<Float>(cosVal, 0.0, -sinVal, 0.0),
            SIMD4<Float>(0.0, 1.0, 0.0, 0.0),
            SIMD4<Float>(sinVal, 0.0, cosVal, 0.0),
            SIMD4<Float>(0.0, 0.0, 0.0, 1.0)
        ))
    }
}
