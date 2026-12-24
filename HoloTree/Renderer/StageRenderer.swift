import Foundation
import Metal
import QuartzCore
import simd

// MARK: - GPU Uniform Structs (byte-for-byte matching StageShaders.metal)

private struct FrameUniformsGPU {
    var viewProjection: simd_float4x4
    var lightViewProjection: simd_float4x4
    var eyeStagePos: SIMD4<Float>
    var lightDirAndIntensity: SIMD4<Float>
    var accentAndLook: SIMD4<Float>
    var glowCenterAndParams: SIMD4<Float>
    var stageDims: SIMD4<Float>
    var roomParams: SIMD4<Float>
}

private struct ObjectUniformsGPU {
    var modelMatrix: simd_float4x4
    var normalMatrix: simd_float4x4
    var baseColor: SIMD4<Float>
    var emissiveAndOpacity: SIMD4<Float>
    var pbrParams: SIMD4<Float>
    var hologramTintAndFlags: SIMD4<Float>
    var materialFlags: SIMD4<UInt32>
    var holoTransmissionParams: SIMD4<Float>
    var holoTransmissionExtra: SIMD4<Float>
}

private enum MaterialFlagBits {
    static let usesVertexColor: UInt32   = 1 << 0
    static let unlit: UInt32             = 1 << 1
    static let hasAlbedoTex: UInt32      = 1 << 2
    static let hasNormalTex: UInt32      = 1 << 3
    static let hasRoughnessTex: UInt32   = 1 << 4
    static let hasMetallicTex: UInt32    = 1 << 5
    static let hasEmissiveTex: UInt32    = 1 << 6
    static let stageGridFloor: UInt32    = 1 << 7
    static let stageGridWall: UInt32     = 1 << 8
    static let clipBelowFadeMinY: UInt32 = 1 << 9
    static let alphaMask: UInt32         = 1 << 10
    static let twinkleEmissive: UInt32   = 1 << 11
    static let starFlare: UInt32         = 1 << 12
}

// MARK: - Flattened Draw Item

private struct RenderDrawItem {
    let mesh: StageMesh
    let submesh: StageSubmesh
    let worldMatrix: simd_float4x4
    let normalMatrix: simd_float4x4
    let worldCenter: SIMD3<Float>
    let castsShadow: Bool
    let receivesReflection: Bool
    let passTag: StagePassTag
}

// MARK: - Stage Renderer Initialization Errors

enum StageRendererInitError: LocalizedError, Sendable {
    case commandQueueUnavailable
    case shaderLibraryUnavailable(details: String)
    case missingShaderFunction(name: String)
    case pipelineCreationFailed(name: String, underlyingError: String)
    case depthStencilCreationFailed(name: String)
    case samplerCreationFailed(name: String)
    case textureCreationFailed(name: String)

    var errorDescription: String? {
        switch self {
        case .commandQueueUnavailable:
            return "Unable to create a Metal command queue on this GPU."
        case .shaderLibraryUnavailable(let details):
            return "Unable to load or compile Metal stage shaders: \(details)"
        case .missingShaderFunction(let name):
            return "Required Metal shader function '\(name)' was not found in the shader library."
        case .pipelineCreationFailed(let name, let underlyingError):
            return "Failed to build Metal render pipeline '\(name)': \(underlyingError)"
        case .depthStencilCreationFailed(let name):
            return "Failed to create Metal depth-stencil state '\(name)'."
        case .samplerCreationFailed(let name):
            return "Failed to create Metal sampler state '\(name)'."
        case .textureCreationFailed(let name):
            return "Failed to allocate Metal texture '\(name)'."
        }
    }
}

// MARK: - Dual-Viewport Metal Stage Renderer

@MainActor
final class StageRenderer {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue

    private let shadowPipelineStatic: MTLRenderPipelineState
    private let shadowMaskPipelineStatic: MTLRenderPipelineState
    private let stageGridPipeline: MTLRenderPipelineState
    private let solidOpaquePipelineStatic: MTLRenderPipelineState
    private let solidTranslucentPipelineStatic: MTLRenderPipelineState
    private let solidAdditivePipelineStatic: MTLRenderPipelineState
    private let solidReflectionPipelineStatic: MTLRenderPipelineState
    private let hologramDepthPipelineStatic: MTLRenderPipelineState
    private let hologramColorPipelineStatic: MTLRenderPipelineState
    private let wireframePipeline: MTLRenderPipelineState
    private let billboardPipeline: MTLRenderPipelineState
    private let motePipeline: MTLRenderPipelineState
    private let lightHaloPipeline: MTLRenderPipelineState
    private let snowPipeline: MTLRenderPipelineState

    private let depthWriteLess: MTLDepthStencilState
    private let depthWriteLessEqual: MTLDepthStencilState
    private let depthReadOnlyLessEqual: MTLDepthStencilState

    private let linearSampler: MTLSamplerState
    private let clampSampler: MTLSamplerState
    private let shadowSampler: MTLSamplerState
    private let whiteSRGBTexture: MTLTexture
    private let whiteLinearTexture: MTLTexture
    private let flatNormalTexture: MTLTexture

    private let shadowMapTexture: MTLTexture
    private let shadowMapSize: Int = 1024

    private var depthTexture: MTLTexture?
    private var depthTextureWidth: Int = 0
    private var depthTextureHeight: Int = 0

    private var cachedGeometryKey: FoldedStageGeometry?
    private var floorQuadMesh: StageMesh?
    private var wallQuadMesh: StageMesh?
    private var curvedBandOverlayMesh: StageMesh?

    nonisolated static let defaultKeyLightDirection = simd_normalize(SIMD3<Float>(0.28, 0.90, 0.42))
    private let keyLightDirection = StageRenderer.defaultKeyLightDirection

    init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else {
            throw StageRendererInitError.commandQueueUnavailable
        }
        self.commandQueue = queue

        let library = try Self.loadShaderLibrary(device: device)

        func requireFunction(_ name: String) throws -> MTLFunction {
            guard let fn = library.makeFunction(name: name) else {
                throw StageRendererInitError.missingShaderFunction(name: name)
            }
            return fn
        }

        let stageVert = try requireFunction("stageVertex")
        let shadowVert = try requireFunction("shadowVertex")
        let shadowMaskVert = try requireFunction("shadowMaskVertex")
        let shadowMaskFrag = try requireFunction("shadowMaskFragment")
        let stageGridFrag = try requireFunction("stageGridFragment")
        let solidFrag = try requireFunction("solidFragment")
        let holoDepthFrag = try requireFunction("hologramDepthFragment")
        let holoColorFrag = try requireFunction("hologramFragment")
        let wireframeFrag = try requireFunction("wireframeFragment")
        let billboardFrag = try requireFunction("billboardFragment")
        let moteVert = try requireFunction("moteVertex")
        let moteFrag = try requireFunction("moteFragment")
        let lightHaloVert = try requireFunction("lightHaloVertex")
        let lightHaloFrag = try requireFunction("lightHaloFragment")
        let snowVert = try requireFunction("snowVertex")
        let snowFrag = try requireFunction("snowFragment")

        self.shadowPipelineStatic = try Self.makeShadowPipeline(
            device: device,
            name: "shadowStatic",
            vertex: shadowVert
        )
        self.shadowMaskPipelineStatic = try Self.makeShadowPipeline(
            device: device,
            name: "shadowMaskStatic",
            vertex: shadowMaskVert,
            fragment: shadowMaskFrag
        )

        self.stageGridPipeline = try Self.makeColorPipeline(
            device: device,
            name: "stageGrid",
            vertex: stageVert,
            fragment: stageGridFrag,
            blendMode: .opaque
        )

        self.solidOpaquePipelineStatic = try Self.makeColorPipeline(
            device: device,
            name: "solidOpaqueStatic",
            vertex: stageVert,
            fragment: solidFrag,
            blendMode: .opaque
        )

        self.solidTranslucentPipelineStatic = try Self.makeColorPipeline(
            device: device,
            name: "solidTranslucentStatic",
            vertex: stageVert,
            fragment: solidFrag,
            blendMode: .alpha
        )

        self.solidAdditivePipelineStatic = try Self.makeColorPipeline(
            device: device,
            name: "solidAdditiveStatic",
            vertex: stageVert,
            fragment: solidFrag,
            blendMode: .additiveAlpha
        )

        self.solidReflectionPipelineStatic = try Self.makeColorPipeline(
            device: device,
            name: "solidReflectionStatic",
            vertex: stageVert,
            fragment: solidFrag,
            blendMode: .premultipliedAlpha
        )

        self.hologramDepthPipelineStatic = try Self.makeColorPipeline(
            device: device,
            name: "hologramDepthStatic",
            vertex: stageVert,
            fragment: holoDepthFrag,
            blendMode: .depthOnly
        )

        self.hologramColorPipelineStatic = try Self.makeColorPipeline(
            device: device,
            name: "hologramColorStatic",
            vertex: stageVert,
            fragment: holoColorFrag,
            blendMode: .additiveAlpha
        )

        self.wireframePipeline = try Self.makeColorPipeline(
            device: device,
            name: "wireframe",
            vertex: stageVert,
            fragment: wireframeFrag,
            blendMode: .alpha
        )

        self.billboardPipeline = try Self.makeColorPipeline(
            device: device,
            name: "billboard",
            vertex: stageVert,
            fragment: billboardFrag,
            blendMode: .alpha
        )

        self.motePipeline = try Self.makeColorPipeline(
            device: device,
            name: "motes",
            vertex: moteVert,
            fragment: moteFrag,
            blendMode: .additiveAlpha
        )

        self.lightHaloPipeline = try Self.makeColorPipeline(
            device: device,
            name: "lightHalo",
            vertex: lightHaloVert,
            fragment: lightHaloFrag,
            blendMode: .additiveAlpha
        )

        self.snowPipeline = try Self.makeColorPipeline(
            device: device,
            name: "snow",
            vertex: snowVert,
            fragment: snowFrag,
            blendMode: .premultipliedAlpha
        )

        let dsWriteLessDesc = MTLDepthStencilDescriptor()
        dsWriteLessDesc.depthCompareFunction = .less
        dsWriteLessDesc.isDepthWriteEnabled = true

        let dsWriteLessEqDesc = MTLDepthStencilDescriptor()
        dsWriteLessEqDesc.depthCompareFunction = .lessEqual
        dsWriteLessEqDesc.isDepthWriteEnabled = true

        let dsReadOnlyDesc = MTLDepthStencilDescriptor()
        dsReadOnlyDesc.depthCompareFunction = .lessEqual
        dsReadOnlyDesc.isDepthWriteEnabled = false

        guard let dsWL = device.makeDepthStencilState(descriptor: dsWriteLessDesc) else {
            throw StageRendererInitError.depthStencilCreationFailed(name: "depthWriteLess")
        }
        guard let dsWLE = device.makeDepthStencilState(descriptor: dsWriteLessEqDesc) else {
            throw StageRendererInitError.depthStencilCreationFailed(name: "depthWriteLessEqual")
        }
        guard let dsRO = device.makeDepthStencilState(descriptor: dsReadOnlyDesc) else {
            throw StageRendererInitError.depthStencilCreationFailed(name: "depthReadOnlyLessEqual")
        }
        self.depthWriteLess = dsWL
        self.depthWriteLessEqual = dsWLE
        self.depthReadOnlyLessEqual = dsRO

        let linDesc = MTLSamplerDescriptor()
        linDesc.minFilter = .linear
        linDesc.magFilter = .linear
        linDesc.mipFilter = .linear
        linDesc.sAddressMode = .repeat
        linDesc.tAddressMode = .repeat
        linDesc.maxAnisotropy = 4

        let clampDesc = MTLSamplerDescriptor()
        clampDesc.minFilter = .linear
        clampDesc.magFilter = .linear
        clampDesc.mipFilter = .notMipmapped
        clampDesc.sAddressMode = .clampToEdge
        clampDesc.tAddressMode = .clampToEdge

        let shadSampDesc = MTLSamplerDescriptor()
        shadSampDesc.minFilter = .linear
        shadSampDesc.magFilter = .linear
        shadSampDesc.mipFilter = .notMipmapped
        shadSampDesc.sAddressMode = .clampToEdge
        shadSampDesc.tAddressMode = .clampToEdge
        shadSampDesc.compareFunction = .lessEqual

        guard let linSamp = device.makeSamplerState(descriptor: linDesc) else {
            throw StageRendererInitError.samplerCreationFailed(name: "linearSampler")
        }
        guard let clampSamp = device.makeSamplerState(descriptor: clampDesc) else {
            throw StageRendererInitError.samplerCreationFailed(name: "clampSampler")
        }
        guard let shadSamp = device.makeSamplerState(descriptor: shadSampDesc) else {
            throw StageRendererInitError.samplerCreationFailed(name: "shadowSampler")
        }
        self.linearSampler = linSamp
        self.clampSampler = clampSamp
        self.shadowSampler = shadSamp

        guard let wSRGB = Self.makeSolid1x1Texture(device: device, pixelFormat: .rgba8Unorm_srgb, rgba: [255, 255, 255, 255]) else {
            throw StageRendererInitError.textureCreationFailed(name: "whiteSRGBFallback")
        }
        guard let wLin = Self.makeSolid1x1Texture(device: device, pixelFormat: .rgba8Unorm, rgba: [255, 255, 255, 255]) else {
            throw StageRendererInitError.textureCreationFailed(name: "whiteLinearFallback")
        }
        guard let fNorm = Self.makeSolid1x1Texture(device: device, pixelFormat: .rgba8Unorm, rgba: [128, 128, 255, 255]) else {
            throw StageRendererInitError.textureCreationFailed(name: "flatNormalFallback")
        }
        self.whiteSRGBTexture = wSRGB
        self.whiteLinearTexture = wLin
        self.flatNormalTexture = fNorm

        let shadowDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float,
            width: shadowMapSize,
            height: shadowMapSize,
            mipmapped: false
        )
        shadowDesc.usage = [.renderTarget, .shaderRead]
        shadowDesc.storageMode = .private
        guard let shadowTex = device.makeTexture(descriptor: shadowDesc) else {
            throw StageRendererInitError.textureCreationFailed(name: "shadowMap1024")
        }
        self.shadowMapTexture = shadowTex
    }

    // MARK: - Rendering Safety Helpers

    nonisolated static func safeViewportSplitPixel(splitFraction: Float, textureHeight: Int) -> Int {
        guard textureHeight > 2 else { return max(1, textureHeight / 2) }
        let safeFraction = splitFraction.isFinite ? min(max(Double(splitFraction), 0.15), 0.85) : 0.5
        let rawPx = Int((safeFraction * Double(textureHeight)).rounded())
        return max(1, min(textureHeight - 1, rawPx))
    }

    nonisolated static func requiresTranslucentBlend(for material: StageMaterial) -> Bool {
        if material.blendMode == .additive {
            return true
        }
        switch material.alphaMode {
        case .blend:
            return true
        case .mask:
            return material.opacity < 0.99
        case .opaque:
            return material.opacity < 0.99 || material.baseColor.w < 0.99
        }
    }

    nonisolated static func finiteDistanceSquared(from first: SIMD3<Float>, to second: SIMD3<Float>) -> Float {
        let distSq = simd_length_squared(first - second)
        return distSq.isFinite ? distSq : 0.0
    }

    // MARK: - Main Frame Render Entry

    func render(
        drawable: CAMetalDrawable,
        geometry: FoldedStageGeometry,
        eyeStagePos: SIMD3<Float>,
        look: StageLook,
        content: StageContent,
        calibration: CalibrationSettings,
        time: Float,
        dt: Float,
        stageAnchorOffset: SIMD3<Float> = .zero,
        accentColor: SIMD3<Float>? = nil,
        hologramTint: SIMD3<Float>? = nil,
        onPresented: @escaping @Sendable (CFTimeInterval) -> Void
    ) {
        _ = dt
        let colorTex = drawable.texture
        let texWidth = colorTex.width
        let texHeight = colorTex.height
        guard texWidth > 2, texHeight > 2 else { return }

        ensureDepthTexture(width: texWidth, height: texHeight)
        guard let depthTexture else { return }

        content.rebuildGeometryIfNeeded(device: device, geometry: geometry)
        rebuildStageQuadsIfNeeded(geometry: geometry)

        let safeStageOffset = SIMD3<Float>(
            stageAnchorOffset.x.isFinite ? stageAnchorOffset.x : 0.0,
            stageAnchorOffset.y.isFinite ? stageAnchorOffset.y : 0.0,
            stageAnchorOffset.z.isFinite ? stageAnchorOffset.z : 0.0
        )
        let stageOffsetMatrix = Self.translationMatrix(safeStageOffset)
        let defaultHoloTint = hologramTint ?? SIMD3<Float>(0.18, 0.88, 1.0)

        var opaqueItems: [RenderDrawItem] = []
        var translucentItems: [RenderDrawItem] = []
        var wireframeItems: [RenderDrawItem] = []
        var billboardItems: [RenderDrawItem] = []
        var moteItems: [RenderDrawItem] = []
        var lightHaloItems: [RenderDrawItem] = []
        var snowItems: [RenderDrawItem] = []
        var shadowCasters: [RenderDrawItem] = []

        collectDrawItems(
            node: content.rootNode,
            parentTransform: stageOffsetMatrix,
            opaque: &opaqueItems,
            translucent: &translucentItems,
            wireframe: &wireframeItems,
            billboard: &billboardItems,
            mote: &moteItems,
            lightHalo: &lightHaloItems,
            snow: &snowItems,
            shadowCasters: &shadowCasters
        )

        translucentItems.sort {
            Self.finiteDistanceSquared(from: $0.worldCenter, to: eyeStagePos) >
                Self.finiteDistanceSquared(from: $1.worldCenter, to: eyeStagePos)
        }
        billboardItems.sort {
            Self.finiteDistanceSquared(from: $0.worldCenter, to: eyeStagePos) >
                Self.finiteDistanceSquared(from: $1.worldCenter, to: eyeStagePos)
        }

        let lightVP = computeLightViewProjection(geometry: geometry, stageAnchorOffset: safeStageOffset)

        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return }
        commandBuffer.label = "HoloTreeFrame"

        // PASS 1: 1024x1024 Directional Shadow Map Pass
        let shadowPassDesc = MTLRenderPassDescriptor()
        shadowPassDesc.depthAttachment.texture = shadowMapTexture
        shadowPassDesc.depthAttachment.loadAction = .clear
        shadowPassDesc.depthAttachment.storeAction = .store
        shadowPassDesc.depthAttachment.clearDepth = 1.0

        if let shadowEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: shadowPassDesc) {
            shadowEncoder.label = "DirectionalShadowPass"
            shadowEncoder.setViewport(MTLViewport(
                originX: 0,
                originY: 0,
                width: Double(shadowMapSize),
                height: Double(shadowMapSize),
                znear: 0.0,
                zfar: 1.0
            ))
            shadowEncoder.setDepthStencilState(depthWriteLess)
            shadowEncoder.setFrontFacing(.counterClockwise)
            shadowEncoder.setDepthBias(1.0, slopeScale: 1.4, clamp: 0.008)

            var shadowFrameUniforms = makeFrameUniforms(
                viewProjection: lightVP,
                lightViewProjection: lightVP,
                eyeStagePos: eyeStagePos,
                geometry: geometry,
                content: content,
                look: look,
                time: time,
                isFloorPanel: false,
                stageAnchorOffset: safeStageOffset,
                accentColor: accentColor
            )
            shadowEncoder.setVertexBytes(&shadowFrameUniforms, length: MemoryLayout<FrameUniformsGPU>.stride, index: 2)
            shadowEncoder.setFragmentSamplerState(linearSampler, index: 0)

            for item in shadowCasters {
                guard item.submesh.primitiveType == .triangle else { continue }
                let isAlphaMasked = (item.submesh.material.alphaMode == .mask)
                shadowEncoder.setRenderPipelineState(isAlphaMasked ? shadowMaskPipelineStatic : shadowPipelineStatic)
                shadowEncoder.setCullMode(item.submesh.material.doubleSided ? .none : .back)

                var objUniforms = makeObjectUniforms(
                    modelMatrix: item.worldMatrix,
                    normalMatrix: item.normalMatrix,
                    material: item.submesh.material,
                    reflectionOpacity: 0.0,
                    extraFlags: 0,
                    defaultHologramTint: defaultHoloTint
                )
                shadowEncoder.setVertexBuffer(item.mesh.vertexBuffer, offset: 0, index: 0)
                shadowEncoder.setVertexBytes(&objUniforms, length: MemoryLayout<ObjectUniformsGPU>.stride, index: 3)
                if isAlphaMasked {
                    shadowEncoder.setFragmentBytes(&objUniforms, length: MemoryLayout<ObjectUniformsGPU>.stride, index: 3)
                    shadowEncoder.setFragmentTexture(item.submesh.material.albedoTexture ?? whiteSRGBTexture, index: 0)
                }

                shadowEncoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: item.submesh.indexCount,
                    indexType: item.submesh.indexType,
                    indexBuffer: item.submesh.indexBuffer,
                    indexBufferOffset: 0
                )
            }
            shadowEncoder.endEncoding()
        }

        // PASS 2: Single Render Encoder — Dual Off-Axis Panel Viewports
        let mainPassDesc = MTLRenderPassDescriptor()
        mainPassDesc.colorAttachments[0].texture = colorTex
        mainPassDesc.colorAttachments[0].loadAction = .clear
        mainPassDesc.colorAttachments[0].storeAction = .store
        mainPassDesc.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        mainPassDesc.depthAttachment.texture = depthTexture
        mainPassDesc.depthAttachment.loadAction = .clear
        mainPassDesc.depthAttachment.storeAction = .dontCare
        mainPassDesc.depthAttachment.clearDepth = 1.0

        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: mainPassDesc) {
            encoder.label = "DualViewportStagePass"
            encoder.setFrontFacing(.counterClockwise)

            encoder.setFragmentSamplerState(linearSampler, index: 0)
            encoder.setFragmentSamplerState(clampSampler, index: 1)
            encoder.setFragmentSamplerState(shadowSampler, index: 2)
            encoder.setFragmentTexture(shadowMapTexture, index: 5)

            let splitPx = Self.safeViewportSplitPixel(splitFraction: geometry.splitFraction, textureHeight: texHeight)

            let panelSlices: [(panel: PanelQuad, originX: Int, originY: Int, width: Int, height: Int, isFloor: Bool)] = [
                (geometry.wallPanel, 0, 0, texWidth, splitPx, false),
                (geometry.floorPanel, 0, splitPx, texWidth, texHeight - splitPx, true)
            ]

            let mirrorMatrix = simd_float4x4(diagonal: SIMD4<Float>(1, -1, 1, 1))

            for slice in panelSlices {
                guard slice.width > 0 && slice.height > 0 else { continue }

                encoder.setViewport(MTLViewport(
                    originX: Double(slice.originX),
                    originY: Double(slice.originY),
                    width: Double(slice.width),
                    height: Double(slice.height),
                    znear: 0.0,
                    zfar: 1.0
                ))
                encoder.setScissorRect(MTLScissorRect(
                    x: slice.originX,
                    y: slice.originY,
                    width: slice.width,
                    height: slice.height
                ))

                let proj = PanelProjection.compute(panel: slice.panel, eyePosition: eyeStagePos)
                var frameUniforms = makeFrameUniforms(
                    viewProjection: proj.viewProjectionMatrix,
                    lightViewProjection: lightVP,
                    eyeStagePos: eyeStagePos,
                    geometry: geometry,
                    content: content,
                    look: look,
                    time: time,
                    isFloorPanel: slice.isFloor,
                    stageAnchorOffset: safeStageOffset,
                    accentColor: accentColor
                )
                encoder.setVertexBytes(&frameUniforms, length: MemoryLayout<FrameUniformsGPU>.stride, index: 2)
                encoder.setFragmentBytes(&frameUniforms, length: MemoryLayout<FrameUniformsGPU>.stride, index: 2)

                // 1. Dotted Stage Wall & Floor
                let isDeepRoom = (geometry.backWallMode == .deepRoom)
                let renderReflectionsInSlice = (look == .solid && (slice.isFloor || isDeepRoom))

                if !isDeepRoom, let wallMesh = wallQuadMesh {
                    drawStageGridMesh(
                        encoder: encoder,
                        mesh: wallMesh,
                        modelMatrix: matrix_identity_float4x4,
                        depthState: depthWriteLess,
                        extraFlag: MaterialFlagBits.stageGridWall,
                        defaultHologramTint: defaultHoloTint
                    )
                }
                if let floorMesh = floorQuadMesh {
                    let floorDepthState = renderReflectionsInSlice ? depthReadOnlyLessEqual : depthWriteLess
                    let floorGridModel = Self.stageGridModelMatrix(
                        backWallMode: geometry.backWallMode,
                        stageAnchorOffset: safeStageOffset
                    )
                    drawStageGridMesh(
                        encoder: encoder,
                        mesh: floorMesh,
                        modelMatrix: floorGridModel,
                        depthState: floorDepthState,
                        extraFlag: MaterialFlagBits.stageGridFloor,
                        defaultHologramTint: defaultHoloTint
                    )
                }

                // 2. Clipped Fading Floor Mirror Reflection Pass (Solid mode)
                if renderReflectionsInSlice {
                    encoder.setDepthStencilState(depthWriteLess)
                    encoder.setFrontFacing(.clockwise)
                    for item in opaqueItems where item.receivesReflection && item.submesh.primitiveType == .triangle {
                        let reflectedModel = mirrorMatrix * item.worldMatrix
                        let reflectedNormal = Self.normalMatrix(for: reflectedModel)
                        encoder.setRenderPipelineState(solidReflectionPipelineStatic)
                        encoder.setCullMode(item.submesh.material.doubleSided ? .none : .back)

                        drawItem(
                            encoder: encoder,
                            item: item,
                            modelMatrix: reflectedModel,
                            normalMatrix: reflectedNormal,
                            reflectionOpacity: 0.24,
                            defaultHologramTint: defaultHoloTint
                        )
                    }
                    encoder.setFrontFacing(.counterClockwise)
                }

                // 3. Primary Scene Content
                switch look {
                case .solid:
                    encoder.setDepthStencilState(depthWriteLess)
                    for item in opaqueItems {
                        encoder.setRenderPipelineState(solidOpaquePipelineStatic)
                        encoder.setCullMode(item.submesh.material.doubleSided ? .none : .back)
                        drawItem(
                            encoder: encoder,
                            item: item,
                            modelMatrix: item.worldMatrix,
                            normalMatrix: item.normalMatrix,
                            reflectionOpacity: 0.0,
                            defaultHologramTint: defaultHoloTint
                        )
                    }

                    encoder.setDepthStencilState(depthReadOnlyLessEqual)
                    for item in translucentItems {
                        if item.submesh.material.blendMode == .additive {
                            encoder.setRenderPipelineState(solidAdditivePipelineStatic)
                            encoder.setCullMode(.none)
                        } else {
                            encoder.setRenderPipelineState(solidTranslucentPipelineStatic)
                            encoder.setCullMode(item.submesh.material.doubleSided ? .none : .back)
                        }
                        drawItem(
                            encoder: encoder,
                            item: item,
                            modelMatrix: item.worldMatrix,
                            normalMatrix: item.normalMatrix,
                            reflectionOpacity: 0.0,
                            defaultHologramTint: defaultHoloTint
                        )
                    }

                case .hologram:
                    encoder.setDepthStencilState(depthWriteLess)
                    for item in opaqueItems where item.submesh.primitiveType == .triangle {
                        encoder.setRenderPipelineState(hologramDepthPipelineStatic)
                        encoder.setCullMode(item.submesh.material.doubleSided ? .none : .back)
                        drawItem(
                            encoder: encoder,
                            item: item,
                            modelMatrix: item.worldMatrix,
                            normalMatrix: item.normalMatrix,
                            reflectionOpacity: 0.0,
                            defaultHologramTint: defaultHoloTint
                        )
                    }

                    encoder.setDepthStencilState(depthReadOnlyLessEqual)
                    for item in opaqueItems where item.submesh.primitiveType == .triangle {
                        encoder.setRenderPipelineState(hologramColorPipelineStatic)
                        encoder.setCullMode(item.submesh.material.doubleSided ? .none : .back)
                        drawItem(
                            encoder: encoder,
                            item: item,
                            modelMatrix: item.worldMatrix,
                            normalMatrix: item.normalMatrix,
                            reflectionOpacity: 0.0,
                            defaultHologramTint: defaultHoloTint
                        )
                    }

                    encoder.setDepthStencilState(depthReadOnlyLessEqual)
                    for item in translucentItems {
                        if item.submesh.material.blendMode == .additive {
                            encoder.setRenderPipelineState(solidAdditivePipelineStatic)
                            encoder.setCullMode(.none)
                        } else if item.submesh.material.unlit {
                            encoder.setRenderPipelineState(solidTranslucentPipelineStatic)
                            encoder.setCullMode(item.submesh.material.doubleSided ? .none : .back)
                        } else {
                            encoder.setRenderPipelineState(hologramColorPipelineStatic)
                            encoder.setCullMode(item.submesh.material.doubleSided ? .none : .back)
                        }
                        drawItem(
                            encoder: encoder,
                            item: item,
                            modelMatrix: item.worldMatrix,
                            normalMatrix: item.normalMatrix,
                            reflectionOpacity: 0.0,
                            defaultHologramTint: defaultHoloTint
                        )
                    }
                }

                // 4. Wireframe Lines
                if !wireframeItems.isEmpty {
                    encoder.setRenderPipelineState(wireframePipeline)
                    encoder.setDepthStencilState(depthReadOnlyLessEqual)
                    encoder.setCullMode(.none)
                    for item in wireframeItems {
                        drawItem(
                            encoder: encoder,
                            item: item,
                            modelMatrix: item.worldMatrix,
                            normalMatrix: item.normalMatrix,
                            reflectionOpacity: 0.0,
                            defaultHologramTint: defaultHoloTint
                        )
                    }
                }

                // 5. Crisp 3D Floating Billboards (Greeting Card / Headers)
                if !billboardItems.isEmpty {
                    encoder.setRenderPipelineState(billboardPipeline)
                    encoder.setDepthStencilState(depthReadOnlyLessEqual)
                    encoder.setCullMode(.none)
                    for item in billboardItems {
                        drawItem(
                            encoder: encoder,
                            item: item,
                            modelMatrix: item.worldMatrix,
                            normalMatrix: item.normalMatrix,
                            reflectionOpacity: 0.0,
                            defaultHologramTint: defaultHoloTint
                        )
                    }
                }

                // 6. Floating Ambient Depth Motes
                if !moteItems.isEmpty {
                    encoder.setRenderPipelineState(motePipeline)
                    encoder.setDepthStencilState(depthReadOnlyLessEqual)
                    encoder.setCullMode(.none)
                    for item in moteItems {
                        drawItem(
                            encoder: encoder,
                            item: item,
                            modelMatrix: item.worldMatrix,
                            normalMatrix: item.normalMatrix,
                            reflectionOpacity: 0.0,
                            defaultHologramTint: defaultHoloTint,
                            primitiveTypeOverride: .point
                        )
                    }
                }

                // 7. Fairy-Light Additive OLED Halos (Solid & Hologram)
                if !lightHaloItems.isEmpty {
                    encoder.setRenderPipelineState(lightHaloPipeline)
                    encoder.setDepthStencilState(depthReadOnlyLessEqual)
                    encoder.setCullMode(.none)
                    for item in lightHaloItems {
                        drawItem(
                            encoder: encoder,
                            item: item,
                            modelMatrix: item.worldMatrix,
                            normalMatrix: item.normalMatrix,
                            reflectionOpacity: 0.0,
                            defaultHologramTint: defaultHoloTint,
                            primitiveTypeOverride: .point
                        )
                    }
                }

                // 8. Cross-Crease 3D Falling Snowflakes (Solid & Hologram)
                if !snowItems.isEmpty {
                    encoder.setRenderPipelineState(snowPipeline)
                    encoder.setDepthStencilState(depthReadOnlyLessEqual)
                    encoder.setCullMode(.none)
                    for item in snowItems {
                        drawItem(
                            encoder: encoder,
                            item: item,
                            modelMatrix: item.worldMatrix,
                            normalMatrix: item.normalMatrix,
                            reflectionOpacity: 0.0,
                            defaultHologramTint: defaultHoloTint,
                            primitiveTypeOverride: .point
                        )
                    }
                }

                // 9. Optional Curved-Band Boundary Overlay Lines
                if calibration.showCurvedBandOverlay && content.id == "calibration-cube",
                   let bandMesh = curvedBandOverlayMesh,
                   let sub = bandMesh.submeshes.first {
                    encoder.setRenderPipelineState(wireframePipeline)
                    encoder.setDepthStencilState(depthReadOnlyLessEqual)
                    encoder.setCullMode(.none)
                    var objUniforms = makeObjectUniforms(
                        modelMatrix: matrix_identity_float4x4,
                        normalMatrix: matrix_identity_float4x4,
                        material: sub.material,
                        reflectionOpacity: 0.0,
                        extraFlags: 0,
                        defaultHologramTint: defaultHoloTint
                    )
                    encoder.setVertexBuffer(bandMesh.vertexBuffer, offset: 0, index: 0)
                    encoder.setVertexBytes(&objUniforms, length: MemoryLayout<ObjectUniformsGPU>.stride, index: 3)
                    encoder.setFragmentBytes(&objUniforms, length: MemoryLayout<ObjectUniformsGPU>.stride, index: 3)
                    encoder.drawIndexedPrimitives(
                        type: sub.primitiveType,
                        indexCount: sub.indexCount,
                        indexType: sub.indexType,
                        indexBuffer: sub.indexBuffer,
                        indexBufferOffset: 0
                    )
                }
            }

            encoder.endEncoding()
        }

        #if targetEnvironment(simulator)
        commandBuffer.addCompletedHandler { _ in
            onPresented(CACurrentMediaTime())
        }
        #else
        drawable.addPresentedHandler { presented in
            onPresented(presented.presentedTime)
        }
        #endif
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: - Scene Traversal & Drawing Helpers

    private func collectDrawItems(
        node: StageNode,
        parentTransform: simd_float4x4,
        opaque: inout [RenderDrawItem],
        translucent: inout [RenderDrawItem],
        wireframe: inout [RenderDrawItem],
        billboard: inout [RenderDrawItem],
        mote: inout [RenderDrawItem],
        lightHalo: inout [RenderDrawItem],
        snow: inout [RenderDrawItem],
        shadowCasters: inout [RenderDrawItem]
    ) {
        guard node.isVisible else { return }
        let worldMatrix = parentTransform * node.localTransform

        if let mesh = node.mesh, mesh.vertexCount > 0 {
            let nMat = Self.normalMatrix(for: worldMatrix)
            let localCenter = mesh.localBoundsMin * 0.5 + mesh.localBoundsMax * 0.5
            let wc4 = worldMatrix * SIMD4<Float>(localCenter.x, localCenter.y, localCenter.z, 1.0)
            let worldCenter = SIMD3<Float>(wc4.x, wc4.y, wc4.z)

            for submesh in mesh.submeshes where submesh.indexCount > 0 {
                let item = RenderDrawItem(
                    mesh: mesh,
                    submesh: submesh,
                    worldMatrix: worldMatrix,
                    normalMatrix: nMat,
                    worldCenter: worldCenter,
                    castsShadow: node.castsShadow,
                    receivesReflection: node.receivesReflection,
                    passTag: node.passTag
                )

                if node.castsShadow && submesh.primitiveType == .triangle &&
                    submesh.material.alphaMode != .blend &&
                    submesh.material.blendMode != .additive &&
                    node.passTag == .opaque
                {
                    shadowCasters.append(item)
                }

                switch node.passTag {
                case .stageGrid:
                    opaque.append(item)
                case .opaque:
                    if Self.requiresTranslucentBlend(for: submesh.material) {
                        translucent.append(item)
                    } else {
                        opaque.append(item)
                    }
                case .translucent:
                    translucent.append(item)
                case .wireframe:
                    wireframe.append(item)
                case .billboard:
                    billboard.append(item)
                case .mote:
                    mote.append(item)
                case .lightHalo:
                    lightHalo.append(item)
                case .snow:
                    snow.append(item)
                }
            }
        }

        for child in node.children {
            collectDrawItems(
                node: child,
                parentTransform: worldMatrix,
                opaque: &opaque,
                translucent: &translucent,
                wireframe: &wireframe,
                billboard: &billboard,
                mote: &mote,
                lightHalo: &lightHalo,
                snow: &snow,
                shadowCasters: &shadowCasters
            )
        }
    }

    private func drawStageGridMesh(
        encoder: MTLRenderCommandEncoder,
        mesh: StageMesh,
        modelMatrix: simd_float4x4,
        depthState: MTLDepthStencilState,
        extraFlag: UInt32,
        defaultHologramTint: SIMD3<Float>
    ) {
        guard let submesh = mesh.submeshes.first else { return }
        encoder.setRenderPipelineState(stageGridPipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.none)

        var objUniforms = makeObjectUniforms(
            modelMatrix: modelMatrix,
            normalMatrix: matrix_identity_float4x4,
            material: submesh.material,
            reflectionOpacity: 0.0,
            extraFlags: extraFlag,
            defaultHologramTint: defaultHologramTint
        )
        encoder.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&objUniforms, length: MemoryLayout<ObjectUniformsGPU>.stride, index: 3)
        encoder.setFragmentBytes(&objUniforms, length: MemoryLayout<ObjectUniformsGPU>.stride, index: 3)
        encoder.drawIndexedPrimitives(
            type: submesh.primitiveType,
            indexCount: submesh.indexCount,
            indexType: submesh.indexType,
            indexBuffer: submesh.indexBuffer,
            indexBufferOffset: 0
        )
    }

    private func drawItem(
        encoder: MTLRenderCommandEncoder,
        item: RenderDrawItem,
        modelMatrix: simd_float4x4,
        normalMatrix: simd_float4x4,
        reflectionOpacity: Float,
        extraFlags: UInt32 = 0,
        defaultHologramTint: SIMD3<Float>,
        primitiveTypeOverride: MTLPrimitiveType? = nil
    ) {
        let material = item.submesh.material
        var objUniforms = makeObjectUniforms(
            modelMatrix: modelMatrix,
            normalMatrix: normalMatrix,
            material: material,
            reflectionOpacity: reflectionOpacity,
            extraFlags: extraFlags,
            defaultHologramTint: defaultHologramTint
        )

        encoder.setVertexBuffer(item.mesh.vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&objUniforms, length: MemoryLayout<ObjectUniformsGPU>.stride, index: 3)
        encoder.setFragmentBytes(&objUniforms, length: MemoryLayout<ObjectUniformsGPU>.stride, index: 3)

        encoder.setFragmentTexture(material.albedoTexture ?? whiteSRGBTexture, index: 0)
        encoder.setFragmentTexture(material.normalTexture ?? flatNormalTexture, index: 1)
        encoder.setFragmentTexture(material.roughnessTexture ?? whiteLinearTexture, index: 2)
        encoder.setFragmentTexture(material.metallicTexture ?? whiteLinearTexture, index: 3)
        encoder.setFragmentTexture(material.emissiveTexture ?? whiteSRGBTexture, index: 4)

        encoder.drawIndexedPrimitives(
            type: primitiveTypeOverride ?? item.submesh.primitiveType,
            indexCount: item.submesh.indexCount,
            indexType: item.submesh.indexType,
            indexBuffer: item.submesh.indexBuffer,
            indexBufferOffset: 0
        )
    }

    // MARK: - Uniform & Matrix Builders

    private func makeFrameUniforms(
        viewProjection: simd_float4x4,
        lightViewProjection: simd_float4x4,
        eyeStagePos: SIMD3<Float>,
        geometry: FoldedStageGeometry,
        content: StageContent,
        look: StageLook,
        time: Float,
        isFloorPanel: Bool,
        stageAnchorOffset: SIMD3<Float> = .zero,
        accentColor: SIMD3<Float>? = nil
    ) -> FrameUniformsGPU {
        let accent = accentColor ?? content.accentColor
        let glowXZ = content.glowCenterStageXZ + SIMD2<Float>(stageAnchorOffset.x, stageAnchorOffset.z)
        let isDeepRoom = (geometry.backWallMode == .deepRoom)
        return FrameUniformsGPU(
            viewProjection: viewProjection,
            lightViewProjection: lightViewProjection,
            eyeStagePos: SIMD4<Float>(eyeStagePos.x, eyeStagePos.y, eyeStagePos.z, time),
            lightDirAndIntensity: SIMD4<Float>(keyLightDirection.x, keyLightDirection.y, keyLightDirection.z, look == .solid ? 0.84 : 0.70),
            accentAndLook: SIMD4<Float>(accent.x, accent.y, accent.z, look == .hologram ? 1.0 : 0.0),
            glowCenterAndParams: SIMD4<Float>(glowXZ.x, glowXZ.y, max(content.glowRadiusMeters, 0.015), isFloorPanel ? 1.0 : 0.0),
            stageDims: SIMD4<Float>(geometry.widthMeters, geometry.wallHeightMeters, geometry.floorDepthMeters, geometry.curvedBandWidthMeters),
            roomParams: SIMD4<Float>(isDeepRoom ? 1.0 : 0.0, isDeepRoom ? 0.0 : 1.0, 0.0, 0.0)
        )
    }

    private func makeObjectUniforms(
        modelMatrix: simd_float4x4,
        normalMatrix: simd_float4x4,
        material: StageMaterial,
        reflectionOpacity: Float,
        extraFlags: UInt32,
        defaultHologramTint: SIMD3<Float>
    ) -> ObjectUniformsGPU {
        var flags: UInt32 = extraFlags
        if material.usesVertexColor { flags |= MaterialFlagBits.usesVertexColor }
        if material.unlit { flags |= MaterialFlagBits.unlit }
        if material.albedoTexture != nil { flags |= MaterialFlagBits.hasAlbedoTex }
        if material.normalTexture != nil { flags |= MaterialFlagBits.hasNormalTex }
        if material.roughnessTexture != nil { flags |= MaterialFlagBits.hasRoughnessTex }
        if material.metallicTexture != nil { flags |= MaterialFlagBits.hasMetallicTex }
        if material.emissiveTexture != nil { flags |= MaterialFlagBits.hasEmissiveTex }
        if material.alphaMode == .mask { flags |= MaterialFlagBits.alphaMask }
        if material.twinkleEnabled { flags |= MaterialFlagBits.twinkleEmissive }
        if material.starFlareEnabled { flags |= MaterialFlagBits.starFlare }

        let safeAlphaCutoff: Float = material.alphaCutoff.isFinite
            ? min(max(material.alphaCutoff, 0.0), 1.0)
            : 0.5
        let holoTint = material.hologramTint ?? defaultHologramTint
        let hasHoloTint: Float = material.hologramTint != nil ? 1.0 : 0.0

        return ObjectUniformsGPU(
            modelMatrix: modelMatrix,
            normalMatrix: normalMatrix,
            baseColor: material.baseColor,
            emissiveAndOpacity: SIMD4<Float>(material.emissive.x, material.emissive.y, material.emissive.z, material.opacity),
            pbrParams: SIMD4<Float>(material.metallic, material.roughness, reflectionOpacity, safeAlphaCutoff),
            hologramTintAndFlags: SIMD4<Float>(holoTint.x, holoTint.y, holoTint.z, hasHoloTint),
            materialFlags: SIMD4<UInt32>(flags, 0, material.lightingModeIndex, 0),
            holoTransmissionParams: SIMD4<Float>(0.0, 0.0, 0.0, 0.0),
            holoTransmissionExtra: SIMD4<Float>(0.0, 0.0, material.snowBoxParams.x, material.snowBoxParams.y)
        )
    }

    private func computeLightViewProjection(
        geometry: FoldedStageGeometry,
        stageAnchorOffset: SIMD3<Float> = .zero
    ) -> simd_float4x4 {
        Self.computeShadowViewProjection(
            geometry: geometry,
            lightDirection: keyLightDirection,
            stageAnchorOffset: stageAnchorOffset
        )
    }

    private nonisolated static func translationMatrix(_ translation: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(translation.x, translation.y, translation.z, 1)
        ))
    }

    nonisolated static func stageGridModelMatrix(
        backWallMode: BackWallMode,
        stageAnchorOffset: SIMD3<Float>
    ) -> simd_float4x4 {
        guard backWallMode == .deepRoom else {
            return matrix_identity_float4x4
        }
        let safeOffset = SIMD3<Float>(
            stageAnchorOffset.x.isFinite ? stageAnchorOffset.x : 0.0,
            stageAnchorOffset.y.isFinite ? stageAnchorOffset.y : 0.0,
            stageAnchorOffset.z.isFinite ? stageAnchorOffset.z : 0.0
        )
        return translationMatrix(safeOffset)
    }

    nonisolated static func computeShadowViewProjection(
        geometry: FoldedStageGeometry,
        lightDirection: SIMD3<Float> = defaultKeyLightDirection,
        stageAnchorOffset: SIMD3<Float> = .zero
    ) -> simd_float4x4 {
        let dir = simd_length_squared(lightDirection) > 1e-6 ? simd_normalize(lightDirection) : defaultKeyLightDirection
        let scale = max(geometry.panelScale, 1.0)
        let safeOffset = SIMD3<Float>(
            stageAnchorOffset.x.isFinite ? stageAnchorOffset.x : 0.0,
            stageAnchorOffset.y.isFinite ? stageAnchorOffset.y : 0.0,
            stageAnchorOffset.z.isFinite ? stageAnchorOffset.z : 0.0
        )
        let boxMin = SIMD3<Float>(-0.080 * scale, -0.010 * scale, -0.068 * scale) + safeOffset
        let boxMax = SIMD3<Float>(0.080 * scale, 0.120 * scale, 0.095 * scale) + safeOffset

        let target = 0.5 * (boxMin + boxMax)
        let lightPos = target + dir * (0.32 * scale)

        let upHint = abs(dir.y) > 0.98 ? SIMD3<Float>(0, 0, -1) : SIMD3<Float>(0, 1, 0)
        let forward = simd_normalize(target - lightPos)
        let right = simd_normalize(simd_cross(forward, upHint))
        let upVec = simd_cross(right, forward)

        let view = simd_float4x4(columns: (
            SIMD4<Float>(right.x, upVec.x, -forward.x, 0),
            SIMD4<Float>(right.y, upVec.y, -forward.y, 0),
            SIMD4<Float>(right.z, upVec.z, -forward.z, 0),
            SIMD4<Float>(-simd_dot(right, lightPos), -simd_dot(upVec, lightPos), simd_dot(forward, lightPos), 1)
        ))

        let corners: [SIMD3<Float>] = [
            SIMD3<Float>(boxMin.x, boxMin.y, boxMin.z),
            SIMD3<Float>(boxMax.x, boxMin.y, boxMin.z),
            SIMD3<Float>(boxMin.x, boxMax.y, boxMin.z),
            SIMD3<Float>(boxMax.x, boxMax.y, boxMin.z),
            SIMD3<Float>(boxMin.x, boxMin.y, boxMax.z),
            SIMD3<Float>(boxMax.x, boxMin.y, boxMax.z),
            SIMD3<Float>(boxMin.x, boxMax.y, boxMax.z),
            SIMD3<Float>(boxMax.x, boxMax.y, boxMax.z)
        ]

        var minX = Float.greatestFiniteMagnitude
        var maxX = -Float.greatestFiniteMagnitude
        var minY = Float.greatestFiniteMagnitude
        var maxY = -Float.greatestFiniteMagnitude
        var minDepth = Float.greatestFiniteMagnitude
        var maxDepth = -Float.greatestFiniteMagnitude

        for corner in corners {
            let viewPt = view * SIMD4<Float>(corner.x, corner.y, corner.z, 1.0)
            minX = min(minX, viewPt.x)
            maxX = max(maxX, viewPt.x)
            minY = min(minY, viewPt.y)
            maxY = max(maxY, viewPt.y)
            let depth = -viewPt.z
            minDepth = min(minDepth, depth)
            maxDepth = max(maxDepth, depth)
        }

        let padXY: Float = 0.004 * scale
        let leftBound = minX - padXY
        let rightBound = maxX + padXY
        let bottomBound = minY - padXY
        let topBound = maxY + padXY
        let nearBound = max(0.01, minDepth - 0.015 * scale)
        let farBound = max(nearBound + 0.05, maxDepth + 0.015 * scale)

        let ortho = simd_float4x4(columns: (
            SIMD4<Float>(2.0 / (rightBound - leftBound), 0, 0, 0),
            SIMD4<Float>(0, 2.0 / (topBound - bottomBound), 0, 0),
            SIMD4<Float>(0, 0, -1.0 / (farBound - nearBound), 0),
            SIMD4<Float>(
                -(rightBound + leftBound) / (rightBound - leftBound),
                -(topBound + bottomBound) / (topBound - bottomBound),
                -nearBound / (farBound - nearBound),
                1
            )
        ))

        return ortho * view
    }

    private static func normalMatrix(for matrix: simd_float4x4) -> simd_float4x4 {
        let upper = simd_float3x3(
            SIMD3<Float>(matrix.columns.0.x, matrix.columns.0.y, matrix.columns.0.z),
            SIMD3<Float>(matrix.columns.1.x, matrix.columns.1.y, matrix.columns.1.z),
            SIMD3<Float>(matrix.columns.2.x, matrix.columns.2.y, matrix.columns.2.z)
        )
        let det = simd_determinant(upper)
        let invTranspose: simd_float3x3 = abs(det) > 1e-8 ? simd_transpose(simd_inverse(upper)) : matrix_identity_float3x3
        return simd_float4x4(columns: (
            SIMD4<Float>(invTranspose.columns.0, 0),
            SIMD4<Float>(invTranspose.columns.1, 0),
            SIMD4<Float>(invTranspose.columns.2, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
    }

    // MARK: - Stage Quad & Curved-Band Overlay Generation

    private func rebuildStageQuadsIfNeeded(geometry: FoldedStageGeometry) {
        if cachedGeometryKey == geometry && floorQuadMesh != nil && wallQuadMesh != nil {
            return
        }
        cachedGeometryKey = geometry

        let halfW = geometry.widthMeters * 0.5
        let floor = geometry.floorPanel
        let fNormal = floor.normal

        if geometry.backWallMode == .deepRoom {
            let scale = max(geometry.panelScale, 1.0)
            let deepHalfW = max(0.30 * scale, halfW)
            let deepMinZ = -0.26 * scale
            let frontZ = floor.pa.z + 0.09 * scale
            let floorVertices: [StageVertex] = [
                StageVertex(position: SIMD3<Float>(-deepHalfW, 0.0, frontZ), normal: fNormal, uv0: SIMD2<Float>(-deepHalfW, frontZ)),
                StageVertex(position: SIMD3<Float>(deepHalfW, 0.0, frontZ), normal: fNormal, uv0: SIMD2<Float>(deepHalfW, frontZ)),
                StageVertex(position: SIMD3<Float>(deepHalfW, 0.0, deepMinZ), normal: fNormal, uv0: SIMD2<Float>(deepHalfW, deepMinZ)),
                StageVertex(position: SIMD3<Float>(-deepHalfW, 0.0, deepMinZ), normal: fNormal, uv0: SIMD2<Float>(-deepHalfW, deepMinZ))
            ]
            floorQuadMesh = ProceduralPrimitives.makeMesh(
                device: device,
                vertices: floorVertices,
                indices: [0, 1, 2, 0, 2, 3],
                primitiveType: .triangle
            )
        } else {
            let fDepth = geometry.floorDepthMeters
            let floorVertices: [StageVertex] = [
                StageVertex(position: floor.pa, normal: fNormal, uv0: SIMD2<Float>(-halfW, fDepth)),
                StageVertex(position: floor.pb, normal: fNormal, uv0: SIMD2<Float>(halfW, fDepth)),
                StageVertex(position: floor.pd, normal: fNormal, uv0: SIMD2<Float>(halfW, 0.0)),
                StageVertex(position: floor.pc, normal: fNormal, uv0: SIMD2<Float>(-halfW, 0.0))
            ]
            floorQuadMesh = ProceduralPrimitives.makeMesh(
                device: device,
                vertices: floorVertices,
                indices: [0, 1, 2, 0, 2, 3],
                primitiveType: .triangle
            )
        }

        let wall = geometry.virtualBackWallPanel
        let wNormal = wall.normal
        let wHeight = wall.height
        let wallVertices: [StageVertex] = [
            StageVertex(position: wall.pa, normal: wNormal, uv0: SIMD2<Float>(-halfW, 0.0)),
            StageVertex(position: wall.pb, normal: wNormal, uv0: SIMD2<Float>(halfW, 0.0)),
            StageVertex(position: wall.pd, normal: wNormal, uv0: SIMD2<Float>(halfW, wHeight)),
            StageVertex(position: wall.pc, normal: wNormal, uv0: SIMD2<Float>(-halfW, wHeight))
        ]
        wallQuadMesh = ProceduralPrimitives.makeMesh(
            device: device,
            vertices: wallVertices,
            indices: [0, 1, 2, 0, 2, 3],
            primitiveType: .triangle
        )

        let bandHalf = max(geometry.curvedBandWidthMeters * 0.5, 0.002)
        let bandColor = SIMD4<Float>(0.98, 0.72, 0.24, 0.45)
        let creaseColor = SIMD4<Float>(0.30, 0.85, 1.0, 0.25)

        let wallUp = geometry.wallUpDirection
        let wallLift = geometry.wallNormal * 0.00025
        let wallBandBase = geometry.wallPanel.pa + wallUp * bandHalf + wallLift
        let wallBandEnd = geometry.wallPanel.pb + wallUp * bandHalf + wallLift

        let floorBandZ = geometry.floorPanel.pc.z + bandHalf
        let floorBandL = SIMD3<Float>(-halfW, 0.00025, floorBandZ)
        let floorBandR = SIMD3<Float>(halfW, 0.00025, floorBandZ)

        var bandSegments: [(SIMD3<Float>, SIMD3<Float>, SIMD4<Float>)] = []
        let dashCount = 18
        for dashIdx in 0..<dashCount where dashIdx % 2 == 0 {
            let t0 = Float(dashIdx) / Float(dashCount)
            let t1 = Float(dashIdx + 1) / Float(dashCount)
            bandSegments.append((
                simd_mix(floorBandL, floorBandR, SIMD3<Float>(repeating: t0)),
                simd_mix(floorBandL, floorBandR, SIMD3<Float>(repeating: t1)),
                bandColor
            ))
            bandSegments.append((
                simd_mix(wallBandBase, wallBandEnd, SIMD3<Float>(repeating: t0)),
                simd_mix(wallBandBase, wallBandEnd, SIMD3<Float>(repeating: t1)),
                bandColor
            ))
        }
        bandSegments.append((
            SIMD3<Float>(-halfW * 0.92, 0.0002, 0.0),
            SIMD3<Float>(halfW * 0.92, 0.0002, 0.0),
            creaseColor
        ))

        curvedBandOverlayMesh = ProceduralPrimitives.makeWireframeLines(device: device, segments: bandSegments)
    }

    // MARK: - Dynamic Depth Texture Management

    private func ensureDepthTexture(width: Int, height: Int) {
        if depthTexture != nil && depthTextureWidth == width && depthTextureHeight == height {
            return
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.renderTarget]
        desc.storageMode = .private
        depthTexture = device.makeTexture(descriptor: desc)
        depthTextureWidth = width
        depthTextureHeight = height
    }

    // MARK: - Pipeline & LiveContainer-Safe Shader Library Factory

    private enum PipelineBlendMode {
        case opaque
        case alpha
        case premultipliedAlpha
        case additiveAlpha
        case depthOnly
    }

    private static func loadShaderLibrary(device: MTLDevice) throws -> MTLLibrary {
        if let mainBundleLib = try? device.makeDefaultLibrary(bundle: Bundle.main),
           mainBundleLib.functionNames.contains("stageVertex") {
            return mainBundleLib
        }

        let classBundle = Bundle(for: StageRenderer.self)
        if let classBundleLib = try? device.makeDefaultLibrary(bundle: classBundle),
           classBundleLib.functionNames.contains("stageVertex") {
            return classBundleLib
        }

        if let defaultLib = device.makeDefaultLibrary(),
           defaultLib.functionNames.contains("stageVertex") {
            return defaultLib
        }

        let shaderURL = Bundle.main.url(forResource: "StageShaders", withExtension: "metal")
            ?? classBundle.url(forResource: "StageShaders", withExtension: "metal")

        guard let url = shaderURL else {
            throw StageRendererInitError.shaderLibraryUnavailable(
                details: "No default metallib with 'stageVertex' found in Bundle.main, class bundle, or device default, and StageShaders.metal was not found."
            )
        }

        let source: String
        do {
            source = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw StageRendererInitError.shaderLibraryUnavailable(
                details: "Could not read StageShaders.metal: \(error.localizedDescription)"
            )
        }

        do {
            return try device.makeLibrary(source: source, options: nil)
        } catch {
            throw StageRendererInitError.shaderLibraryUnavailable(
                details: "Metal shader compilation failed: \(error.localizedDescription)"
            )
        }
    }

    private static func makeShadowPipeline(
        device: MTLDevice,
        name: String,
        vertex: MTLFunction,
        fragment: MTLFunction? = nil
    ) throws -> MTLRenderPipelineState {
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertex
        desc.fragmentFunction = fragment
        desc.colorAttachments[0].pixelFormat = .invalid
        desc.depthAttachmentPixelFormat = .depth32Float
        do {
            return try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            throw StageRendererInitError.pipelineCreationFailed(name: name, underlyingError: error.localizedDescription)
        }
    }

    private static func makeColorPipeline(
        device: MTLDevice,
        name: String,
        vertex: MTLFunction,
        fragment: MTLFunction,
        blendMode: PipelineBlendMode
    ) throws -> MTLRenderPipelineState {
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertex
        desc.fragmentFunction = fragment
        desc.depthAttachmentPixelFormat = .depth32Float

        let colorAtt = desc.colorAttachments[0]!
        colorAtt.pixelFormat = .bgra8Unorm_srgb

        switch blendMode {
        case .opaque:
            colorAtt.isBlendingEnabled = false
        case .depthOnly:
            colorAtt.isBlendingEnabled = false
            colorAtt.writeMask = []
        case .alpha:
            colorAtt.isBlendingEnabled = true
            colorAtt.rgbBlendOperation = .add
            colorAtt.alphaBlendOperation = .add
            colorAtt.sourceRGBBlendFactor = .sourceAlpha
            colorAtt.destinationRGBBlendFactor = .oneMinusSourceAlpha
            colorAtt.sourceAlphaBlendFactor = .one
            colorAtt.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        case .premultipliedAlpha:
            colorAtt.isBlendingEnabled = true
            colorAtt.rgbBlendOperation = .add
            colorAtt.alphaBlendOperation = .add
            colorAtt.sourceRGBBlendFactor = .one
            colorAtt.destinationRGBBlendFactor = .oneMinusSourceAlpha
            colorAtt.sourceAlphaBlendFactor = .one
            colorAtt.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        case .additiveAlpha:
            colorAtt.isBlendingEnabled = true
            colorAtt.rgbBlendOperation = .add
            colorAtt.alphaBlendOperation = .add
            colorAtt.sourceRGBBlendFactor = .sourceAlpha
            colorAtt.destinationRGBBlendFactor = .one
            colorAtt.sourceAlphaBlendFactor = .one
            colorAtt.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }

        do {
            return try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            throw StageRendererInitError.pipelineCreationFailed(name: name, underlyingError: error.localizedDescription)
        }
    }

    private static func makeSolid1x1Texture(
        device: MTLDevice,
        pixelFormat: MTLPixelFormat,
        rgba: [UInt8]
    ) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: 1,
            height: 1,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        rgba.withUnsafeBytes { ptr in
            tex.replace(
                region: MTLRegionMake2D(0, 0, 1, 1),
                mipmapLevel: 0,
                withBytes: ptr.baseAddress!,
                bytesPerRow: 4
            )
        }
        return tex
    }
}
