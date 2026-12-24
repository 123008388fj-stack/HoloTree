#include <metal_stdlib>
using namespace metal;

// MARK: - Canonical Buffer Layouts (byte-for-byte identical to Swift)

// 80 bytes (5 x float4)
struct StageVertex {
    float4 position;   // offset 0:  xyz, 1.0
    float4 normal;     // offset 16: xyz, 0.0 (or point params for halo/snow)
    float4 tangent;    // offset 32: xyz, handedness (or snow spin/angle/size)
    float4 uvAndPad;   // offset 48: xy = uv0, z = phase, w = spiralHeightNorm
    float4 color;      // offset 64: linear RGBA
};

// 224 bytes (2 x float4x4 + 6 x float4)
struct FrameUniforms {
    float4x4 viewProjection;       // offset 0
    float4x4 lightViewProjection;  // offset 64
    float4 eyeStagePos;            // offset 128: xyz = eye pos (m), w = time (sec)
    float4 lightDirAndIntensity;   // offset 144: xyz = normalized dir toward key light, w = shadow strength
    float4 accentAndLook;          // offset 160: rgb = accentColor, w = 0 (solid) | 1 (hologram)
    float4 glowCenterAndParams;    // offset 176: xy = glowCenterStageXZ, z = glowRadiusMeters, w = isFloorPanel (0/1)
    float4 stageDims;              // offset 192: x = width, y = wallHeight, z = floorDepth, w = curvedBandWidth
    float4 roomParams;             // offset 208: x = isDeepRoom (0/1), y = clipReflectionAtCrease (0/1), zw = reserved
};

// 240 bytes (2 x float4x4 + 4 x float4 + uint4 + 2 x float4)
struct ObjectUniforms {
    float4x4 modelMatrix;            // offset 0
    float4x4 normalMatrix;           // offset 64
    float4 baseColor;                // offset 128
    float4 emissiveAndOpacity;       // offset 144: rgb = emissive, w = opacity
    float4 pbrParams;                // offset 160: x = metallic, y = roughness, z = reflectionOpacity, w = alphaCutoff
    float4 hologramTintAndFlags;     // offset 176: rgb = hologram tint (custom or default), w = hasCustomTint (0/1)
    uint4 materialFlags;             // offset 192: x = bitmask, y = reserved, z = lightingModeIndex, w = reserved
    float4 holoTransmissionParams;   // offset 208: reserved
    float4 holoTransmissionExtra;    // offset 224: xy = reserved, z = snowBox yMin, w = snowBox height
};

// materialFlags.x bit definitions
constant uint kFlagUsesVertexColor   = (1u << 0);
constant uint kFlagUnlit             = (1u << 1);
constant uint kFlagHasAlbedoTex      = (1u << 2);
constant uint kFlagHasNormalTex      = (1u << 3);
constant uint kFlagHasRoughnessTex   = (1u << 4);
constant uint kFlagHasMetallicTex    = (1u << 5);
constant uint kFlagHasEmissiveTex    = (1u << 6);
constant uint kFlagStageGridFloor    = (1u << 7);
constant uint kFlagStageGridWall     = (1u << 8);
constant uint kFlagClipBelowFadeMinY = (1u << 9);
constant uint kFlagAlphaMask         = (1u << 10);
constant uint kFlagTwinkleEmissive   = (1u << 11);
constant uint kFlagStarFlare         = (1u << 12);

struct ShadowMaskVertexOut {
    float4 clipPos [[position]];
    float2 uv;
    float4 color;
};

struct StageVertexOut {
    float4 clipPos [[position]];
    float3 worldPos;
    float3 worldNormal;
    float4 worldTangent;
    float4 uvPad;
    float4 color;
    float4 shadowCoord;
};

struct MoteVertexOut {
    float4 clipPos [[position]];
    float pointSize [[point_size]];
    float4 color;
    float twinkle;
};

struct LightHaloVertexOut {
    float4 clipPos [[position]];
    float pointSize [[point_size]];
    float4 color;
    float modulation;
};

struct SnowVertexOut {
    float4 clipPos [[position]];
    float pointSize [[point_size]];
    float4 color;
    float angle;
    float flakeStyle;
    float heightFade;
};

// MARK: - Shared GPU Lighting Show & Star Flare Helpers

inline float computeLightModulation(uint mode, float time, float phase, float spiralHeight) {
    if (mode == 0u) {
        // steady
        return 0.94 + 0.06 * sin(time * 1.4 + phase);
    } else if (mode == 1u) {
        // breathe
        return 0.38 + 0.62 * (0.5 + 0.5 * sin(time * 1.85 + phase * 0.35));
    } else if (mode == 3u) {
        // cascade: upward spiral wave along spiralHeight
        float wave = max(0.5 + 0.5 * sin(spiralHeight * 12.56637 - time * 3.8 + phase * 0.2), 0.0);
        return 0.24 + 0.96 * pow(wave, 2.2);
    } else {
        // twinkle (mode == 2): multi-harmonic organic starlight sparkle (~0.28 trough to ~1.35 peak)
        float w1 = 0.5 + 0.5 * sin(time * 2.35 + phase);
        float w2 = 0.5 + 0.5 * sin(time * 4.15 + phase * 2.37 + 1.13);
        float w3 = 0.5 + 0.5 * sin(time * 7.10 + phase * 4.19 + 2.41);
        float baseGlow = 0.28 + 0.42 * (0.60 * w1 + 0.40 * w2);
        float sparkle = pow(max(w1 * w2 * (0.55 + 0.45 * w3), 0.0), 1.65);
        return baseGlow + 0.68 * sparkle;
    }
}

inline float3 acesToneMap(float3 hdrColor) {
    float3 x = max(hdrColor, float3(0.0));
    return saturate((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14));
}

inline float4 evaluateStarFlareColor(
    float4 uvPad,
    float3 baseTint,
    float alpha,
    float time,
    bool useTwinkleMod,
    float lightMod
) {
    float2 p = (uvPad.xy - 0.5) * 2.0;
    float r = length(p);
    float radialMask = 1.0 - smoothstep(0.72, 1.0, r);
    if (radialMask <= 0.0005) {
        return float4(0.0);
    }

    float r2 = dot(p, p);
    float core = exp(-r2 * 8.5);
    float pinpoint = exp(-r2 * 30.0) * 0.65;

    // 4 slender primary cross rays
    float rayX = exp(-abs(p.y) * 26.0) * exp(-abs(p.x) * 2.5);
    float rayY = exp(-abs(p.x) * 26.0) * exp(-abs(p.y) * 2.5);
    float mainCross = (rayX + rayY) * 0.85;

    // 4 delicate 45-degree diagonal rays
    float2 d = float2(p.x + p.y, p.x - p.y) * 0.70710678;
    float diag1 = exp(-abs(d.y) * 32.0) * exp(-abs(d.x) * 4.2);
    float diag2 = exp(-abs(d.x) * 32.0) * exp(-abs(d.y) * 4.2);
    float diagRays = (diag1 + diag2) * 0.46;

    float breathe = 0.88 + 0.12 * sin(time * 2.1 + uvPad.z);
    float modScale = useTwinkleMod ? mix(0.78, 1.16, saturate((lightMod - 0.24) / 1.12)) : 1.0;
    float flareIntensity = (core + pinpoint + mainCross + diagRays) * breathe * modScale * radialMask;

    float rawStrength = flareIntensity * alpha;
    float outAlpha = saturate(rawStrength);
    float rgbBoost = (outAlpha > 1e-4) ? (rawStrength / outAlpha) : 1.0;

    float peakChannel = max(max(baseTint.r, baseTint.g), max(baseTint.b, 1.0));
    float3 hotWhite = float3(1.0, 0.99, 0.96) * peakChannel;
    float3 flareRGB = mix(baseTint, hotWhite, saturate(pinpoint * 0.80));
    return float4(flareRGB * rgbBoost, outAlpha);
}

// MARK: - Shadow Map Sampling (8-Tap Vogel-Disc PCF)

inline float interleavedGradientNoise(float2 pixelCoord) {
    float3 magic = float3(0.06711056, 0.00583715, 52.9829189);
    return fract(magic.z * fract(dot(pixelCoord, magic.xy)));
}

inline float sampleShadowPCF(
    float4 shadowCoord,
    float3 worldNormal,
    float3 lightDir,
    float2 screenXY,
    depth2d<float> shadowMap,
    sampler shadowSampler
) {
    float3 ndc = shadowCoord.xyz / max(shadowCoord.w, 1e-5);
    float2 uv = float2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5);

    if (uv.x <= 0.002 || uv.x >= 0.998 || uv.y <= 0.002 || uv.y >= 0.998 || ndc.z <= 0.0 || ndc.z >= 1.0) {
        return 1.0;
    }

    float nDotL = saturate(dot(worldNormal, lightDir));
    float bias = max(0.0014 * (1.0 - nDotL), 0.0006);
    float refDepth = ndc.z - bias;

    float2 texelSize = float2(1.0 / float(shadowMap.get_width()), 1.0 / float(shadowMap.get_height()));
    float filterRadius = 2.4;
    float baseAngle = interleavedGradientNoise(screenXY) * 6.2831853;

    float lit = 0.0;
    constexpr int kSamples = 8;
    constexpr float kGoldenAngle = 2.39996323;

    for (int i = 0; i < kSamples; ++i) {
        float r = sqrt((float(i) + 0.5) / float(kSamples)) * filterRadius;
        float theta = float(i) * kGoldenAngle + baseAngle;
        float2 offset = float2(cos(theta), sin(theta)) * r * texelSize;
        lit += shadowMap.sample_compare(shadowSampler, uv + offset, refDepth);
    }

    return lit / float(kSamples);
}

// MARK: - Studio Softbox Environment Reflection

inline float3 evaluateStudioEnvironment(float3 R, float roughness) {
    float3 dir = normalize(R);
    float skyBlend = smoothstep(-0.15, 0.75, dir.y);
    float3 baseEnv = mix(float3(0.015, 0.02, 0.03), float3(0.14, 0.17, 0.22), skyBlend);

    float softboxY = smoothstep(0.45 - roughness * 0.35, 0.88, dir.y);
    float softboxX = 1.0 - smoothstep(0.35, 0.85 + roughness * 0.3, abs(dir.x));
    float softboxZ = 1.0 - smoothstep(0.25, 0.85 + roughness * 0.3, abs(dir.z - 0.15));
    float softbox = softboxY * softboxX * softboxZ;

    float rimStrip = pow(saturate(dot(dir, normalize(float3(-0.68, 0.42, -0.58)))), mix(18.0, 3.0, roughness));

    float3 env = baseEnv;
    env += float3(1.15, 1.18, 1.24) * softbox * mix(1.0, 0.35, roughness);
    env += float3(0.32, 0.62, 0.92) * rimStrip * mix(0.65, 0.22, roughness);
    return env;
}

// MARK: - GGX PBR Helpers

inline float distributionGGX(float NdotH, float roughness) {
    float a = max(roughness * roughness, 0.002);
    float a2 = a * a;
    float denom = NdotH * NdotH * (a2 - 1.0) + 1.0;
    return a2 / (3.14159265 * denom * denom + 1e-6);
}

inline float geometrySchlickGGX(float NdotV, float roughness) {
    float r = roughness + 1.0;
    float k = (r * r) * 0.125;
    return NdotV / (NdotV * (1.0 - k) + k + 1e-6);
}

inline float geometrySmith(float NdotV, float NdotL, float roughness) {
    return geometrySchlickGGX(NdotV, roughness) * geometrySchlickGGX(NdotL, roughness);
}

inline float3 fresnelSchlick(float cosTheta, float3 F0) {
    return F0 + (1.0 - F0) * pow(saturate(1.0 - cosTheta), 5.0);
}

// MARK: - Vertex Shaders

vertex float4 shadowVertex(
    uint vertexID [[vertex_id]],
    device const StageVertex *vertices [[buffer(0)]],
    constant FrameUniforms &frame [[buffer(2)]],
    constant ObjectUniforms &object [[buffer(3)]]
) {
    StageVertex v = vertices[vertexID];
    float4 worldPos = object.modelMatrix * float4(v.position.xyz, 1.0);
    return frame.lightViewProjection * worldPos;
}

vertex ShadowMaskVertexOut shadowMaskVertex(
    uint vertexID [[vertex_id]],
    device const StageVertex *vertices [[buffer(0)]],
    constant FrameUniforms &frame [[buffer(2)]],
    constant ObjectUniforms &object [[buffer(3)]]
) {
    StageVertex v = vertices[vertexID];
    float4 worldPos = object.modelMatrix * float4(v.position.xyz, 1.0);
    ShadowMaskVertexOut out;
    out.clipPos = frame.lightViewProjection * worldPos;
    out.uv = v.uvAndPad.xy;
    out.color = v.color;
    return out;
}

fragment void shadowMaskFragment(
    ShadowMaskVertexOut in [[stage_in]],
    constant ObjectUniforms &object [[buffer(3)]],
    texture2d<float> albedoTex [[texture(0)]],
    sampler linearSampler [[sampler(0)]]
) {
    uint flags = object.materialFlags.x;
    float alpha = object.baseColor.a * object.emissiveAndOpacity.w;
    if ((flags & kFlagUsesVertexColor) != 0u) {
        alpha *= in.color.a;
    }
    if ((flags & kFlagHasAlbedoTex) != 0u) {
        alpha *= albedoTex.sample(linearSampler, in.uv).a;
    }
    if (alpha < object.pbrParams.w) {
        discard_fragment();
    }
}

vertex StageVertexOut stageVertex(
    uint vertexID [[vertex_id]],
    device const StageVertex *vertices [[buffer(0)]],
    constant FrameUniforms &frame [[buffer(2)]],
    constant ObjectUniforms &object [[buffer(3)]]
) {
    StageVertex v = vertices[vertexID];
    float4 worldPos = object.modelMatrix * float4(v.position.xyz, 1.0);
    float3x3 nMat = float3x3(object.normalMatrix[0].xyz, object.normalMatrix[1].xyz, object.normalMatrix[2].xyz);

    float3 rawNormal = nMat * v.normal.xyz;
    float nLen = length(rawNormal);
    float3 wNormal = (nLen > 1e-6) ? (rawNormal / nLen) : float3(0.0, 1.0, 0.0);

    float3 rawTangent = nMat * v.tangent.xyz;
    float tLen = length(rawTangent);
    float3 wTangent = (tLen > 1e-6) ? (rawTangent / tLen) : float3(1.0, 0.0, 0.0);

    StageVertexOut out;
    out.clipPos = frame.viewProjection * worldPos;
    out.worldPos = worldPos.xyz;
    out.worldNormal = wNormal;
    out.worldTangent = float4(wTangent, v.tangent.w);
    out.uvPad = v.uvAndPad;
    out.color = v.color;
    out.shadowCoord = frame.lightViewProjection * worldPos;
    return out;
}

// MARK: - Dotted Stage Grid Fragment Shader (Floor & Wall with Shadows + Pulse Glow)

fragment float4 stageGridFragment(
    StageVertexOut in [[stage_in]],
    constant FrameUniforms &frame [[buffer(2)]],
    constant ObjectUniforms &object [[buffer(3)]],
    depth2d<float> shadowMap [[texture(5)]],
    sampler shadowSampler [[sampler(2)]]
) {
    float2 uv = in.uvPad.xy;
    bool isFloor = (object.materialFlags.x & kFlagStageGridFloor) != 0u;
    bool isWall = (object.materialFlags.x & kFlagStageGridWall) != 0u;
    bool isDeepRoom = (frame.roomParams.x > 0.5);
    float halfW = max(frame.stageDims.x * 0.5, 0.01);
    float panelSpan = isWall ? max(frame.stageDims.y, 0.01) : max(frame.stageDims.z, 0.01);

    constexpr float pitch = 0.0064;
    constexpr float dotRadius = 0.00105;

    float2 gridPos = uv / pitch;
    float2 cell = fract(gridPos + 0.5) - 0.5;
    float distMeters = length(cell) * pitch;
    float aa = max(fwidth(distMeters), 0.00016);
    float dotMask = 1.0 - smoothstep(dotRadius - aa, dotRadius + aa, distMeters);

    float edgeFade;
    if (isFloor && isDeepRoom) {
        float deepDist = length(in.worldPos.xz - float2(0.0, 0.025));
        float horizonFade = 1.0 - smoothstep(0.08, 0.24, deepDist);
        float rearFade = smoothstep(-0.22, -0.02, in.worldPos.z);
        float frontFade = 1.0 - smoothstep(panelSpan - 0.010, panelSpan - 0.001, in.worldPos.z);
        edgeFade = saturate(horizonFade * (0.25 + 0.75 * rearFade) * frontFade);
    } else {
        float edgeX = 1.0 - smoothstep(halfW - 0.010, halfW - 0.001, abs(uv.x));
        float edgeFar = 1.0 - smoothstep(panelSpan - 0.010, panelSpan - 0.001, uv.y);
        edgeFade = saturate(edgeX * edgeFar);
    }

    float2 glowXZ = frame.glowCenterAndParams.xy;
    float glowRadius = max(frame.glowCenterAndParams.z, 0.022);
    float3 accent = frame.accentAndLook.rgb;
    float isHolo = frame.accentAndLook.w;
    float time = frame.eyeStagePos.w;

    float distFromGlow;
    if (isFloor) {
        float2 floorPosXZ = isDeepRoom ? in.worldPos.xz : uv;
        distFromGlow = length(floorPosXZ - glowXZ);
    } else {
        float wallLift = uv.y * 1.15;
        distFromGlow = length(float2(uv.x - glowXZ.x, wallLift + glowXZ.y * 0.35));
    }

    float radialGlow = exp(-(distFromGlow * distFromGlow) / (glowRadius * glowRadius * 1.50));

    float pulseRingBoost = 0.0;
    if (isFloor && isHolo > 0.5) {
        float pulsePhase = fract(time * 0.38);
        float pulseR = mix(0.008, glowRadius * 1.45, pulsePhase);
        float ringWidth = 0.0022;
        float ringDist = abs(distFromGlow - pulseR);
        float ringShape = exp(-(ringDist * ringDist) / (ringWidth * ringWidth));
        float ringFade = sin(pulsePhase * 3.14159265) * (1.0 - pulsePhase * 0.45);
        pulseRingBoost = ringShape * ringFade * 0.24;
    }

    float3 N = normalize(in.worldNormal);
    float3 L = normalize(frame.lightDirAndIntensity.xyz);
    float shadowRaw = sampleShadowPCF(in.shadowCoord, N, L, in.clipPos.xy, shadowMap, shadowSampler);
    float shadowMin = mix(0.15, 0.28, isHolo);
    float shadowFactor = mix(shadowMin, 1.0, shadowRaw);

    float3 solidDotCol = mix(float3(0.84, 0.90, 1.0), float3(0.76, 0.86, 1.0) + accent * 0.16, radialGlow * 0.28);
    float3 holoDotCol = mix(float3(0.20, 0.80, 1.0), accent * 0.80 + float3(0.24), radialGlow * 0.55);
    float3 dotColor = mix(solidDotCol, holoDotCol, isHolo);

    float dotVisibility = saturate(0.78 + 0.22 * radialGlow) * edgeFade;
    float3 dotsCol = dotColor * dotMask * dotVisibility * shadowFactor;

    float3 floorPoolCol = float3(0.0);
    float3 pedestalRingCol = float3(0.0);
    if (isFloor) {
        float poolRadius = glowRadius * 1.15;
        float poolFalloff = exp(-(distFromGlow * distFromGlow) / (poolRadius * poolRadius * 0.85));
        float contactDarken = mix(0.68, 1.0, smoothstep(0.0, glowRadius * 0.52, distFromGlow));
        float3 poolTint = mix(float3(0.56, 0.74, 0.96), accent * 0.58 + float3(0.42), 0.35);
        floorPoolCol = poolTint * poolFalloff * mix(0.14, 0.16, isHolo) * contactDarken * edgeFade * shadowFactor;

        float pedRadius = glowRadius * 0.92;
        float pedWidth = 0.0016;
        float pedDist = abs(distFromGlow - pedRadius);
        float pedMask = exp(-(pedDist * pedDist) / (pedWidth * pedWidth));
        float3 ringTint = mix(float3(0.62, 0.86, 1.0), accent * 0.65 + float3(0.35), 0.45);
        pedestalRingCol = ringTint * pedMask * mix(0.42, 0.58, isHolo) * edgeFade * mix(0.36, 1.0, shadowRaw);
    }

    float3 holoPulseCol = accent * pulseRingBoost * edgeFade * shadowFactor;
    float3 finalCol = dotsCol + floorPoolCol + pedestalRingCol + holoPulseCol;

    return float4(finalCol, 1.0);
}

// MARK: - Solid Studio PBR Fragment Shader (+ Floor Reflections, Twinkle & Star Flare)

fragment float4 solidFragment(
    StageVertexOut in [[stage_in]],
    bool isFrontFace [[front_facing]],
    constant FrameUniforms &frame [[buffer(2)]],
    constant ObjectUniforms &object [[buffer(3)]],
    texture2d<float> albedoTex [[texture(0)]],
    texture2d<float> normalTex [[texture(1)]],
    texture2d<float> roughnessTex [[texture(2)]],
    texture2d<float> metallicTex [[texture(3)]],
    texture2d<float> emissiveTex [[texture(4)]],
    depth2d<float> shadowMap [[texture(5)]],
    sampler linearSampler [[sampler(0)]],
    sampler shadowSampler [[sampler(2)]]
) {
    float reflectionOpacity = object.pbrParams.z;
    if (reflectionOpacity > 0.0) {
        if (in.worldPos.y > 0.0001) {
            discard_fragment();
        }
        if (frame.roomParams.y > 0.5 && in.worldPos.z < 0.0) {
            discard_fragment();
        }
    }

    float2 uv = in.uvPad.xy;
    uint flags = object.materialFlags.x;
    float time = frame.eyeStagePos.w;

    if ((flags & kFlagClipBelowFadeMinY) != 0u) {
        float fadeMinY = object.holoTransmissionParams.x;
        float fadeMaxY = object.holoTransmissionParams.y;
        if (fadeMaxY > fadeMinY + 1e-5) {
            float effectiveY = (reflectionOpacity > 0.0) ? (-in.worldPos.y) : in.worldPos.y;
            if (effectiveY < fadeMinY) {
                discard_fragment();
            }
        }
    }

    float4 albedoSample = object.baseColor;
    if ((flags & kFlagUsesVertexColor) != 0u) {
        albedoSample *= in.color;
    }
    if ((flags & kFlagHasAlbedoTex) != 0u) {
        albedoSample *= albedoTex.sample(linearSampler, uv);
    }

    float alpha = saturate(albedoSample.a * object.emissiveAndOpacity.w);
    if ((flags & kFlagAlphaMask) != 0u) {
        if (alpha < object.pbrParams.w) {
            discard_fragment();
        }
        alpha = 1.0;
    } else if (alpha < 0.005) {
        discard_fragment();
    }

    bool hasTwinkle = (flags & kFlagTwinkleEmissive) != 0u;
    float lightMod = hasTwinkle
        ? computeLightModulation(object.materialFlags.z, time, in.uvPad.z, in.uvPad.w)
        : 1.0;

    float3 emissive = object.emissiveAndOpacity.rgb;
    if ((flags & kFlagHasEmissiveTex) != 0u) {
        emissive *= emissiveTex.sample(linearSampler, uv).rgb;
    }
    if (hasTwinkle) {
        emissive *= lightMod;
    }

    if ((flags & kFlagStarFlare) != 0u) {
        float3 flareTint = albedoSample.rgb + object.emissiveAndOpacity.rgb * 0.65;
        float4 flareOut = evaluateStarFlareColor(in.uvPad, flareTint, alpha, time, hasTwinkle, lightMod);
        if (flareOut.a <= 0.0005) {
            discard_fragment();
        }
        if (reflectionOpacity > 0.0) {
            float mirrorDepth = max(-in.worldPos.y, 0.0);
            float mirrorFade = exp(-mirrorDepth * 44.0) * reflectionOpacity;
            return float4(flareOut.rgb * mirrorFade, flareOut.a * mirrorFade);
        }
        return flareOut;
    }

    float3 finalColor;

    if ((flags & kFlagUnlit) != 0u) {
        if (hasTwinkle) {
            // Preserve saturated ruby/gold/frost hues by tinting HDR emission with bulb vertex color
            // and applying filmic tonemapping so bright cores stay jewel-like without clipping flat white.
            float3 bulbHDR = albedoSample.rgb * (0.45 * lightMod + emissive);
            finalColor = acesToneMap(bulbHDR * 0.92);
        } else {
            finalColor = albedoSample.rgb + emissive;
        }
    } else {
        float3 N = normalize(in.worldNormal);
        if (!isFrontFace) {
            N = -N;
        }

        if ((flags & kFlagHasNormalTex) != 0u) {
            float3 T = in.worldTangent.xyz - N * dot(in.worldTangent.xyz, N);
            float tLen = length(T);
            if (tLen > 1e-5) {
                T /= tLen;
                float3 B = cross(N, T) * (in.worldTangent.w < 0.0 ? -1.0 : 1.0);
                float3 mapN = normalTex.sample(linearSampler, uv).xyz * 2.0 - 1.0;
                N = normalize(T * mapN.x + B * mapN.y + N * mapN.z);
            }
        }

        float metallic = saturate(object.pbrParams.x);
        if ((flags & kFlagHasMetallicTex) != 0u) {
            float4 mSample = metallicTex.sample(linearSampler, uv);
            metallic *= mSample.b;
        }

        float roughness = clamp(object.pbrParams.y, 0.05, 0.98);
        if ((flags & kFlagHasRoughnessTex) != 0u) {
            float4 rSample = roughnessTex.sample(linearSampler, uv);
            roughness = clamp(roughness * rSample.g, 0.05, 0.98);
        }

        float3 V = normalize(frame.eyeStagePos.xyz - in.worldPos);
        float NdotV = max(dot(N, V), 0.001);
        float3 albedo = albedoSample.rgb;
        float3 F0 = mix(float3(0.04), albedo, metallic);

        float3 L = normalize(frame.lightDirAndIntensity.xyz);
        float NdotL = max(dot(N, L), 0.0);
        float shadow = (reflectionOpacity > 0.0)
            ? 1.0
            : sampleShadowPCF(in.shadowCoord, N, L, in.clipPos.xy, shadowMap, shadowSampler);

        float3 H = normalize(V + L);
        float NdotH = max(dot(N, H), 0.0);
        float HdotV = max(dot(H, V), 0.0);

        float D = distributionGGX(NdotH, roughness);
        float G = geometrySmith(NdotV, NdotL, roughness);
        float3 F = fresnelSchlick(HdotV, F0);

        float3 kD = (1.0 - F) * (1.0 - metallic);
        float3 diffuseKey = kD * albedo / 3.14159265;
        float3 specKey = (D * G * F) / max(4.0 * NdotV * NdotL, 0.001);
        float3 keyRadiance = float3(2.90, 2.86, 2.82);
        float3 directKey = (diffuseKey + specKey) * keyRadiance * NdotL * shadow;

        float3 sideFillDir = normalize(float3(-0.70, 0.25, 0.65));
        float sideNdotL = max(dot(N, sideFillDir), 0.0);
        float3 sideH = normalize(V + sideFillDir);
        float sideSpec = pow(max(dot(N, sideH), 0.0), mix(42.0, 8.0, roughness)) * (0.18 + 0.45 * metallic);
        float3 sideFillLight = (kD * albedo * 0.34 + F0 * sideSpec) * float3(0.68, 0.84, 1.0) * sideNdotL;

        float3 backRimDir = normalize(float3(-0.32, 0.48, -0.82));
        float backRimNdotL = max(dot(N, backRimDir), 0.0);
        float rimFresnel = pow(1.0 - NdotV, 3.0);
        float3 backRimLight = (kD * albedo * 0.14 + F0 * 0.45) * float3(0.60, 0.82, 1.0) * (backRimNdotL * 0.6 + rimFresnel * 0.45);

        float3 R = reflect(-V, N);
        float3 envSpec = evaluateStudioEnvironment(R, roughness) * fresnelSchlick(NdotV, F0) * mix(1.15, 0.30, roughness);
        float hemi = 0.5 + 0.5 * N.y;
        float3 envDiffuse = kD * albedo * mix(float3(0.06, 0.07, 0.10), float3(0.28, 0.31, 0.36), hemi);

        float heightAboveFloor = (reflectionOpacity > 0.0) ? max(-in.worldPos.y, 0.0) : max(in.worldPos.y, 0.0);
        float contactAO = mix(0.46, 1.0, smoothstep(0.0, 0.014, heightAboveFloor));

        float3 hdrColor = (directKey + sideFillLight + backRimLight + envDiffuse + envSpec) * contactAO + emissive;
        finalColor = acesToneMap(hdrColor);
    }

    if (reflectionOpacity > 0.0) {
        float mirrorDepth = max(-in.worldPos.y, 0.0);
        float mirrorFade = exp(-mirrorDepth * 44.0) * reflectionOpacity;
        return float4(finalColor * mirrorFade, alpha * mirrorFade);
    }

    return float4(finalColor, alpha);
}

// MARK: - 2-Pass Depth-Prepass Hologram Shaders

fragment float4 hologramDepthFragment(
    StageVertexOut in [[stage_in]],
    constant ObjectUniforms &object [[buffer(3)]],
    texture2d<float> albedoTex [[texture(0)]],
    sampler linearSampler [[sampler(0)]]
) {
    uint flags = object.materialFlags.x;
    float alpha = object.baseColor.a * object.emissiveAndOpacity.w;
    if ((flags & kFlagUsesVertexColor) != 0u) {
        alpha *= in.color.a;
    }
    if ((flags & kFlagHasAlbedoTex) != 0u) {
        alpha *= albedoTex.sample(linearSampler, in.uvPad.xy).a;
    }
    if ((flags & kFlagAlphaMask) != 0u) {
        if (alpha < object.pbrParams.w) {
            discard_fragment();
        }
    } else if (alpha < 0.05) {
        discard_fragment();
    }
    return float4(0.0);
}

fragment float4 hologramFragment(
    StageVertexOut in [[stage_in]],
    bool isFrontFace [[front_facing]],
    constant FrameUniforms &frame [[buffer(2)]],
    constant ObjectUniforms &object [[buffer(3)]],
    texture2d<float> albedoTex [[texture(0)]],
    sampler linearSampler [[sampler(0)]]
) {
    float2 uv = in.uvPad.xy;
    uint flags = object.materialFlags.x;
    float time = frame.eyeStagePos.w;

    float3 N = normalize(in.worldNormal);
    if (!isFrontFace) {
        N = -N;
    }
    float3 V = normalize(frame.eyeStagePos.xyz - in.worldPos);
    float ndotv = saturate(abs(dot(N, V)));

    float fresnel = pow(1.0 - ndotv, 2.25);

    float scanWave = sin(in.worldPos.y * 1600.0 - time * 5.0);
    float scanFine = sin(in.worldPos.y * 3200.0 + time * 2.2);
    float scanlines = 0.80 + 0.16 * scanWave + 0.04 * scanFine;
    float sweep = 0.90 + 0.10 * sin(in.worldPos.y * 95.0 - time * 2.4);

    float3 defaultHoloTint = object.hologramTintAndFlags.rgb;
    float3 holoBase = defaultHoloTint;
    float baseAlpha = object.baseColor.a * object.emissiveAndOpacity.w;
    if ((flags & kFlagUsesVertexColor) != 0u) {
        baseAlpha *= in.color.a;
    }
    float4 texSample = float4(1.0);
    if ((flags & kFlagHasAlbedoTex) != 0u) {
        texSample = albedoTex.sample(linearSampler, uv);
        baseAlpha *= texSample.a;
    }

    if (object.hologramTintAndFlags.w > 0.5) {
        holoBase = object.hologramTintAndFlags.rgb;
    } else if ((flags & kFlagHasAlbedoTex) != 0u) {
        holoBase = mix(texSample.rgb * object.baseColor.rgb, defaultHoloTint, 0.28);
    } else if ((flags & kFlagUsesVertexColor) != 0u) {
        holoBase = mix(in.color.rgb * object.baseColor.rgb, defaultHoloTint, 0.22);
    } else {
        float chroma = max(max(object.baseColor.r, object.baseColor.g), object.baseColor.b) -
                       min(min(object.baseColor.r, object.baseColor.g), object.baseColor.b);
        holoBase = mix(defaultHoloTint, object.baseColor.rgb, saturate(chroma * 1.4));
    }

    if ((flags & kFlagAlphaMask) != 0u) {
        if (baseAlpha < object.pbrParams.w) {
            discard_fragment();
        }
        baseAlpha = 1.0;
    } else if (baseAlpha < 0.01) {
        discard_fragment();
    }

    bool hasTwinkle = (flags & kFlagTwinkleEmissive) != 0u;
    float lightMod = hasTwinkle
        ? computeLightModulation(object.materialFlags.z, time, in.uvPad.z, in.uvPad.w)
        : 1.0;

    if ((flags & kFlagStarFlare) != 0u) {
        float3 flareTint = holoBase + object.emissiveAndOpacity.rgb * 0.65;
        float4 flareOut = evaluateStarFlareColor(in.uvPad, flareTint, baseAlpha, time, hasTwinkle, lightMod);
        if (flareOut.a <= 0.0005) {
            discard_fragment();
        }
        return flareOut;
    }

    float3 emissive = object.emissiveAndOpacity.rgb;
    if (hasTwinkle) {
        emissive *= lightMod;
    }

    float coreIntensity = 0.22 + 0.25 * ndotv;
    float rimIntensity = 1.25 * fresnel;
    float holoMod = hasTwinkle ? lightMod : 1.0;

    float3 col;
    if ((flags & kFlagUnlit) != 0u) {
        if (hasTwinkle) {
            float3 bulbHoloHDR = holoBase * (0.45 * holoMod * scanlines + emissive * 0.85);
            col = acesToneMap(bulbHoloHDR * 0.95);
        } else {
            col = holoBase * holoMod * scanlines + emissive * 0.90;
        }
    } else {
        col = holoBase * (coreIntensity + rimIntensity) * scanlines * sweep * holoMod + emissive * 0.85;
        float3 crestTint = mix(defaultHoloTint, float3(1.0), 0.55);
        col += crestTint * pow(fresnel, 4.0) * 0.55 * scanlines * holoMod;
    }

    float alphaMod = hasTwinkle ? saturate(0.35 + 0.65 * lightMod) : 1.0;
    float outAlpha = saturate((0.18 + 0.72 * fresnel) * baseAlpha * (0.88 + 0.12 * scanWave) * alphaMod);
    return float4(col, outAlpha);
}

// MARK: - Unlit Wireframe / Lines Fragment Shader

fragment float4 wireframeFragment(
    StageVertexOut in [[stage_in]],
    constant FrameUniforms &frame [[buffer(2)]],
    constant ObjectUniforms &object [[buffer(3)]]
) {
    uint flags = object.materialFlags.x;
    float4 col = object.baseColor;
    if ((flags & kFlagUsesVertexColor) != 0u) {
        col *= in.color;
    }
    col.a *= object.emissiveAndOpacity.w;
    col.rgb += object.emissiveAndOpacity.rgb;

    float boost = mix(1.0, 1.18, frame.accentAndLook.w);
    return float4(col.rgb * boost, saturate(col.a));
}

// MARK: - Crisp 3D Floating Billboard Typography Shader

fragment float4 billboardFragment(
    StageVertexOut in [[stage_in]],
    constant ObjectUniforms &object [[buffer(3)]],
    texture2d<float> albedoTex [[texture(0)]],
    sampler clampSampler [[sampler(1)]]
) {
    float4 tex = albedoTex.sample(clampSampler, in.uvPad.xy);
    float4 col = tex * object.baseColor;
    col.a *= object.emissiveAndOpacity.w;
    if (col.a < 0.01) {
        discard_fragment();
    }
    return col;
}

// MARK: - Floating Depth Motes Point Shaders

vertex MoteVertexOut moteVertex(
    uint vertexID [[vertex_id]],
    device const StageVertex *vertices [[buffer(0)]],
    constant FrameUniforms &frame [[buffer(2)]],
    constant ObjectUniforms &object [[buffer(3)]]
) {
    StageVertex v = vertices[vertexID];
    float time = frame.eyeStagePos.w;
    float phase = v.uvAndPad.x;
    float sizeScale = max(v.uvAndPad.y, 0.5);
    float speed = max(v.normal.x, 0.2);

    float3 pos = v.position.xyz;
    pos.x += sin(time * speed * 0.75 + phase) * 0.0018;
    pos.y += cos(time * speed * 0.90 + phase * 1.3) * 0.0022;
    pos.z += sin(time * speed * 0.60 + phase * 0.7) * 0.0016;

    float4 worldPos = object.modelMatrix * float4(pos, 1.0);
    float4 clipPos = frame.viewProjection * worldPos;

    MoteVertexOut out;
    out.clipPos = clipPos;
    float dist = max(clipPos.w, 0.12);
    out.pointSize = clamp((1.55 / dist) * sizeScale, 2.0, 7.5);
    out.color = v.color * object.baseColor;
    out.twinkle = 0.62 + 0.38 * sin(time * (1.2 + speed) + phase);
    return out;
}

fragment float4 moteFragment(
    MoteVertexOut in [[stage_in]],
    float2 pointCoord [[point_coord]],
    constant FrameUniforms &frame [[buffer(2)]]
) {
    float2 centered = pointCoord - float2(0.5);
    float r2 = dot(centered, centered);
    if (r2 > 0.25) {
        discard_fragment();
    }
    float falloff = exp(-r2 * 16.0);
    float isHolo = frame.accentAndLook.w;
    float3 tint = mix(float3(0.75, 0.85, 0.95), frame.accentAndLook.rgb, 0.65);
    float alpha = falloff * in.color.a * in.twinkle * mix(0.32, 0.58, isHolo);
    return float4(tint * in.color.rgb * 1.25, saturate(alpha));
}

// MARK: - Fairy-Light Additive OLED Halo Point Shaders

vertex LightHaloVertexOut lightHaloVertex(
    uint vertexID [[vertex_id]],
    device const StageVertex *vertices [[buffer(0)]],
    constant FrameUniforms &frame [[buffer(2)]],
    constant ObjectUniforms &object [[buffer(3)]]
) {
    StageVertex v = vertices[vertexID];
    float time = frame.eyeStagePos.w;
    float basePixelSize = max(v.normal.x, 8.0);
    float phase = v.uvAndPad.z;
    float spiralHeight = v.uvAndPad.w;
    uint mode = object.materialFlags.z;

    float mod = computeLightModulation(mode, time, phase, spiralHeight);

    float4 worldPos = object.modelMatrix * float4(v.position.xyz, 1.0);
    float4 clipPos = frame.viewProjection * worldPos;
    float dist = max(length(frame.eyeStagePos.xyz - worldPos.xyz), 0.12);
    float perspectiveScale = 0.42 / dist;
    float sizeMod = mix(0.72, 1.18, saturate((mod - 0.24) / 1.12));

    LightHaloVertexOut out;
    out.clipPos = clipPos;
    out.pointSize = clamp(basePixelSize * perspectiveScale * sizeMod, 4.0, 30.0);
    out.color = v.color * object.baseColor;
    out.color.a *= object.emissiveAndOpacity.w;
    out.modulation = mod;
    return out;
}

fragment float4 lightHaloFragment(
    LightHaloVertexOut in [[stage_in]],
    float2 pointCoord [[point_coord]],
    constant FrameUniforms &frame [[buffer(2)]]
) {
    float2 centered = pointCoord - float2(0.5);
    float r2 = dot(centered, centered);
    if (r2 > 0.25) {
        discard_fragment();
    }
    float edgeMask = 1.0 - smoothstep(0.14, 0.25, r2);
    float halo = exp(-r2 * 6.2) * edgeMask;
    float holoBoost = mix(1.0, 1.12, frame.accentAndLook.w);
    float intensity = halo * in.color.a * in.modulation * holoBoost;
    if (intensity <= 0.001) {
        discard_fragment();
    }
    float outAlpha = saturate(intensity);
    float rgbBoost = (outAlpha > 1e-4) ? (intensity / outAlpha) : 1.0;
    return float4(in.color.rgb * rgbBoost, outAlpha);
}

// MARK: - Cross-Crease 3D Falling Snowflake Point Shaders

vertex SnowVertexOut snowVertex(
    uint vertexID [[vertex_id]],
    device const StageVertex *vertices [[buffer(0)]],
    constant FrameUniforms &frame [[buffer(2)]],
    constant ObjectUniforms &object [[buffer(3)]]
) {
    StageVertex v = vertices[vertexID];
    float time = frame.eyeStagePos.w;

    float fallSpeed = max(v.normal.x, 0.002);
    float swayFreq = v.normal.y;
    float swayAmp = v.normal.z;

    float spinSpeed = v.tangent.x;
    float initialAngle = v.tangent.y;
    float basePixelSize = max(v.tangent.z, 3.0);

    float phase = v.uvAndPad.x;
    float flakeStyle = v.uvAndPad.y;

    float yMin = object.holoTransmissionExtra.z;
    float boxHeight = max(object.holoTransmissionExtra.w, 0.02);

    float startNormY = (v.position.y - yMin) / boxHeight;
    float normY = fract(startNormY - (time * fallSpeed) / boxHeight);
    float animY = yMin + normY * boxHeight;
    float animX = v.position.x + sin(time * swayFreq + phase) * swayAmp;
    float animZ = v.position.z + cos(time * swayFreq * 0.83 + phase * 1.37) * swayAmp * 0.85;

    float bottomFade = smoothstep(0.0, 0.12, normY);
    float topFade = 1.0 - smoothstep(0.88, 1.0, normY);
    float heightFade = bottomFade * topFade;

    float4 worldPos = object.modelMatrix * float4(animX, animY, animZ, 1.0);
    float4 clipPos = frame.viewProjection * worldPos;
    float dist = max(length(frame.eyeStagePos.xyz - worldPos.xyz), 0.12);

    SnowVertexOut out;
    out.clipPos = clipPos;
    out.pointSize = clamp(basePixelSize * (0.42 / dist), 3.0, 26.0);
    out.color = v.color * object.baseColor;
    out.color.a *= object.emissiveAndOpacity.w;
    out.angle = initialAngle + time * spinSpeed;
    out.flakeStyle = flakeStyle;
    out.heightFade = heightFade;
    return out;
}

fragment float4 snowFragment(
    SnowVertexOut in [[stage_in]],
    float2 pointCoord [[point_coord]],
    constant FrameUniforms &frame [[buffer(2)]]
) {
    float2 centered = pointCoord - float2(0.5);
    if (dot(centered, centered) > 0.25) {
        discard_fragment();
    }

    float cs = cos(in.angle);
    float sn = sin(in.angle);
    float2 p = float2(cs * centered.x - sn * centered.y, sn * centered.x + cs * centered.y);

    float2 q = p * 2.0;
    float rn = length(q);
    float theta = atan2(q.y, q.x);

    // Fold into 6-fold symmetric sector [-pi/6, +pi/6]
    constexpr float kSector = 1.04719755;
    float a = fract((theta + 3.14159265 + 0.5 * kSector) / kSector) * kSector - 0.5 * kSector;
    float2 s = float2(cos(a), abs(sin(a))) * rn;

    float style = fract(in.flakeStyle);

    // Primary crystal arm
    float armWidth = mix(0.068, 0.095, style);
    float mainArm = max(s.y - armWidth * (1.0 - s.x * 0.45), s.x - 0.90);

    // Two tiers of 60-degree dendritic branches
    constexpr float kCos60 = 0.5;
    constexpr float kSin60 = 0.8660254;
    float2 b1 = s - float2(0.36, 0.0);
    float2 b1r = float2(b1.x * kCos60 + b1.y * kSin60, abs(-b1.x * kSin60 + b1.y * kCos60));
    float branch1 = max(b1r.y - 0.048, max(-b1r.x, b1r.x - mix(0.28, 0.36, style)));

    float2 b2 = s - float2(0.62, 0.0);
    float2 b2r = float2(b2.x * kCos60 + b2.y * kSin60, abs(-b2.x * kSin60 + b2.y * kCos60));
    float branch2 = max(b2r.y - 0.040, max(-b2r.x, b2r.x - mix(0.18, 0.24, style)));

    // Hexagonal ice plate center
    float hexCore = (s.x * 0.8660254 + s.y * 0.5) - mix(0.22, 0.30, style);

    float sdf = min(min(mainArm, hexCore), min(branch1, branch2));
    float crystalMask = 1.0 - smoothstep(-0.02, 0.09, sdf);

    // Soft ice-crystal inner glow & smooth circular boundary
    float softCore = exp(-rn * rn * 5.2);
    float edgeFade = 1.0 - smoothstep(0.78, 1.0, rn);

    float shape = saturate(max(crystalMask * 0.92, softCore * 0.65)) * edgeFade;
    float alpha = saturate(shape * in.color.a * in.heightFade);
    if (alpha < 0.004) {
        discard_fragment();
    }

    float isHolo = frame.accentAndLook.w;
    float3 baseRGB = mix(in.color.rgb, mix(in.color.rgb, frame.accentAndLook.rgb, 0.35), isHolo);
    float3 crystalRGB = mix(baseRGB, float3(1.0, 1.0, 1.0), saturate(softCore * 0.55 + crystalMask * 0.25));

    // Premultiplied alpha output
    return float4(crystalRGB * alpha, alpha);
}
