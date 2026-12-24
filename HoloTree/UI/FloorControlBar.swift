import SwiftUI
import UIKit

struct VerticalZoomSliderPill: View {
    @ObservedObject var appState: AppState

    private let minScale: Float = 0.55
    private let maxScale: Float = 1.45
    private let trackHeight: CGFloat = 132

    var body: some View {
        let fraction = CGFloat(min(max((appState.stageScale - minScale) / (maxScale - minScale), 0), 1))

        VStack(spacing: 6) {
            Image(systemName: "plus")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(0.78))

            GeometryReader { geo in
                let trackSpan = max(geo.size.height, 1)
                let thumbY = (1.0 - fraction) * (trackSpan - 18) + 9

                ZStack(alignment: .bottom) {
                    Capsule()
                        .fill(.white.opacity(0.16))
                        .frame(width: 4)
                        .frame(maxWidth: .infinity)

                    Capsule()
                        .fill(.white.opacity(0.86))
                        .frame(width: 4, height: max(6, fraction * trackSpan))
                        .frame(maxWidth: .infinity)

                    Circle()
                        .fill(.white)
                        .frame(width: 16, height: 16)
                        .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                        .position(x: geo.size.width * 0.5, y: thumbY)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let normalized = 1.0 - min(max(value.location.y / trackSpan, 0), 1)
                            let targetScale = minScale + Float(normalized) * (maxScale - minScale)
                            appState.setStageScale(targetScale)
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        appState.setStageScale(1.0)
                    }
                }
            }
            .frame(width: 28, height: trackHeight)

            Image(systemName: "minus")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(0.86))
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 5)
        .background(
            Capsule()
                .fill(.black.opacity(0.56))
                .overlay(Capsule().fill(.white.opacity(0.08)))
                .overlay(Capsule().stroke(.white.opacity(0.28), lineWidth: 1))
        )
        .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
        .contentShape(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("圣诞树缩放")
        .accessibilityValue(String(format: "%.0f%%", appState.stageScale * 100.0))
    }
}

struct FloorControlBar: View {
    @ObservedObject var appState: AppState
    let onOpenGreetingEditor: () -> Void
    let onStartEyeExam: () -> Void
    let onOpenDiagnostics: () -> Void

    private var themeAccent: Color {
        let rgb = appState.theme.accentLinearRGB
        return Color(
            red: Double(min(max(rgb.x, 0), 1)),
            green: Double(min(max(rgb.y, 0), 1)),
            blue: Double(min(max(rgb.z, 0), 1))
        )
    }

    private var holoAccent: Color {
        let rgb = appState.theme.hologramTintRGB
        return Color(
            red: Double(min(max(rgb.x, 0), 1)),
            green: Double(min(max(rgb.y, 0), 1)),
            blue: Double(min(max(rgb.z, 0), 1))
        )
    }

    var body: some View {
        VStack(spacing: 7) {
            if let status = appState.trackingStatusMessage {
                Text(status)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(themeAccent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(dockCapsuleBackground(isActive: false, tint: themeAccent))
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    controlPill(
                        icon: appState.look == .hologram ? "sparkles" : "cube.fill",
                        title: appState.look == .hologram ? "全息" : "实体",
                        isActive: appState.look == .hologram,
                        tint: holoAccent
                    ) {
                        triggerLightHaptic()
                        appState.toggleLook()
                    }

                    Button {
                        triggerLightHaptic()
                        appState.cycleTheme()
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(themeAccent)
                                .frame(width: 7, height: 7)
                                .shadow(color: themeAccent.opacity(0.65), radius: 3)
                            Text(appState.theme.shortLabel)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.95))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .padding(.horizontal, 6)
                        .background(dockCapsuleBackground(isActive: true, tint: themeAccent))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("配色主题：\(appState.theme.displayName)")

                    controlPill(
                        icon: lightingModeIcon(appState.lightingMode),
                        title: appState.lightingMode.shortLabel,
                        isActive: appState.lightingMode != .steady,
                        tint: themeAccent
                    ) {
                        triggerLightHaptic()
                        appState.cycleLightingMode()
                    }

                    controlPill(
                        icon: "snowflake",
                        title: "飘雪",
                        isActive: appState.snowEnabled,
                        tint: Color(red: 0.56, green: 0.88, blue: 1.0)
                    ) {
                        triggerLightHaptic()
                        appState.toggleSnow()
                    }

                    greetingSplitPill
                }

                HStack(spacing: 6) {
                    controlPill(
                        icon: appState.musicEnabled ? "music.note" : "speaker.slash",
                        title: "音乐",
                        isActive: appState.musicEnabled,
                        tint: themeAccent
                    ) {
                        triggerLightHaptic()
                        appState.toggleMusic()
                    }

                    controlPill(
                        icon: "eye.slash",
                        title: "纯净",
                        isActive: false,
                        tint: .white
                    ) {
                        triggerLightHaptic()
                        appState.enterPureDisplayMode()
                    }

                    controlPill(
                        icon: "eyeglasses",
                        title: "校准",
                        isActive: false,
                        tint: Color(red: 0.42, green: 0.92, blue: 1.0),
                        accentOutline: true
                    ) {
                        triggerLightHaptic()
                        onStartEyeExam()
                    }

                    controlPill(
                        icon: "slider.horizontal.3",
                        title: "设置",
                        isActive: appState.activeRenderCalibration.manualFoldOverride,
                        tint: themeAccent
                    ) {
                        triggerLightHaptic()
                        onOpenDiagnostics()
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(.black.opacity(0.66))
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(.ultraThinMaterial.opacity(0.32))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(.white.opacity(0.18), lineWidth: 0.9)
                    )
            )
            .shadow(color: .black.opacity(0.60), radius: 14, y: 4)
            .padding(.horizontal, 10)
        }
    }

    private var greetingSplitPill: some View {
        HStack(spacing: 0) {
            Button {
                triggerLightHaptic()
                appState.toggleGreeting()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "text.badge.star")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("祝福")
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(appState.greetingEnabled ? themeAccent : .white.opacity(0.76))
                .padding(.leading, 8)
                .padding(.trailing, 5)
                .frame(height: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("祝福牌开关")

            Rectangle()
                .fill(.white.opacity(0.18))
                .frame(width: 0.8, height: 16)

            Button {
                triggerLightHaptic()
                onOpenGreetingEditor()
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.88))
                    .frame(width: 26, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("编辑祝福牌文字")
        }
        .background(dockCapsuleBackground(isActive: appState.greetingEnabled, tint: themeAccent))
        .fixedSize(horizontal: true, vertical: false)
    }

    private func controlPill(
        icon: String,
        title: String,
        isActive: Bool,
        tint: Color,
        accentOutline: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(isActive || accentOutline ? tint : .white.opacity(0.88))
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .padding(.horizontal, 6)
            .background(dockCapsuleBackground(isActive: isActive, tint: tint, accentOutline: accentOutline))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func dockCapsuleBackground(isActive: Bool, tint: Color, accentOutline: Bool = false) -> some View {
        Capsule()
            .fill(isActive ? tint.opacity(0.18) : Color.white.opacity(0.08))
            .overlay(
                Capsule()
                    .stroke(
                        isActive
                            ? tint.opacity(0.62)
                            : (accentOutline ? tint.opacity(0.45) : Color.white.opacity(0.18)),
                        lineWidth: isActive ? 1.0 : 0.8
                    )
            )
    }

    private func lightingModeIcon(_ mode: TreeLightingMode) -> String {
        switch mode {
        case .twinkle: return "sparkle"
        case .breathe: return "aqi.medium"
        case .cascade: return "wand.and.stars"
        case .steady: return "lightbulb.fill"
        }
    }

    private func triggerLightHaptic() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}
