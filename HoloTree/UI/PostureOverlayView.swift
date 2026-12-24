import SwiftUI

struct PostureOverlayView: View {
    let posture: TabletopPosture
    let hingeAngleDegrees: Float
    var isManualFoldOverride: Bool = false
    let onDismiss: () -> Void

    var body: some View {
        if !isManualFoldOverride {
            if posture == .closedCoverDisplay {
                HStack(spacing: 10) {
                    Image(systemName: iconName)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(accentColor)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(headline)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                        Text(detail)
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(2)
                    }

                    Spacer(minLength: 4)

                    Button(action: onDismiss) {
                        Text(dismissButtonTitle)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.white.opacity(0.92), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(.black.opacity(0.76))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(accentColor.opacity(0.45), lineWidth: 1)
                        )
                )
                .padding(.horizontal, 12)
                .shadow(color: .black.opacity(0.5), radius: 12, y: 4)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if posture == .reversedCameraOnFloor || posture == .flatOrUnfolded {
                VStack(spacing: 12) {
                    Image(systemName: iconName)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(accentColor)

                    Text(headline)
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)

                    Text(detail)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(.white.opacity(0.78))
                        .multilineTextAlignment(.center)

                    HStack(spacing: 12) {
                        Text(String(format: "折角 %.0f°", hingeAngleDegrees))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.68))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.white.opacity(0.08), in: Capsule())

                        Button(action: onDismiss) {
                            Text(dismissButtonTitle)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(.white.opacity(0.92), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 2)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: 340)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(.black.opacity(0.78))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(accentColor.opacity(0.42), lineWidth: 1)
                        )
                )
                .shadow(color: .black.opacity(0.55), radius: 18, y: 8)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
    }

    private var iconName: String {
        switch posture {
        case .closedCoverDisplay:
            return "rectangle.split.1x2.fill"
        case .reversedCameraOnFloor:
            return "arrow.up.and.down.circle.fill"
        case .flatOrUnfolded:
            return "laptopcomputer"
        default:
            return "checkmark.circle"
        }
    }

    private var accentColor: Color {
        switch posture {
        case .closedCoverDisplay:
            return Color(red: 0.98, green: 0.78, blue: 0.34)
        case .reversedCameraOnFloor:
            return Color(red: 1.0, green: 0.54, blue: 0.34)
        case .flatOrUnfolded:
            return Color(red: 0.36, green: 0.88, blue: 1.0)
        default:
            return .green
        }
    }

    private var headline: String {
        switch posture {
        case .closedCoverDisplay:
            return "展开 iPhone Duo 体验立体圣诞树"
        case .reversedCameraOnFloor:
            return "请翻转 iPhone Duo 放置方向"
        case .flatOrUnfolded:
            return "请折成笔记本姿态（90°–135°）"
        default:
            return ""
        }
    }

    private var detail: String {
        switch posture {
        case .closedCoverDisplay:
            return "展开内屏并折成 90°–135° 笔记本角度，即可获得裸眼 3D 全息圣诞树舞台。"
        case .reversedCameraOnFloor:
            return "请将带前置摄像头的半屏立起面向自己，另一半平放桌面，以正常追踪视线并呈现立体效果。"
        case .flatOrUnfolded:
            return "折成笔记本角度放置桌面效果最佳；在 LiveContainer 或模拟器下可点此继续，或在「设置」开启手动折叠兜底。"
        default:
            return ""
        }
    }

    private var dismissButtonTitle: String {
        switch posture {
        case .closedCoverDisplay:
            return "继续外屏预览"
        default:
            return "继续预览"
        }
    }
}
