import Foundation
import simd

public enum TreeTheme: String, CaseIterable, Codable, Sendable, Identifiable {
    case classic
    case frost
    case champagne

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .classic: return "经典红金"
        case .frost: return "冰雪蓝银"
        case .champagne: return "暖金香槟"
        }
    }

    public var shortLabel: String {
        switch self {
        case .classic: return "红金"
        case .frost: return "冰雪"
        case .champagne: return "香槟"
        }
    }

    public var accentLinearRGB: SIMD3<Float> {
        switch self {
        case .classic: return SIMD3<Float>(0.98, 0.76, 0.28)
        case .frost: return SIMD3<Float>(0.42, 0.80, 1.00)
        case .champagne: return SIMD3<Float>(1.00, 0.84, 0.56)
        }
    }

    public var hologramTintRGB: SIMD3<Float> {
        switch self {
        case .classic: return SIMD3<Float>(0.36, 0.96, 0.68)
        case .frost: return SIMD3<Float>(0.42, 0.86, 1.00)
        case .champagne: return SIMD3<Float>(1.00, 0.82, 0.44)
        }
    }

    public var foliageDeepColor: SIMD4<Float> {
        switch self {
        case .classic: return SIMD4<Float>(0.012, 0.068, 0.028, 1.0)
        case .frost: return SIMD4<Float>(0.018, 0.072, 0.095, 1.0)
        case .champagne: return SIMD4<Float>(0.018, 0.056, 0.032, 1.0)
        }
    }

    public var foliageMidColor: SIMD4<Float> {
        switch self {
        case .classic: return SIMD4<Float>(0.028, 0.175, 0.065, 1.0)
        case .frost: return SIMD4<Float>(0.065, 0.205, 0.245, 1.0)
        case .champagne: return SIMD4<Float>(0.042, 0.135, 0.072, 1.0)
        }
    }

    public var foliageTipColor: SIMD4<Float> {
        switch self {
        case .classic: return SIMD4<Float>(0.115, 0.295, 0.130, 1.0)
        case .frost: return SIMD4<Float>(0.68, 0.84, 0.94, 1.0)
        case .champagne: return SIMD4<Float>(0.34, 0.30, 0.16, 1.0)
        }
    }

    public var trunkColor: SIMD4<Float> {
        switch self {
        case .classic: return SIMD4<Float>(0.12, 0.055, 0.024, 1.0)
        case .frost: return SIMD4<Float>(0.10, 0.09, 0.10, 1.0)
        case .champagne: return SIMD4<Float>(0.14, 0.08, 0.04, 1.0)
        }
    }

    public var standColor: SIMD4<Float> {
        switch self {
        case .classic: return SIMD4<Float>(0.78, 0.56, 0.18, 1.0)
        case .frost: return SIMD4<Float>(0.68, 0.78, 0.88, 1.0)
        case .champagne: return SIMD4<Float>(0.88, 0.74, 0.48, 1.0)
        }
    }

    public var garlandColor: SIMD4<Float> {
        switch self {
        case .classic: return SIMD4<Float>(0.92, 0.68, 0.22, 1.0)
        case .frost: return SIMD4<Float>(0.76, 0.88, 0.98, 1.0)
        case .champagne: return SIMD4<Float>(0.96, 0.82, 0.54, 1.0)
        }
    }

    public var ornamentColors: [SIMD4<Float>] {
        switch self {
        case .classic:
            return [
                SIMD4<Float>(0.78, 0.04, 0.06, 1.0),
                SIMD4<Float>(0.94, 0.68, 0.16, 1.0),
                SIMD4<Float>(0.68, 0.03, 0.10, 1.0),
                SIMD4<Float>(0.96, 0.82, 0.44, 1.0),
                SIMD4<Float>(0.06, 0.44, 0.22, 1.0)
            ]
        case .frost:
            return [
                SIMD4<Float>(0.22, 0.62, 0.96, 1.0),
                SIMD4<Float>(0.86, 0.92, 0.98, 1.0),
                SIMD4<Float>(0.42, 0.78, 0.98, 1.0),
                SIMD4<Float>(0.68, 0.76, 0.92, 1.0),
                SIMD4<Float>(0.16, 0.34, 0.82, 1.0)
            ]
        case .champagne:
            return [
                SIMD4<Float>(0.94, 0.78, 0.46, 1.0),
                SIMD4<Float>(0.96, 0.90, 0.80, 1.0),
                SIMD4<Float>(0.80, 0.56, 0.32, 1.0),
                SIMD4<Float>(0.88, 0.68, 0.52, 1.0),
                SIMD4<Float>(0.98, 0.86, 0.62, 1.0)
            ]
        }
    }

    public var lightColors: [SIMD3<Float>] {
        switch self {
        case .classic:
            return [
                SIMD3<Float>(1.00, 0.80, 0.36),
                SIMD3<Float>(1.00, 0.68, 0.22),
                SIMD3<Float>(1.00, 0.92, 0.68),
                SIMD3<Float>(1.00, 0.24, 0.16),
                SIMD3<Float>(1.00, 0.76, 0.30)
            ]
        case .frost:
            return [
                SIMD3<Float>(0.62, 0.90, 1.00),
                SIMD3<Float>(0.92, 0.96, 1.00),
                SIMD3<Float>(0.36, 0.74, 1.00),
                SIMD3<Float>(0.76, 0.84, 1.00)
            ]
        case .champagne:
            return [
                SIMD3<Float>(1.00, 0.86, 0.54),
                SIMD3<Float>(1.00, 0.94, 0.76),
                SIMD3<Float>(1.00, 0.72, 0.36),
                SIMD3<Float>(1.00, 0.82, 0.58)
            ]
        }
    }

    public var starBaseColor: SIMD4<Float> {
        switch self {
        case .classic: return SIMD4<Float>(1.00, 0.84, 0.32, 1.0)
        case .frost: return SIMD4<Float>(0.86, 0.95, 1.00, 1.0)
        case .champagne: return SIMD4<Float>(1.00, 0.90, 0.62, 1.0)
        }
    }

    public var starEmissive: SIMD3<Float> {
        switch self {
        case .classic: return SIMD3<Float>(3.2, 2.3, 0.75)
        case .frost: return SIMD3<Float>(1.8, 2.6, 3.4)
        case .champagne: return SIMD3<Float>(3.0, 2.4, 1.25)
        }
    }

    public var giftPalettes: [(box: SIMD4<Float>, ribbon: SIMD4<Float>)] {
        switch self {
        case .classic:
            return [
                (SIMD4<Float>(0.68, 0.05, 0.08, 1.0), SIMD4<Float>(0.95, 0.75, 0.22, 1.0)),
                (SIMD4<Float>(0.06, 0.28, 0.14, 1.0), SIMD4<Float>(0.88, 0.14, 0.16, 1.0)),
                (SIMD4<Float>(0.84, 0.76, 0.62, 1.0), SIMD4<Float>(0.76, 0.06, 0.10, 1.0)),
                (SIMD4<Float>(0.12, 0.18, 0.42, 1.0), SIMD4<Float>(0.94, 0.74, 0.26, 1.0)),
                (SIMD4<Float>(0.78, 0.56, 0.18, 1.0), SIMD4<Float>(0.72, 0.05, 0.08, 1.0))
            ]
        case .frost:
            return [
                (SIMD4<Float>(0.16, 0.36, 0.68, 1.0), SIMD4<Float>(0.88, 0.94, 1.00, 1.0)),
                (SIMD4<Float>(0.78, 0.86, 0.94, 1.0), SIMD4<Float>(0.24, 0.58, 0.92, 1.0)),
                (SIMD4<Float>(0.10, 0.20, 0.38, 1.0), SIMD4<Float>(0.68, 0.88, 1.00, 1.0)),
                (SIMD4<Float>(0.42, 0.66, 0.86, 1.0), SIMD4<Float>(0.94, 0.97, 1.00, 1.0)),
                (SIMD4<Float>(0.28, 0.36, 0.56, 1.0), SIMD4<Float>(0.80, 0.90, 0.98, 1.0))
            ]
        case .champagne:
            return [
                (SIMD4<Float>(0.88, 0.80, 0.68, 1.0), SIMD4<Float>(0.86, 0.64, 0.28, 1.0)),
                (SIMD4<Float>(0.58, 0.40, 0.24, 1.0), SIMD4<Float>(0.96, 0.84, 0.58, 1.0)),
                (SIMD4<Float>(0.22, 0.28, 0.22, 1.0), SIMD4<Float>(0.94, 0.78, 0.46, 1.0)),
                (SIMD4<Float>(0.78, 0.64, 0.44, 1.0), SIMD4<Float>(0.98, 0.94, 0.84, 1.0)),
                (SIMD4<Float>(0.36, 0.26, 0.18, 1.0), SIMD4<Float>(0.92, 0.74, 0.42, 1.0))
            ]
        }
    }

    public var snowTint: SIMD4<Float> {
        switch self {
        case .classic: return SIMD4<Float>(0.96, 0.97, 1.00, 0.88)
        case .frost: return SIMD4<Float>(0.82, 0.94, 1.00, 0.92)
        case .champagne: return SIMD4<Float>(1.00, 0.96, 0.88, 0.85)
        }
    }

    public var greetingAccentRGBA: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        switch self {
        case .classic: return (0.98, 0.82, 0.40, 1.0)
        case .frost: return (0.56, 0.88, 1.00, 1.0)
        case .champagne: return (1.00, 0.88, 0.64, 1.0)
        }
    }
}

public enum TreeLightingMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case twinkle
    case breathe
    case cascade
    case steady

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .twinkle: return "星光闪烁"
        case .breathe: return "温柔呼吸"
        case .cascade: return "螺旋流动"
        case .steady: return "温暖常亮"
        }
    }

    public var shortLabel: String {
        switch self {
        case .twinkle: return "闪烁"
        case .breathe: return "呼吸"
        case .cascade: return "流动"
        case .steady: return "常亮"
        }
    }

    public var shaderModeIndex: UInt32 {
        switch self {
        case .steady: return 0
        case .breathe: return 1
        case .twinkle: return 2
        case .cascade: return 3
        }
    }
}
