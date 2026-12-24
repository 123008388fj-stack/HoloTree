import CoreGraphics
import CoreText
import Foundation
import Metal
import UIKit
import simd

// MARK: - Core Stage Enums & Interaction

public enum StageLook: String, CaseIterable, Codable, Sendable {
    case solid
    case hologram

    public var displayName: String {
        switch self {
        case .solid: return "Solid"
        case .hologram: return "Hologram"
        }
    }
}

public enum StageBlendMode: UInt32, Sendable {
    case standard = 0
    case additive = 1
}

public enum StagePassTag: Sendable {
    case stageGrid
    case opaque
    case translucent
    case wireframe
    case billboard
    case mote
    case lightHalo
    case snow
}

public enum DragPhase: Sendable {
    case began
    case changed
    case ended
}

struct StageInteractionContext: Sendable {
    let geometry: FoldedStageGeometry
    let normalizedFloorPoint: SIMD2<Float>
    let normalizedFloorDelta: SIMD2<Float>
    let phase: DragPhase
}

// MARK: - Canonical GPU Vertex Format (Exact 80 Bytes)

public struct StageVertex: Sendable {
    public var position: SIMD4<Float>
    public var normal: SIMD4<Float>
    public var tangent: SIMD4<Float>
    public var uvAndPad: SIMD4<Float>
    public var color: SIMD4<Float>

    public init(
        position: SIMD4<Float>,
        normal: SIMD4<Float>,
        tangent: SIMD4<Float>,
        uvAndPad: SIMD4<Float>,
        color: SIMD4<Float>
    ) {
        self.position = position
        self.normal = normal
        self.tangent = tangent
        self.uvAndPad = uvAndPad
        self.color = color
    }

    public init(
        position: SIMD3<Float>,
        normal: SIMD3<Float> = SIMD3<Float>(0, 1, 0),
        tangent: SIMD4<Float> = SIMD4<Float>(1, 0, 0, 1),
        uv0: SIMD2<Float> = .zero,
        color: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1)
    ) {
        self.position = SIMD4<Float>(position.x, position.y, position.z, 1.0)
        self.normal = SIMD4<Float>(normal.x, normal.y, normal.z, 0.0)
        self.tangent = tangent
        self.uvAndPad = SIMD4<Float>(uv0.x, uv0.y, 0.0, 0.0)
        self.color = color
    }

    public var position3: SIMD3<Float> {
        get { SIMD3<Float>(position.x, position.y, position.z) }
        set { position = SIMD4<Float>(newValue.x, newValue.y, newValue.z, 1.0) }
    }

    public var normal3: SIMD3<Float> {
        get { SIMD3<Float>(normal.x, normal.y, normal.z) }
        set { normal = SIMD4<Float>(newValue.x, newValue.y, newValue.z, 0.0) }
    }

    public var uv0: SIMD2<Float> {
        get { SIMD2<Float>(uvAndPad.x, uvAndPad.y) }
        set { uvAndPad = SIMD4<Float>(newValue.x, newValue.y, uvAndPad.z, uvAndPad.w) }
    }
}

// MARK: - Materials, Meshes & Scene Graph

public enum StageAlphaMode: UInt32, Codable, Sendable {
    case opaque = 0
    case mask = 1
    case blend = 2
}

public struct StageMaterial: @unchecked Sendable {
    public var baseColor: SIMD4<Float> = SIMD4<Float>(0.82, 0.85, 0.90, 1.0)
    public var metallic: Float = 0.05
    public var roughness: Float = 0.42
    public var emissive: SIMD3<Float> = .zero
    public var opacity: Float = 1.0
    public var alphaMode: StageAlphaMode = .opaque
    public var alphaCutoff: Float = 0.5
    public var doubleSided: Bool = false
    public var usesVertexColor: Bool = false
    public var unlit: Bool = false
    public var hologramTint: SIMD3<Float>? = nil
    public var albedoTexture: MTLTexture? = nil
    public var normalTexture: MTLTexture? = nil
    public var roughnessTexture: MTLTexture? = nil
    public var metallicTexture: MTLTexture? = nil
    public var emissiveTexture: MTLTexture? = nil
    public var blendMode: StageBlendMode = .standard
    public var twinkleEnabled: Bool = false
    public var lightingModeIndex: UInt32 = 2
    public var starFlareEnabled: Bool = false
    public var snowBoxParams: SIMD2<Float> = SIMD2<Float>(0.002, 0.088)

    public init(
        baseColor: SIMD4<Float> = SIMD4<Float>(0.82, 0.85, 0.90, 1.0),
        metallic: Float = 0.05,
        roughness: Float = 0.42,
        emissive: SIMD3<Float> = .zero,
        opacity: Float = 1.0,
        alphaMode: StageAlphaMode = .opaque,
        alphaCutoff: Float = 0.5,
        doubleSided: Bool = false,
        usesVertexColor: Bool = false,
        unlit: Bool = false,
        hologramTint: SIMD3<Float>? = nil,
        albedoTexture: MTLTexture? = nil,
        normalTexture: MTLTexture? = nil,
        roughnessTexture: MTLTexture? = nil,
        metallicTexture: MTLTexture? = nil,
        emissiveTexture: MTLTexture? = nil,
        blendMode: StageBlendMode = .standard,
        twinkleEnabled: Bool = false,
        lightingModeIndex: UInt32 = 2,
        starFlareEnabled: Bool = false,
        snowBoxParams: SIMD2<Float> = SIMD2<Float>(0.002, 0.088)
    ) {
        self.baseColor = baseColor
        self.metallic = metallic
        self.roughness = roughness
        self.emissive = emissive
        self.opacity = opacity
        self.alphaMode = alphaMode
        self.alphaCutoff = alphaCutoff
        self.doubleSided = doubleSided
        self.usesVertexColor = usesVertexColor
        self.unlit = unlit
        self.hologramTint = hologramTint
        self.albedoTexture = albedoTexture
        self.normalTexture = normalTexture
        self.roughnessTexture = roughnessTexture
        self.metallicTexture = metallicTexture
        self.emissiveTexture = emissiveTexture
        self.blendMode = blendMode
        self.twinkleEnabled = twinkleEnabled
        self.lightingModeIndex = lightingModeIndex
        self.starFlareEnabled = starFlareEnabled
        self.snowBoxParams = snowBoxParams
    }
}

public struct StageSubmesh: @unchecked Sendable {
    public let indexBuffer: MTLBuffer
    public let indexCount: Int
    public let indexType: MTLIndexType
    public let primitiveType: MTLPrimitiveType
    public var material: StageMaterial

    public init(
        indexBuffer: MTLBuffer,
        indexCount: Int,
        indexType: MTLIndexType = .uint32,
        primitiveType: MTLPrimitiveType = .triangle,
        material: StageMaterial = StageMaterial()
    ) {
        self.indexBuffer = indexBuffer
        self.indexCount = indexCount
        self.indexType = indexType
        self.primitiveType = primitiveType
        self.material = material
    }
}

public final class StageMesh: @unchecked Sendable {
    public let vertexBuffer: MTLBuffer
    public let vertexCount: Int
    public var submeshes: [StageSubmesh]
    public let localBoundsMin: SIMD3<Float>
    public let localBoundsMax: SIMD3<Float>

    public init(
        vertexBuffer: MTLBuffer,
        vertexCount: Int,
        submeshes: [StageSubmesh],
        localBoundsMin: SIMD3<Float>,
        localBoundsMax: SIMD3<Float>
    ) {
        self.vertexBuffer = vertexBuffer
        self.vertexCount = vertexCount
        self.submeshes = submeshes
        self.localBoundsMin = localBoundsMin
        self.localBoundsMax = localBoundsMax
    }
}

public final class StageNode: @unchecked Sendable {
    public let id: UUID
    public var name: String
    public var localTransform: simd_float4x4
    public var mesh: StageMesh?
    public var children: [StageNode]
    public var isVisible: Bool
    public var castsShadow: Bool
    public var receivesReflection: Bool
    public var passTag: StagePassTag

    public init(
        name: String,
        localTransform: simd_float4x4 = matrix_identity_float4x4,
        mesh: StageMesh? = nil,
        children: [StageNode] = [],
        isVisible: Bool = true,
        castsShadow: Bool = true,
        receivesReflection: Bool = true,
        passTag: StagePassTag = .opaque
    ) {
        self.id = UUID()
        self.name = name
        self.localTransform = localTransform
        self.mesh = mesh
        self.children = children
        self.isVisible = isVisible
        self.castsShadow = castsShadow
        self.receivesReflection = receivesReflection
        self.passTag = passTag
    }

    public func worldBounds(parentTransform: simd_float4x4 = matrix_identity_float4x4) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        guard isVisible else { return nil }
        let worldTransform = parentTransform * localTransform

        var hasBounds = false
        var minPt = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var maxPt = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)

        if let mesh, mesh.vertexCount > 0 {
            let bMin = mesh.localBoundsMin
            let bMax = mesh.localBoundsMax
            let corners: [SIMD3<Float>] = [
                SIMD3<Float>(bMin.x, bMin.y, bMin.z),
                SIMD3<Float>(bMax.x, bMin.y, bMin.z),
                SIMD3<Float>(bMin.x, bMax.y, bMin.z),
                SIMD3<Float>(bMax.x, bMax.y, bMin.z),
                SIMD3<Float>(bMin.x, bMin.y, bMax.z),
                SIMD3<Float>(bMax.x, bMin.y, bMax.z),
                SIMD3<Float>(bMin.x, bMax.y, bMax.z),
                SIMD3<Float>(bMax.x, bMax.y, bMax.z)
            ]
            for corner in corners {
                let transformed = worldTransform * SIMD4<Float>(corner.x, corner.y, corner.z, 1.0)
                let point = SIMD3<Float>(transformed.x, transformed.y, transformed.z)
                if point.x.isFinite && point.y.isFinite && point.z.isFinite {
                    minPt = simd_min(minPt, point)
                    maxPt = simd_max(maxPt, point)
                    hasBounds = true
                }
            }
        }

        for child in children {
            if let childBounds = child.worldBounds(parentTransform: worldTransform) {
                minPt = simd_min(minPt, childBounds.min)
                maxPt = simd_max(maxPt, childBounds.max)
                hasBounds = true
            }
        }

        return hasBounds ? (minPt, maxPt) : nil
    }
}

// MARK: - StageContent Protocol

@MainActor
protocol StageContent: AnyObject {
    var id: String { get }
    var title: String { get }
    var rootNode: StageNode { get }
    var glowCenterStageXZ: SIMD2<Float> { get }
    var glowRadiusMeters: Float { get }
    var accentColor: SIMD3<Float> { get }

    func rebuildGeometryIfNeeded(device: MTLDevice, geometry: FoldedStageGeometry)
    func update(time: Float, dt: Float, geometry: FoldedStageGeometry, calibration: CalibrationSettings, look: StageLook)
    func handleFloorDrag(_ context: StageInteractionContext) -> Bool
}

// MARK: - Procedural Primitives

public enum ProceduralPrimitives {
    public static func makeMesh(
        device: MTLDevice,
        vertices: [StageVertex],
        indices: [UInt32],
        primitiveType: MTLPrimitiveType = .triangle,
        material: StageMaterial = StageMaterial()
    ) -> StageMesh? {
        guard !vertices.isEmpty, !indices.isEmpty else { return nil }

        var minPt = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var maxPt = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for vertex in vertices {
            let pos = vertex.position3
            minPt = simd_min(minPt, pos)
            maxPt = simd_max(maxPt, pos)
        }

        let vertexBytes = vertices.count * MemoryLayout<StageVertex>.stride
        let indexBytes = indices.count * MemoryLayout<UInt32>.stride

        guard let vertexBuffer = vertices.withUnsafeBytes({ raw in
            device.makeBuffer(bytes: raw.baseAddress!, length: vertexBytes, options: .storageModeShared)
        }) else {
            return nil
        }

        guard let indexBuffer = indices.withUnsafeBytes({ raw in
            device.makeBuffer(bytes: raw.baseAddress!, length: indexBytes, options: .storageModeShared)
        }) else {
            return nil
        }

        let submesh = StageSubmesh(
            indexBuffer: indexBuffer,
            indexCount: indices.count,
            indexType: .uint32,
            primitiveType: primitiveType,
            material: material
        )

        return StageMesh(
            vertexBuffer: vertexBuffer,
            vertexCount: vertices.count,
            submeshes: [submesh],
            localBoundsMin: minPt,
            localBoundsMax: maxPt
        )
    }

    public static func makeBox(
        device: MTLDevice,
        size: SIMD3<Float>,
        material: StageMaterial = StageMaterial(),
        pivotAtBottom: Bool = true
    ) -> StageMesh? {
        let halfX = size.x * 0.5
        let halfZ = size.z * 0.5
        let yMin: Float = pivotAtBottom ? 0.0 : -size.y * 0.5
        let yMax: Float = pivotAtBottom ? size.y : size.y * 0.5

        var vertices: [StageVertex] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity(24)
        indices.reserveCapacity(36)

        func addFace(
            _ p0: SIMD3<Float>,
            _ p1: SIMD3<Float>,
            _ p2: SIMD3<Float>,
            _ p3: SIMD3<Float>,
            normal: SIMD3<Float>,
            tangent: SIMD4<Float>
        ) {
            let base = UInt32(vertices.count)
            vertices.append(StageVertex(position: p0, normal: normal, tangent: tangent, uv0: SIMD2<Float>(0, 1)))
            vertices.append(StageVertex(position: p1, normal: normal, tangent: tangent, uv0: SIMD2<Float>(1, 1)))
            vertices.append(StageVertex(position: p2, normal: normal, tangent: tangent, uv0: SIMD2<Float>(1, 0)))
            vertices.append(StageVertex(position: p3, normal: normal, tangent: tangent, uv0: SIMD2<Float>(0, 0)))
            indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
        }

        addFace(
            SIMD3<Float>(-halfX, yMin, halfZ),
            SIMD3<Float>(halfX, yMin, halfZ),
            SIMD3<Float>(halfX, yMax, halfZ),
            SIMD3<Float>(-halfX, yMax, halfZ),
            normal: SIMD3<Float>(0, 0, 1),
            tangent: SIMD4<Float>(1, 0, 0, 1)
        )
        addFace(
            SIMD3<Float>(halfX, yMin, -halfZ),
            SIMD3<Float>(-halfX, yMin, -halfZ),
            SIMD3<Float>(-halfX, yMax, -halfZ),
            SIMD3<Float>(halfX, yMax, -halfZ),
            normal: SIMD3<Float>(0, 0, -1),
            tangent: SIMD4<Float>(-1, 0, 0, 1)
        )
        addFace(
            SIMD3<Float>(halfX, yMin, halfZ),
            SIMD3<Float>(halfX, yMin, -halfZ),
            SIMD3<Float>(halfX, yMax, -halfZ),
            SIMD3<Float>(halfX, yMax, halfZ),
            normal: SIMD3<Float>(1, 0, 0),
            tangent: SIMD4<Float>(0, 0, -1, 1)
        )
        addFace(
            SIMD3<Float>(-halfX, yMin, -halfZ),
            SIMD3<Float>(-halfX, yMin, halfZ),
            SIMD3<Float>(-halfX, yMax, halfZ),
            SIMD3<Float>(-halfX, yMax, -halfZ),
            normal: SIMD3<Float>(-1, 0, 0),
            tangent: SIMD4<Float>(0, 0, 1, 1)
        )
        addFace(
            SIMD3<Float>(-halfX, yMax, halfZ),
            SIMD3<Float>(halfX, yMax, halfZ),
            SIMD3<Float>(halfX, yMax, -halfZ),
            SIMD3<Float>(-halfX, yMax, -halfZ),
            normal: SIMD3<Float>(0, 1, 0),
            tangent: SIMD4<Float>(1, 0, 0, 1)
        )
        addFace(
            SIMD3<Float>(-halfX, yMin, -halfZ),
            SIMD3<Float>(halfX, yMin, -halfZ),
            SIMD3<Float>(halfX, yMin, halfZ),
            SIMD3<Float>(-halfX, yMin, halfZ),
            normal: SIMD3<Float>(0, -1, 0),
            tangent: SIMD4<Float>(1, 0, 0, 1)
        )

        return makeMesh(device: device, vertices: vertices, indices: indices, primitiveType: .triangle, material: material)
    }

    public static func makeCylinder(
        device: MTLDevice,
        radius: Float,
        height: Float,
        segments: Int = 20,
        material: StageMaterial = StageMaterial(),
        pivotAtBottom: Bool = true
    ) -> StageMesh? {
        let segCount = max(6, segments)
        let yMin: Float = pivotAtBottom ? 0.0 : -height * 0.5
        let yMax: Float = pivotAtBottom ? height : height * 0.5

        var vertices: [StageVertex] = []
        var indices: [UInt32] = []

        let sideBase = UInt32(vertices.count)
        for segIndex in 0...segCount {
            let uCoord = Float(segIndex) / Float(segCount)
            let theta = uCoord * Float.pi * 2.0
            let cosTheta = cos(theta)
            let sinTheta = sin(theta)
            let normal = SIMD3<Float>(cosTheta, 0, sinTheta)
            let tangent = SIMD4<Float>(-sinTheta, 0, cosTheta, 1)

            vertices.append(StageVertex(
                position: SIMD3<Float>(radius * cosTheta, yMin, radius * sinTheta),
                normal: normal,
                tangent: tangent,
                uv0: SIMD2<Float>(uCoord, 1.0)
            ))
            vertices.append(StageVertex(
                position: SIMD3<Float>(radius * cosTheta, yMax, radius * sinTheta),
                normal: normal,
                tangent: tangent,
                uv0: SIMD2<Float>(uCoord, 0.0)
            ))
        }

        for segIndex in 0..<segCount {
            let i0 = sideBase + UInt32(segIndex * 2)
            let i1 = i0 + 1
            let i2 = i0 + 2
            let i3 = i0 + 3
            indices.append(contentsOf: [i0, i1, i3, i0, i3, i2])
        }

        let topCenterIdx = UInt32(vertices.count)
        vertices.append(StageVertex(
            position: SIMD3<Float>(0, yMax, 0),
            normal: SIMD3<Float>(0, 1, 0),
            tangent: SIMD4<Float>(1, 0, 0, 1),
            uv0: SIMD2<Float>(0.5, 0.5)
        ))
        let topRingBase = UInt32(vertices.count)
        for segIndex in 0...segCount {
            let theta = (Float(segIndex) / Float(segCount)) * Float.pi * 2.0
            let cosTheta = cos(theta)
            let sinTheta = sin(theta)
            vertices.append(StageVertex(
                position: SIMD3<Float>(radius * cosTheta, yMax, radius * sinTheta),
                normal: SIMD3<Float>(0, 1, 0),
                tangent: SIMD4<Float>(1, 0, 0, 1),
                uv0: SIMD2<Float>(0.5 + 0.5 * cosTheta, 0.5 + 0.5 * sinTheta)
            ))
        }
        for segIndex in 0..<segCount {
            indices.append(contentsOf: [topCenterIdx, topRingBase + UInt32(segIndex + 1), topRingBase + UInt32(segIndex)])
        }

        let botCenterIdx = UInt32(vertices.count)
        vertices.append(StageVertex(
            position: SIMD3<Float>(0, yMin, 0),
            normal: SIMD3<Float>(0, -1, 0),
            tangent: SIMD4<Float>(1, 0, 0, 1),
            uv0: SIMD2<Float>(0.5, 0.5)
        ))
        let botRingBase = UInt32(vertices.count)
        for segIndex in 0...segCount {
            let theta = (Float(segIndex) / Float(segCount)) * Float.pi * 2.0
            let cosTheta = cos(theta)
            let sinTheta = sin(theta)
            vertices.append(StageVertex(
                position: SIMD3<Float>(radius * cosTheta, yMin, radius * sinTheta),
                normal: SIMD3<Float>(0, -1, 0),
                tangent: SIMD4<Float>(1, 0, 0, 1),
                uv0: SIMD2<Float>(0.5 + 0.5 * cosTheta, 0.5 - 0.5 * sinTheta)
            ))
        }
        for segIndex in 0..<segCount {
            indices.append(contentsOf: [botCenterIdx, botRingBase + UInt32(segIndex), botRingBase + UInt32(segIndex + 1)])
        }

        return makeMesh(device: device, vertices: vertices, indices: indices, primitiveType: .triangle, material: material)
    }

    public static func makeSphere(
        device: MTLDevice,
        radius: Float,
        rings: Int = 14,
        segments: Int = 20,
        material: StageMaterial = StageMaterial()
    ) -> StageMesh? {
        let ringCount = max(4, rings)
        let segCount = max(6, segments)

        var vertices: [StageVertex] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity((ringCount + 1) * (segCount + 1))

        for ringIdx in 0...ringCount {
            let vCoord = Float(ringIdx) / Float(ringCount)
            let phi = vCoord * Float.pi
            let sinPhi = sin(phi)
            let cosPhi = cos(phi)

            for segIdx in 0...segCount {
                let uCoord = Float(segIdx) / Float(segCount)
                let theta = uCoord * Float.pi * 2.0
                let sinTheta = sin(theta)
                let cosTheta = cos(theta)

                let normal = SIMD3<Float>(sinPhi * cosTheta, cosPhi, sinPhi * sinTheta)
                let tangent = SIMD4<Float>(-sinTheta, 0, cosTheta, 1)

                vertices.append(StageVertex(
                    position: normal * radius,
                    normal: normal,
                    tangent: tangent,
                    uv0: SIMD2<Float>(uCoord, vCoord)
                ))
            }
        }

        let rowStride = segCount + 1
        for ringIdx in 0..<ringCount {
            for segIdx in 0..<segCount {
                let idxA = UInt32(ringIdx * rowStride + segIdx)
                let idxB = UInt32((ringIdx + 1) * rowStride + segIdx)
                let idxC = UInt32((ringIdx + 1) * rowStride + segIdx + 1)
                let idxD = UInt32(ringIdx * rowStride + segIdx + 1)
                indices.append(contentsOf: [idxA, idxD, idxB, idxD, idxC, idxB])
            }
        }

        return makeMesh(device: device, vertices: vertices, indices: indices, primitiveType: .triangle, material: material)
    }

    public static func makeWireframeLines(
        device: MTLDevice,
        segments: [(SIMD3<Float>, SIMD3<Float>, SIMD4<Float>)],
        unlit: Bool = true
    ) -> StageMesh? {
        guard !segments.isEmpty else { return nil }

        var vertices: [StageVertex] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity(segments.count * 2)
        indices.reserveCapacity(segments.count * 2)

        for (startPos, endPos, color) in segments {
            let idx0 = UInt32(vertices.count)
            vertices.append(StageVertex(position: startPos, normal: SIMD3<Float>(0, 1, 0), uv0: .zero, color: color))
            vertices.append(StageVertex(position: endPos, normal: SIMD3<Float>(0, 1, 0), uv0: SIMD2<Float>(1, 0), color: color))
            indices.append(idx0)
            indices.append(idx0 + 1)
        }

        var mat = StageMaterial()
        mat.baseColor = SIMD4<Float>(1, 1, 1, 1)
        mat.usesVertexColor = true
        mat.unlit = unlit
        mat.doubleSided = true

        return makeMesh(device: device, vertices: vertices, indices: indices, primitiveType: .line, material: mat)
    }

    public static func makeExtrudedRibbon(
        device: MTLDevice,
        points: [SIMD3<Float>],
        thicknessZ: Float,
        thicknessY: Float,
        color: SIMD4<Float>,
        crestColor: SIMD4<Float>,
        material: StageMaterial = StageMaterial()
    ) -> StageMesh? {
        guard points.count >= 2 else { return nil }

        let pointCount = points.count
        let halfZ = max(thicknessZ * 0.5, 0.00025)
        let halfY = max(thicknessY * 0.5, 0.00025)
        let bevelZ = halfZ * 0.62

        var upVectors: [SIMD3<Float>] = []
        upVectors.reserveCapacity(pointCount)
        for idx in 0..<pointCount {
            let prev = points[max(0, idx - 1)]
            let next = points[min(pointCount - 1, idx + 1)]
            var tangent = next - prev
            tangent.z = 0
            let len = simd_length(tangent)
            if len < 1e-6 {
                upVectors.append(SIMD3<Float>(0, 1, 0))
            } else {
                tangent /= len
                var upVec = SIMD3<Float>(-tangent.y, tangent.x, 0)
                if upVec.y < 0 { upVec = -upVec }
                upVectors.append(simd_normalize(upVec))
            }
        }

        let frontCol = color
        let bottomCol = SIMD4<Float>(color.x * 0.68, color.y * 0.68, color.z * 0.72, color.w)
        let backCol = SIMD4<Float>(color.x * 0.84, color.y * 0.84, color.z * 0.88, color.w)

        let profileOffsets: [(Float, Float, SIMD4<Float>)] = [
            (halfY, -bevelZ, crestColor),
            (halfY, bevelZ, crestColor),
            (0.0, halfZ, frontCol),
            (-halfY, bevelZ, bottomCol),
            (-halfY, -bevelZ, bottomCol),
            (0.0, -halfZ, backCol)
        ]

        let ringCount = profileOffsets.count
        var rings: [[SIMD3<Float>]] = []
        rings.reserveCapacity(pointCount)
        for idx in 0..<pointCount {
            let center = points[idx]
            let upVec = upVectors[idx]
            var ring: [SIMD3<Float>] = []
            ring.reserveCapacity(ringCount)
            for (upOffset, zOffset, _) in profileOffsets {
                ring.append(center + upVec * upOffset + SIMD3<Float>(0, 0, zOffset))
            }
            rings.append(ring)
        }

        var vertices: [StageVertex] = []
        var indices: [UInt32] = []

        for face in 0..<ringCount {
            let nextFace = (face + 1) % ringCount
            let colorA = profileOffsets[face].2
            let colorB = profileOffsets[nextFace].2
            let faceColor = (colorA + colorB) * 0.5
            let useColor = (face == 0) ? crestColor : faceColor

            for idx in 0..<(pointCount - 1) {
                let p00 = rings[idx][face]
                let p01 = rings[idx][nextFace]
                let p10 = rings[idx + 1][face]
                let p11 = rings[idx + 1][nextFace]

                let edgeAcross = p01 - p00
                let edgeAlong = p10 - p00
                let rawNormal = simd_cross(edgeAcross, edgeAlong)
                let normalLen = simd_length(rawNormal)
                let normal = normalLen > 1e-7 ? (rawNormal / normalLen) : SIMD3<Float>(0, 1, 0)
                let tangLen = simd_length(edgeAlong)
                let tangDir = tangLen > 1e-7 ? (edgeAlong / tangLen) : SIMD3<Float>(1, 0, 0)
                let tangent = SIMD4<Float>(tangDir.x, tangDir.y, tangDir.z, 1)

                let u0 = Float(idx) / Float(pointCount - 1)
                let u1 = Float(idx + 1) / Float(pointCount - 1)
                let v0 = Float(face) / Float(ringCount)
                let v1 = Float(face + 1) / Float(ringCount)

                let base = UInt32(vertices.count)
                vertices.append(StageVertex(position: p00, normal: normal, tangent: tangent, uv0: SIMD2<Float>(u0, v0), color: useColor))
                vertices.append(StageVertex(position: p01, normal: normal, tangent: tangent, uv0: SIMD2<Float>(u0, v1), color: useColor))
                vertices.append(StageVertex(position: p11, normal: normal, tangent: tangent, uv0: SIMD2<Float>(u1, v1), color: useColor))
                vertices.append(StageVertex(position: p10, normal: normal, tangent: tangent, uv0: SIMD2<Float>(u1, v0), color: useColor))

                indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
            }
        }

        do {
            let center = points[0]
            let tanDir = simd_normalize(points[1] - points[0])
            let capNormal = -tanDir
            let capBase = UInt32(vertices.count)
            vertices.append(StageVertex(position: center, normal: capNormal, uv0: SIMD2<Float>(0.5, 0.5), color: color))
            for ringIdx in 0..<ringCount {
                vertices.append(StageVertex(position: rings[0][ringIdx], normal: capNormal, uv0: .zero, color: profileOffsets[ringIdx].2))
            }
            for ringIdx in 0..<ringCount {
                let cur = capBase + 1 + UInt32(ringIdx)
                let nxt = capBase + 1 + UInt32((ringIdx + 1) % ringCount)
                indices.append(contentsOf: [capBase, cur, nxt])
            }
        }

        do {
            let center = points[pointCount - 1]
            let tanDir = simd_normalize(points[pointCount - 1] - points[pointCount - 2])
            let capNormal = tanDir
            let capBase = UInt32(vertices.count)
            vertices.append(StageVertex(position: center, normal: capNormal, uv0: SIMD2<Float>(0.5, 0.5), color: crestColor))
            for ringIdx in 0..<ringCount {
                vertices.append(StageVertex(position: rings[pointCount - 1][ringIdx], normal: capNormal, uv0: .zero, color: profileOffsets[ringIdx].2))
            }
            for ringIdx in 0..<ringCount {
                let cur = capBase + 1 + UInt32(ringIdx)
                let nxt = capBase + 1 + UInt32((ringIdx + 1) % ringCount)
                indices.append(contentsOf: [capBase, nxt, cur])
            }
        }

        var mat = material
        mat.baseColor = SIMD4<Float>(1, 1, 1, 1)
        mat.usesVertexColor = true

        return makeMesh(device: device, vertices: vertices, indices: indices, primitiveType: .triangle, material: mat)
    }

    public static func makeAreaCurtain(
        device: MTLDevice,
        points: [SIMD3<Float>],
        floorY: Float,
        topColor: SIMD4<Float>,
        bottomColor: SIMD4<Float>
    ) -> StageMesh? {
        guard points.count >= 2 else { return nil }

        let pointCount = points.count
        var vertices: [StageVertex] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity(pointCount * 2)
        indices.reserveCapacity((pointCount - 1) * 6)

        for idx in 0..<pointCount {
            let point = points[idx]
            let uCoord = Float(idx) / Float(pointCount - 1)
            let topPos = point
            let botPos = SIMD3<Float>(point.x, floorY, point.z)
            let normal = SIMD3<Float>(0, 0, 1)

            vertices.append(StageVertex(position: botPos, normal: normal, uv0: SIMD2<Float>(uCoord, 1.0), color: bottomColor))
            vertices.append(StageVertex(position: topPos, normal: normal, uv0: SIMD2<Float>(uCoord, 0.0), color: topColor))
        }

        for idx in 0..<(pointCount - 1) {
            let b0 = UInt32(idx * 2)
            let t0 = b0 + 1
            let b1 = b0 + 2
            let t1 = b0 + 3
            indices.append(contentsOf: [b0, b1, t1, b0, t1, t0])
        }

        var mat = StageMaterial()
        mat.baseColor = SIMD4<Float>(1, 1, 1, 1)
        mat.opacity = 1.0
        mat.doubleSided = true
        mat.usesVertexColor = true
        mat.unlit = true

        return makeMesh(device: device, vertices: vertices, indices: indices, primitiveType: .triangle, material: mat)
    }

    public static func makeBillboardQuad(
        device: MTLDevice,
        width: Float,
        height: Float,
        texture: MTLTexture
    ) -> StageMesh? {
        let halfW = width * 0.5
        let halfH = height * 0.5
        let normal = SIMD3<Float>(0, 0, 1)
        let tangent = SIMD4<Float>(1, 0, 0, 1)

        let vertices: [StageVertex] = [
            StageVertex(position: SIMD3<Float>(-halfW, -halfH, 0), normal: normal, tangent: tangent, uv0: SIMD2<Float>(0, 1)),
            StageVertex(position: SIMD3<Float>(halfW, -halfH, 0), normal: normal, tangent: tangent, uv0: SIMD2<Float>(1, 1)),
            StageVertex(position: SIMD3<Float>(halfW, halfH, 0), normal: normal, tangent: tangent, uv0: SIMD2<Float>(1, 0)),
            StageVertex(position: SIMD3<Float>(-halfW, halfH, 0), normal: normal, tangent: tangent, uv0: SIMD2<Float>(0, 0))
        ]
        let indices: [UInt32] = [0, 1, 2, 0, 2, 3]

        var mat = StageMaterial()
        mat.baseColor = SIMD4<Float>(1, 1, 1, 1)
        mat.opacity = 1.0
        mat.doubleSided = true
        mat.unlit = true
        mat.albedoTexture = texture

        return makeMesh(device: device, vertices: vertices, indices: indices, primitiveType: .triangle, material: mat)
    }

    public static func makeMotes(
        device: MTLDevice,
        count: Int = 70,
        seed: UInt64 = 42
    ) -> StageMesh? {
        guard count > 0 else { return nil }

        var rngState = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
        func nextUnitFloat() -> Float {
            rngState &+= 0x9E37_79B9_7F4A_7C15
            var mixed = rngState
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            mixed = mixed ^ (mixed >> 31)
            return Float(mixed & 0x00FF_FFFF) / Float(0x0100_0000)
        }

        var vertices: [StageVertex] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity(count)
        indices.reserveCapacity(count)

        for idx in 0..<count {
            let posX = (nextUnitFloat() * 2.0 - 1.0) * 0.048
            let posY = 0.005 + nextUnitFloat() * 0.052
            let posZ = 0.006 + nextUnitFloat() * 0.058

            let phase = nextUnitFloat() * Float.pi * 2.0
            let sizeScale = 0.7 + nextUnitFloat() * 0.9
            let driftSpeed = 0.35 + nextUnitFloat() * 0.65
            let brightness = 0.45 + nextUnitFloat() * 0.55

            vertices.append(StageVertex(
                position: SIMD3<Float>(posX, posY, posZ),
                normal: SIMD3<Float>(driftSpeed, 1.0, 0.0),
                tangent: SIMD4<Float>(1, 0, 0, 1),
                uv0: SIMD2<Float>(phase, sizeScale),
                color: SIMD4<Float>(brightness, brightness, brightness, 0.55 + 0.35 * brightness)
            ))
            indices.append(UInt32(idx))
        }

        var mat = StageMaterial()
        mat.baseColor = SIMD4<Float>(1, 1, 1, 1)
        mat.usesVertexColor = true
        mat.unlit = true
        mat.doubleSided = true

        return makeMesh(device: device, vertices: vertices, indices: indices, primitiveType: .point, material: mat)
    }

    public static func makeTextTexture(
        device: MTLDevice,
        title: String,
        subtitle: String?,
        accentColor: UIColor,
        widthPx: Int = 512,
        heightPx: Int = 160
    ) -> MTLTexture? {
        let width = max(64, widthPx)
        let height = max(32, heightPx)
        let size = CGSize(width: width, height: height)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        format.preferredRange = .standard

        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            let rect = CGRect(origin: .zero, size: size)
            cg.clear(rect)

            let insetRect = rect.insetBy(dx: 4, dy: 4)
            let cornerRadius = min(insetRect.height * 0.28, 28.0)
            let platePath = UIBezierPath(roundedRect: insetRect, cornerRadius: cornerRadius)

            UIColor(red: 0.03, green: 0.05, blue: 0.08, alpha: 0.80).setFill()
            platePath.fill()

            accentColor.withAlphaComponent(0.65).setStroke()
            platePath.lineWidth = 3.0
            platePath.stroke()

            let barWidth: CGFloat = 8.0
            let barRect = CGRect(
                x: insetRect.minX + 16,
                y: insetRect.minY + 18,
                width: barWidth,
                height: insetRect.height - 36
            )
            let barPath = UIBezierPath(roundedRect: barRect, cornerRadius: 4.0)
            accentColor.setFill()
            barPath.fill()

            let textLeft = barRect.maxX + 18
            let textWidth = insetRect.maxX - textLeft - 18

            let hasSubtitle = (subtitle != nil && !(subtitle?.isEmpty ?? true))

            let titleFontSize: CGFloat = hasSubtitle ? CGFloat(height) * 0.34 : CGFloat(height) * 0.44
            let titleFont = UIFont.monospacedDigitSystemFont(ofSize: titleFontSize, weight: .bold)
            let titleParagraph = NSMutableParagraphStyle()
            titleParagraph.lineBreakMode = .byTruncatingTail

            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: titleFont,
                .foregroundColor: UIColor(white: 0.98, alpha: 1.0),
                .paragraphStyle: titleParagraph
            ]

            let titleNS = title as NSString
            let titleBounding = titleNS.boundingRect(
                with: CGSize(width: textWidth, height: CGFloat(height)),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: titleAttrs,
                context: nil
            )

            if let subtitle, hasSubtitle {
                let subFontSize = CGFloat(height) * 0.22
                let subFont = UIFont.monospacedDigitSystemFont(ofSize: subFontSize, weight: .semibold)
                let subAttrs: [NSAttributedString.Key: Any] = [
                    .font: subFont,
                    .foregroundColor: accentColor,
                    .paragraphStyle: titleParagraph
                ]
                let subNS = subtitle as NSString
                let subBounding = subNS.boundingRect(
                    with: CGSize(width: textWidth, height: CGFloat(height)),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: subAttrs,
                    context: nil
                )

                let spacing: CGFloat = 4.0
                let totalH = titleBounding.height + spacing + subBounding.height
                let startY = (CGFloat(height) - totalH) * 0.5

                titleNS.draw(
                    in: CGRect(x: textLeft, y: startY, width: textWidth, height: titleBounding.height + 4),
                    withAttributes: titleAttrs
                )
                subNS.draw(
                    in: CGRect(x: textLeft, y: startY + titleBounding.height + spacing, width: textWidth, height: subBounding.height + 4),
                    withAttributes: subAttrs
                )
            } else {
                let startY = (CGFloat(height) - titleBounding.height) * 0.5
                titleNS.draw(
                    in: CGRect(x: textLeft, y: startY, width: textWidth, height: titleBounding.height + 4),
                    withAttributes: titleAttrs
                )
            }
        }

        guard let cgImage = image.cgImage else { return nil }

        let bytesPerRow = width * 4
        var rawBytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        guard let bitmapCtx = CGContext(
            data: &rawBytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        bitmapCtx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        unpremultiplyRGBA8(&rawBytes)

        return uploadSRGBTexture(device: device, width: width, height: height, bytesPerRow: bytesPerRow, rawBytes: rawBytes)
    }

    public static func makeGreetingCardTexture(
        device: MTLDevice,
        title: String,
        subtitle: String,
        accentRGBA: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)
    ) -> MTLTexture? {
        let width = 1024
        let height = 320
        let bytesPerRow = width * 4
        var rawBytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        guard let cg = CGContext(
            data: &rawBytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        let canvasRect = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        cg.clear(canvasRect)
        cg.setAllowsAntialiasing(true)
        cg.setShouldAntialias(true)
        cg.setAllowsFontSmoothing(true)
        cg.setShouldSmoothFonts(true)

        let accentR = min(max(accentRGBA.r, 0.0), 1.0)
        let accentG = min(max(accentRGBA.g, 0.0), 1.0)
        let accentB = min(max(accentRGBA.b, 0.0), 1.0)
        let accentA = min(max(accentRGBA.a, 0.0), 1.0)

        let plateRect = canvasRect.insetBy(dx: 22.0, dy: 22.0)
        let cornerRadius: CGFloat = 54.0
        let platePath = CGPath(roundedRect: plateRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

        cg.saveGState()
        let glowColor = CGColor(
            colorSpace: colorSpace,
            components: [accentR, accentG, accentB, 0.48 * accentA]
        )
        cg.setShadow(offset: .zero, blur: 16.0, color: glowColor)
        cg.addPath(platePath)
        cg.setStrokeColor(red: accentR, green: accentG, blue: accentB, alpha: 0.72 * accentA)
        cg.setLineWidth(3.5)
        cg.strokePath()
        cg.restoreGState()

        cg.saveGState()
        cg.addPath(platePath)
        cg.clip()

        let topGlass = CGColor(
            colorSpace: colorSpace,
            components: [0.055 + 0.045 * accentR, 0.068 + 0.045 * accentG, 0.105 + 0.045 * accentB, 0.82]
        )
        let bottomGlass = CGColor(
            colorSpace: colorSpace,
            components: [0.018 + 0.020 * accentR, 0.024 + 0.020 * accentG, 0.042 + 0.020 * accentB, 0.90]
        )
        if let topGlass, let bottomGlass,
           let bgGradient = CGGradient(
               colorsSpace: colorSpace,
               colors: [topGlass, bottomGlass] as CFArray,
               locations: [0.0, 1.0]
           ) {
            cg.drawLinearGradient(
                bgGradient,
                start: CGPoint(x: plateRect.midX, y: plateRect.maxY),
                end: CGPoint(x: plateRect.midX, y: plateRect.minY),
                options: []
            )
        }

        let sheenTop = CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.20])
        let sheenMid = CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.05])
        let sheenZero = CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.0])
        if let sheenTop, let sheenMid, let sheenZero,
           let sheenGradient = CGGradient(
               colorsSpace: colorSpace,
               colors: [sheenTop, sheenMid, sheenZero] as CFArray,
               locations: [0.0, 0.45, 1.0]
           ) {
            let sheenEndY = plateRect.maxY - plateRect.height * 0.42
            cg.drawLinearGradient(
                sheenGradient,
                start: CGPoint(x: plateRect.midX, y: plateRect.maxY),
                end: CGPoint(x: plateRect.midX, y: sheenEndY),
                options: []
            )
        }

        let innerRect = plateRect.insetBy(dx: 5.0, dy: 5.0)
        let innerPath = CGPath(roundedRect: innerRect, cornerWidth: cornerRadius - 4.0, cornerHeight: cornerRadius - 4.0, transform: nil)
        cg.addPath(innerPath)
        cg.setStrokeColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.16)
        cg.setLineWidth(1.5)
        cg.strokePath()
        cg.restoreGState()

        cg.saveGState()
        cg.addPath(platePath)
        cg.setStrokeColor(red: min(accentR * 1.15, 1.0), green: min(accentG * 1.15, 1.0), blue: min(accentB * 1.15, 1.0), alpha: 0.88 * accentA)
        cg.setLineWidth(2.8)
        cg.strokePath()
        cg.restoreGState()

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSubtitle = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = trimmedTitle.isEmpty ? "Merry Christmas" : trimmedTitle
        let hasSubtitle = !trimmedSubtitle.isEmpty
        let maxTextWidth = plateRect.width - 96.0

        func makeFittedLine(
            text: String,
            preferredSize: CGFloat,
            minSize: CGFloat,
            weight: UIFont.Weight,
            color: CGColor
        ) -> (line: CTLine, width: CGFloat, ascent: CGFloat, descent: CGFloat) {
            var fontSize = preferredSize
            while true {
                let font = UIFont.systemFont(ofSize: fontSize, weight: weight)
                let attrs: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
                ]
                let attrStr = NSAttributedString(string: text, attributes: attrs)
                let line = CTLineCreateWithAttributedString(attrStr)
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                var leading: CGFloat = 0
                let lineWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
                if lineWidth <= maxTextWidth || fontSize <= minSize {
                    return (line, lineWidth, ascent, descent)
                }
                let scale = maxTextWidth / max(lineWidth, 1.0)
                fontSize = max(minSize, floor(fontSize * scale * 0.96))
            }
        }

        guard let titleColor = CGColor(colorSpace: colorSpace, components: [0.99, 0.99, 1.0, 1.0]),
              let subtitleColor = CGColor(
                  colorSpace: colorSpace,
                  components: [
                      min(0.28 + 0.72 * accentR, 1.0),
                      min(0.28 + 0.72 * accentG, 1.0),
                      min(0.28 + 0.72 * accentB, 1.0),
                      0.96
                  ]
              )
        else {
            return nil
        }

        cg.saveGState()
        cg.textMatrix = .identity
        let textShadowColor = CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, 0.55])
        cg.setShadow(offset: CGSize(width: 0.0, height: -2.0), blur: 6.0, color: textShadowColor)

        if hasSubtitle {
            let titleMetrics = makeFittedLine(
                text: displayTitle,
                preferredSize: 74.0,
                minSize: 34.0,
                weight: .bold,
                color: titleColor
            )
            let subMetrics = makeFittedLine(
                text: trimmedSubtitle,
                preferredSize: 38.0,
                minSize: 22.0,
                weight: .medium,
                color: subtitleColor
            )

            let titleHeight = titleMetrics.ascent + titleMetrics.descent
            let subHeight = subMetrics.ascent + subMetrics.descent
            let lineGap: CGFloat = 20.0
            let totalHeight = titleHeight + lineGap + subHeight
            let blockBottomY = plateRect.midY - totalHeight * 0.5

            let subBaselineY = blockBottomY + subMetrics.descent
            let titleBaselineY = blockBottomY + subHeight + lineGap + titleMetrics.descent

            let titleX = plateRect.midX - titleMetrics.width * 0.5
            cg.textPosition = CGPoint(x: titleX, y: titleBaselineY)
            CTLineDraw(titleMetrics.line, cg)

            let subX = plateRect.midX - subMetrics.width * 0.5
            cg.textPosition = CGPoint(x: subX, y: subBaselineY)
            CTLineDraw(subMetrics.line, cg)
        } else {
            let titleMetrics = makeFittedLine(
                text: displayTitle,
                preferredSize: 88.0,
                minSize: 36.0,
                weight: .bold,
                color: titleColor
            )
            let titleHeight = titleMetrics.ascent + titleMetrics.descent
            let titleBaselineY = plateRect.midY - titleHeight * 0.5 + titleMetrics.descent
            let titleX = plateRect.midX - titleMetrics.width * 0.5
            cg.textPosition = CGPoint(x: titleX, y: titleBaselineY)
            CTLineDraw(titleMetrics.line, cg)
        }

        cg.restoreGState()

        unpremultiplyRGBA8(&rawBytes)
        return uploadSRGBTexture(device: device, width: width, height: height, bytesPerRow: bytesPerRow, rawBytes: rawBytes)
    }

    private static func unpremultiplyRGBA8(_ rawBytes: inout [UInt8]) {
        for idx in stride(from: 0, to: rawBytes.count, by: 4) {
            let alpha = rawBytes[idx + 3]
            if alpha > 0 && alpha < 255 {
                let invAlpha = 255.0 / Float(alpha)
                rawBytes[idx] = UInt8(min(255, Int(Float(rawBytes[idx]) * invAlpha + 0.5)))
                rawBytes[idx + 1] = UInt8(min(255, Int(Float(rawBytes[idx + 1]) * invAlpha + 0.5)))
                rawBytes[idx + 2] = UInt8(min(255, Int(Float(rawBytes[idx + 2]) * invAlpha + 0.5)))
            }
        }
    }

    private static func uploadSRGBTexture(
        device: MTLDevice,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        rawBytes: [UInt8]
    ) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        desc.storageMode = .shared

        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        rawBytes.withUnsafeBytes { ptr in
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: ptr.baseAddress!,
                bytesPerRow: bytesPerRow
            )
        }
        return texture
    }
}
