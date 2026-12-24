import SwiftUI
import UIKit

struct EyeExamReticleOverlay: View {
    let stageGeometry: FoldedStageGeometry
    let liveDriftXMm: Float
    let liveHeadXMm: Float

    private let cyanAccent = Color(red: 0.36, green: 0.88, blue: 1.0)
    private let mintAccent = Color(red: 0.10, green: 0.90, blue: 0.62)
    private let amberAccent = Color(red: 1.0, green: 0.78, blue: 0.26)

    private var driftColor: Color {
        let absDrift = abs(liveDriftXMm)
        if absDrift < 1.5 { return mintAccent }
        if absDrift < 5.0 { return cyanAccent }
        return amberAccent
    }

    var body: some View {
        let wallWidthMm = max(Double(stageGeometry.widthMeters) * 1000.0, 40.0)
        let clampedDriftMm = Double(min(max(liveDriftXMm.isFinite ? liveDriftXMm : 0.0, -60.0), 60.0))

        ZStack(alignment: .bottomLeading) {
            Canvas { ctx, size in
                let width = size.width
                let height = size.height
                guard width > 24, height > 24 else { return }

                let centerX = width * 0.5
                let centerY = height * 0.56
                let pxPerMm = width / wallWidthMm

                var plumb = Path()
                plumb.move(to: CGPoint(x: centerX, y: 24))
                plumb.addLine(to: CGPoint(x: centerX, y: height - 8))
                ctx.stroke(
                    plumb,
                    with: .color(.black.opacity(0.45)),
                    style: StrokeStyle(lineWidth: 2.5, dash: [5, 5])
                )
                ctx.stroke(
                    plumb,
                    with: .color(cyanAccent.opacity(0.55)),
                    style: StrokeStyle(lineWidth: 1.0, dash: [5, 5])
                )

                let halfSpan = min(width * 0.34, 42.0 * pxPerMm)
                var horizon = Path()
                horizon.move(to: CGPoint(x: centerX - halfSpan, y: centerY))
                horizon.addLine(to: CGPoint(x: centerX + halfSpan, y: centerY))
                ctx.stroke(
                    horizon,
                    with: .color(.black.opacity(0.35)),
                    style: StrokeStyle(lineWidth: 2.0)
                )
                ctx.stroke(
                    horizon,
                    with: .color(cyanAccent.opacity(0.36)),
                    style: StrokeStyle(lineWidth: 0.9)
                )

                var horizMm = -40.0
                while horizMm <= 40.0 {
                    let tickX = centerX + horizMm * pxPerMm
                    if tickX >= 16 && tickX <= width - 16 {
                        let isCenter = abs(horizMm) < 0.1
                        let isMajor = Int(horizMm.rounded()) % 20 == 0
                        let tickHalf: CGFloat = isCenter ? 8.0 : (isMajor ? 5.5 : 3.2)
                        var tick = Path()
                        tick.move(to: CGPoint(x: tickX, y: centerY - tickHalf))
                        tick.addLine(to: CGPoint(x: tickX, y: centerY + tickHalf))
                        ctx.stroke(
                            tick,
                            with: .color(cyanAccent.opacity(isCenter ? 0.85 : (isMajor ? 0.52 : 0.32))),
                            lineWidth: isCenter ? 1.4 : 0.9
                        )
                    }
                    horizMm += 10.0
                }

                var vertMm = -30.0
                while vertMm <= 30.0 {
                    if abs(vertMm) > 0.1 {
                        let tickY = centerY + vertMm * pxPerMm
                        if tickY >= 28 && tickY <= height - 12 {
                            var vertTick = Path()
                            vertTick.move(to: CGPoint(x: centerX - 3.5, y: tickY))
                            vertTick.addLine(to: CGPoint(x: centerX + 3.5, y: tickY))
                            ctx.stroke(vertTick, with: .color(cyanAccent.opacity(0.34)), lineWidth: 0.9)
                        }
                    }
                    vertMm += 10.0
                }

                let markerX = min(max(centerX + clampedDriftMm * pxPerMm, 16.0), width - 16.0)
                let markerRadius: CGFloat = abs(liveDriftXMm) < 1.5 ? 6.5 : 5.5
                let markerRect = CGRect(
                    x: markerX - markerRadius,
                    y: centerY - markerRadius,
                    width: markerRadius * 2.0,
                    height: markerRadius * 2.0
                )

                if abs(markerX - centerX) > 1.5 {
                    var deltaBar = Path()
                    deltaBar.move(to: CGPoint(x: centerX, y: centerY))
                    deltaBar.addLine(to: CGPoint(x: markerX, y: centerY))
                    ctx.stroke(
                        deltaBar,
                        with: .color(driftColor.opacity(0.85)),
                        style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                    )
                }

                ctx.fill(Path(ellipseIn: markerRect), with: .color(.black.opacity(0.55)))
                ctx.stroke(Path(ellipseIn: markerRect), with: .color(driftColor), lineWidth: 1.8)
                let dotRect = CGRect(x: markerX - 1.8, y: centerY - 1.8, width: 3.6, height: 3.6)
                ctx.fill(Path(ellipseIn: dotRect), with: .color(driftColor))
            }

            HStack(spacing: 5) {
                Circle()
                    .fill(driftColor)
                    .frame(width: 6, height: 6)
                Text(
                    abs(liveDriftXMm) < 1.5
                        ? String(format: "%.1fmm 已锁定", abs(liveDriftXMm))
                        : String(format: "偏移 %+.1fmm", liveDriftXMm)
                )
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(driftColor)
                Text(String(format: "· 头部 %+.0fmm", liveHeadXMm))
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.76))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(.black.opacity(0.62))
                    .overlay(Capsule().stroke(driftColor.opacity(0.55), lineWidth: 0.9))
            )
            .padding(.leading, 12)
            .padding(.bottom, 10)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PhoropterOverlayView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var session: PhoropterSession

    @State private var copiedDiagnostic: Bool = false

    private var isShowingBefore: Bool {
        session.activeLens == .original
    }

    private let cyanAccent = Color(red: 0.36, green: 0.88, blue: 1.0)
    private let mintAccent = Color(red: 0.10, green: 0.90, blue: 0.62)
    private let amberAccent = Color(red: 1.0, green: 0.78, blue: 0.26)
    private let cobaltAccent = Color(red: 0.16, green: 0.56, blue: 1.0)

    private static let displayTabs: [EyeExamTab] = [.sway, .lab, .guided]

    private var autoFlipTaskKey: String {
        "\(session.activeTab.rawValue)-\(session.autoFlipEnabled)-\(session.stage.rawValue)-\(session.isComplete)"
    }

    var body: some View {
        VStack(spacing: 6) {
            topChromeBar
            liveTelemetryBar

            switch session.activeTab {
            case .sway:
                swayLockTabContent
                persistentActionFooter
            case .lab:
                dialLabTabContent
                persistentActionFooter
            case .guided:
                if session.isComplete {
                    completionStrip
                } else {
                    guidedExamTabContent
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.black.opacity(0.76))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(.white.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(.white.opacity(0.28), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.55), radius: 14, y: 4)
        .padding(.horizontal, 10)
        .task(id: autoFlipTaskKey) {
            guard session.activeTab == .guided && session.autoFlipEnabled && !session.isComplete else { return }
            while !Task.isCancelled && session.activeTab == .guided && session.autoFlipEnabled && !session.isComplete {
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                guard !Task.isCancelled && session.activeTab == .guided && session.autoFlipEnabled && !session.isComplete else { break }
                appState.togglePhoropterLens()
            }
        }
    }

    private var topChromeBar: some View {
        HStack(spacing: 5) {
            HStack(spacing: 2) {
                ForEach(Self.displayTabs) { tab in
                    let isSelected = (session.activeTab == tab)
                    Button {
                        triggerLightHaptic()
                        appState.setPhoropterTab(tab)
                    } label: {
                        Text(localizedTabLabel(tab))
                            .font(.system(size: 10, weight: .bold))
                            .fixedSize()
                            .foregroundStyle(isSelected ? .black : .white.opacity(0.88))
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .background(
                                Capsule()
                                    .fill(isSelected ? cyanAccent : Color.clear)
                            )
                            .frame(minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(localizedTabLabel(tab))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(2)
            .background(
                Capsule()
                    .fill(.white.opacity(0.10))
                    .overlay(Capsule().stroke(.white.opacity(0.22), lineWidth: 0.8))
            )

            Spacer(minLength: 2)

            let reticleOn = appState.activeRenderCalibration.showExamReticle
            Button {
                triggerLightHaptic()
                appState.setPhoropterShowExamReticle(!reticleOn)
            } label: {
                Image(systemName: "plus.viewfinder")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(reticleOn ? .black : .white.opacity(0.90))
                    .frame(width: 26, height: 26)
                    .background(reticleOn ? cyanAccent : .white.opacity(0.12), in: Circle())
                    .overlay(Circle().stroke(reticleOn ? Color.clear : .white.opacity(0.28), lineWidth: 1))
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("对齐标尺开关")

            Button {
                triggerLightHaptic()
                appState.undoPhoropterStep()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(session.canUndo ? .white.opacity(0.94) : .white.opacity(0.34))
                    .frame(width: 26, height: 26)
                    .background(.white.opacity(0.12), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(session.canUndo ? 0.28 : 0.12), lineWidth: 1))
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!session.canUndo)
            .accessibilityLabel("撤销上一步")

            Button {
                appState.cancelEyeExam()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 26, height: 26)
                    .background(.white.opacity(0.12), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.28), lineWidth: 1))
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭眼动校准")
        }
    }

    private var liveTelemetryBar: some View {
        let drift = session.liveDriftXMm
        let absDrift = abs(drift)
        let driftTint: Color = absDrift < 1.5 ? mintAccent : (absDrift < 5.0 ? cyanAccent : amberAccent)
        let driftLabel = absDrift < 1.5
            ? String(format: "%.1fmm 锁定", absDrift)
            : String(format: "偏移 %+.1fmm", drift)

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    headTrackIndicator(headXMm: session.liveHeadXMm)
                    Text(String(format: "%+.0fmm", session.liveHeadXMm))
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.84))
                        .fixedSize()
                }
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(.white.opacity(0.08), in: Capsule())

                HStack(spacing: 4) {
                    Circle()
                        .fill(driftTint)
                        .frame(width: 6, height: 6)
                    Text(driftLabel)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(driftTint)
                        .fixedSize()
                }
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(
                    Capsule()
                        .fill(driftTint.opacity(0.16))
                        .overlay(Capsule().stroke(driftTint.opacity(0.55), lineWidth: 0.8))
                )

                Text(String(format: "%@ · %.0fcm", appState.eyeExamBackendShortLabel, appState.eyeExamDistanceCm))
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.80))
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(.white.opacity(0.08), in: Capsule())
                    .fixedSize()

                Button {
                    triggerLightHaptic()
                    appState.recenterFromEyeExam()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "scope")
                            .font(.system(size: 9, weight: .bold))
                        Text("居中对齐")
                            .font(.system(size: 9, weight: .bold))
                            .fixedSize()
                    }
                    .foregroundStyle(.white.opacity(0.95))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(
                        Capsule()
                            .fill(.white.opacity(0.14))
                            .overlay(Capsule().stroke(.white.opacity(0.30), lineWidth: 0.8))
                    )
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: 30)
    }

    private func headTrackIndicator(headXMm: Float) -> some View {
        let clampedNorm = CGFloat(min(max(headXMm / 150.0, -1.0), 1.0))
        return ZStack {
            Capsule()
                .fill(.white.opacity(0.18))
                .frame(width: 28, height: 3)
            Rectangle()
                .fill(.white.opacity(0.45))
                .frame(width: 1, height: 7)
            Circle()
                .fill(cyanAccent)
                .frame(width: 6, height: 6)
                .offset(x: clampedNorm * 11.0)
        }
        .frame(width: 30, height: 10)
    }

    private var swayLockTabContent: some View {
        let working = session.workingSettings
        let summary = session.swaySummary
        let bannerTint: Color = {
            if summary.sampleCount < 3 || summary.headTravelMm < 15.0 { return cyanAccent }
            if summary.peakAbsDriftXMm <= 2.0 { return mintAccent }
            if summary.movesWithHead { return amberAccent }
            return cyanAccent
        }()
        let swayPrompt: String = {
            if isShowingBefore {
                return "正在预览校准前（原样）"
            }
            if !session.isRecordingSway && summary.sampleCount == 0 {
                return "点击「记录晃动」，然后左右轻晃头部约 10 厘米"
            }
            return summary.diagnosisLabel
        }()

        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isShowingBefore ? amberAccent : (session.isRecordingSway ? Color.red : bannerTint))
                    .frame(width: 7, height: 7)

                Text(swayPrompt)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(isShowingBefore ? amberAccent : bannerTint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)

                Spacer(minLength: 4)

                if summary.sampleCount >= 2 {
                    Text(String(format: "移动 %.0fmm · 峰值 %.1fmm", summary.headTravelMm, summary.peakAbsDriftXMm))
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.84))
                        .fixedSize()
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill((isShowingBefore ? amberAccent : bannerTint).opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke((isShowingBefore ? amberAccent : bannerTint).opacity(0.42), lineWidth: 0.9)
                    )
            )

            compactSliderControl(
                title: "居中锁定",
                valueText: String(format: "%.0f%%", working.centerLockStrength * 100.0),
                value: Binding(
                    get: { Double(working.centerLockStrength) },
                    set: { appState.setPhoropterCenterLockStrength(Float($0)) }
                ),
                range: 0.0...1.0,
                step: 0.05,
                tint: mintAccent
            )

            HStack(spacing: 6) {
                compactSliderControl(
                    title: "纵深 Z",
                    valueText: String(format: "%+.0fmm", working.stageDepthOffsetMeters * 1000.0),
                    value: Binding(
                        get: { Double(working.stageDepthOffsetMeters * 1000.0) },
                        set: { appState.setPhoropterStageDepthOffsetMeters(Float($0 / 1000.0)) }
                    ),
                    range: -65.0...35.0,
                    step: 2.0,
                    tint: cyanAccent
                )

                Button {
                    triggerMediumHaptic()
                    appState.autoPinZeroParallaxDepth()
                } label: {
                    Text("自动贴合")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(cyanAccent, in: Capsule())
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    Button {
                        triggerLightHaptic()
                        appState.setPhoropterFlipHorizontal(!working.flipHorizontalTracking)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.system(size: 9, weight: .bold))
                            Text(working.flipHorizontalTracking ? "左右翻转: 开" : "左右翻转: 关")
                                .font(.system(size: 10, weight: .bold))
                                .fixedSize()
                        }
                        .foregroundStyle(working.flipHorizontalTracking ? .black : .white.opacity(0.92))
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(
                            Capsule()
                                .fill(working.flipHorizontalTracking ? amberAccent : .white.opacity(0.14))
                                .overlay(Capsule().stroke(.white.opacity(working.flipHorizontalTracking ? 0 : 0.28), lineWidth: 0.9))
                        )
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        triggerMediumHaptic()
                        appState.toggleSwayRecording()
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(session.isRecordingSway ? Color.white : Color.red)
                                .frame(width: 6, height: 6)
                            Text(session.isRecordingSway ? "停止记录" : "记录晃动")
                                .font(.system(size: 10, weight: .bold))
                                .fixedSize()
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(
                            Capsule()
                                .fill(session.isRecordingSway ? Color.red.opacity(0.85) : .white.opacity(0.14))
                                .overlay(Capsule().stroke(session.isRecordingSway ? Color.red : .white.opacity(0.28), lineWidth: 0.9))
                        )
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    ForEach(CalibrationPreset.allCases) { preset in
                        Button {
                            triggerMediumHaptic()
                            appState.applyPhoropterPreset(preset)
                        } label: {
                            Text(presetShortLabel(preset))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.94))
                                .padding(.horizontal, 8)
                                .frame(height: 26)
                                .background(
                                    Capsule()
                                        .fill(cobaltAccent.opacity(preset == .centerLocked ? 0.34 : 0.16))
                                        .overlay(
                                            Capsule().stroke(
                                                preset == .centerLocked ? cyanAccent.opacity(0.70) : .white.opacity(0.26),
                                                lineWidth: 0.9
                                            )
                                        )
                                )
                                .frame(minHeight: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: 32)
        }
    }

    private var dialLabTabContent: some View {
        let working = session.workingSettings
        let horizontalOffsetMm = (working.autoCenterSeated ? working.seatedTrimXMeters : working.cameraOffsetMeters.x) * 1000.0
        let horizontalRange: ClosedRange<Double> = working.autoCenterSeated ? (-80.0...80.0) : (-140.0...160.0)

        return ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 6) {
                dialRow(
                    title: "居中锁定",
                    valueText: String(format: "%.0f%%", working.centerLockStrength * 100.0),
                    value: Double(working.centerLockStrength),
                    range: 0.0...1.0,
                    step: 0.05,
                    tint: mintAccent
                ) { appState.setPhoropterCenterLockStrength(Float($0)) }

                dialRow(
                    title: "舞台纵深 Z",
                    valueText: String(format: "%+.0f mm", working.stageDepthOffsetMeters * 1000.0),
                    value: Double(working.stageDepthOffsetMeters * 1000.0),
                    range: -65.0...35.0,
                    step: 2.0,
                    tint: cyanAccent
                ) { appState.setPhoropterStageDepthOffsetMeters(Float($0 / 1000.0)) }

                VStack(spacing: 2) {
                    HStack(spacing: 6) {
                        Text(session.linkParallaxXY ? "视差增益 X/Y" : "水平视差 X")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.88))

                        Button {
                            triggerLightHaptic()
                            appState.setPhoropterLinkParallaxXY(!session.linkParallaxXY)
                        } label: {
                            HStack(spacing: 2) {
                                Image(systemName: session.linkParallaxXY ? "link" : "link.badge.plus")
                                    .font(.system(size: 9, weight: .bold))
                                Text(session.linkParallaxXY ? "联动" : "独立")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .foregroundStyle(session.linkParallaxXY ? cyanAccent : amberAccent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.white.opacity(0.10), in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Spacer()
                        Text(String(format: "%.2f×", working.parallaxGain))
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(cyanAccent)
                    }

                    stepperSliderStrip(
                        label: session.linkParallaxXY ? "视差增益 X/Y" : "水平视差 X",
                        valueText: String(format: "%.2f×", working.parallaxGain),
                        value: Double(working.parallaxGain),
                        range: 0.0...2.0,
                        step: 0.05,
                        tint: cyanAccent
                    ) { appState.setPhoropterParallaxGainX(Float($0)) }
                }

                if !session.linkParallaxXY {
                    dialRow(
                        title: "垂直视差 Y",
                        valueText: String(format: "%.2f×", working.verticalParallaxGain),
                        value: Double(working.verticalParallaxGain),
                        range: 0.0...2.0,
                        step: 0.05,
                        tint: cyanAccent
                    ) { appState.setPhoropterParallaxGainY(Float($0)) }
                }

                dialRow(
                    title: "距离缩放",
                    valueText: String(format: "%.2f×", working.radialDepthScale),
                    value: Double(working.radialDepthScale),
                    range: 0.60...1.60,
                    step: 0.05,
                    tint: cyanAccent
                ) { appState.setPhoropterRadialDepthScale(Float($0)) }

                dialRow(
                    title: "镜头俯仰 Pitch",
                    valueText: String(format: "%+.1f°", working.cameraPitchOffsetDegrees),
                    value: Double(working.cameraPitchOffsetDegrees),
                    range: -10.0...48.0,
                    step: 1.0,
                    tint: cyanAccent
                ) { appState.setPhoropterCameraPitchDegrees(Float($0)) }

                dialRow(
                    title: "镜头偏航 Yaw",
                    valueText: String(format: "%+.1f°", working.cameraYawOffsetDegrees),
                    value: Double(working.cameraYawOffsetDegrees),
                    range: -20.0...20.0,
                    step: 1.0,
                    tint: cyanAccent
                ) { appState.setPhoropterCameraYawDegrees(Float($0)) }

                dialRow(
                    title: working.autoCenterSeated ? "坐姿水平微调 X" : "镜头水平偏移 X",
                    valueText: String(format: "%+.0f mm", horizontalOffsetMm),
                    value: Double(horizontalOffsetMm),
                    range: horizontalRange,
                    step: 2.0,
                    tint: cyanAccent
                ) { appState.setPhoropterHorizontalOffsetMeters(Float($0 / 1000.0)) }

                dialRow(
                    title: "折角补偿",
                    valueText: String(format: "%+.1f°", working.hingeAngleOffsetDegrees),
                    value: Double(working.hingeAngleOffsetDegrees),
                    range: -15.0...20.0,
                    step: 0.5,
                    tint: cyanAccent
                ) { appState.setPhoropterHingeOffsetDegrees(Float($0)) }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        labToggleChip("水平翻转", isOn: working.flipHorizontalTracking) {
                            appState.setPhoropterFlipHorizontal(!working.flipHorizontalTracking)
                        }
                        labToggleChip("自动居中", isOn: working.autoCenterSeated) {
                            appState.setPhoropterAutoCenterSeated(!working.autoCenterSeated)
                        }

                        HStack(spacing: 2) {
                            backdropChip(.deepRoom, "深邃空间", active: working.backWallMode == .deepRoom)
                            backdropChip(.coplanar, "平贴镜面", active: working.backWallMode == .coplanar)
                            backdropChip(.vertical90, "垂直90°", active: working.backWallMode == .vertical90)
                        }
                        .padding(2)
                        .background(.white.opacity(0.08), in: Capsule())
                    }
                }
                .frame(height: 32)
            }
            .padding(.trailing, 4)
        }
        .frame(maxHeight: 136)
    }

    private var guidedExamTabContent: some View {
        VStack(spacing: 6) {
            HStack(spacing: 5) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(PhoropterStage.activeStages) { stageItem in
                            let isCurrent = (session.stage == stageItem)
                            let isPast = (stageItem.rawValue < session.stage.rawValue)
                            Button {
                                triggerLightHaptic()
                                appState.jumpToPhoropterStage(stageItem)
                            } label: {
                                Text("\(stageItem.rawValue + 1).\(stageShortTitle(stageItem))")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(isCurrent ? .black : (isPast ? cyanAccent : .white.opacity(0.82)))
                                    .padding(.horizontal, 7)
                                    .frame(height: 24)
                                    .background(
                                        Capsule()
                                            .fill(isCurrent ? cyanAccent : .white.opacity(isPast ? 0.14 : 0.08))
                                            .overlay(
                                                Capsule().stroke(
                                                    isCurrent ? Color.clear : .white.opacity(isPast ? 0.35 : 0.18),
                                                    lineWidth: 0.8
                                                )
                                            )
                                    )
                                    .frame(minHeight: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 30)

                Button {
                    session.autoFlipEnabled.toggle()
                    triggerLightHaptic()
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "repeat")
                            .font(.system(size: 9, weight: .bold))
                        Text("自动")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(session.autoFlipEnabled ? .black : .white.opacity(0.92))
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(
                        Capsule()
                            .fill(session.autoFlipEnabled ? cyanAccent : .white.opacity(0.14))
                            .overlay(Capsule().stroke(session.autoFlipEnabled ? Color.clear : .white.opacity(0.28), lineWidth: 0.9))
                    )
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    triggerLightHaptic()
                    appState.skipPhoropterStage()
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 24, height: 24)
                        .background(.white.opacity(0.12), in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.28), lineWidth: 0.9))
                        .frame(minWidth: 32, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("跳过当前步骤")
            }

            HStack(spacing: 6) {
                Text(localizedStageTitle(session.stage))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(cyanAccent)
                    .fixedSize()

                Text(localizedInstructionText(session.stage))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)

                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                lensButton(
                    number: "1",
                    label: session.lens1Label,
                    isActive: session.activeLens == .lens1,
                    accent: cobaltAccent
                ) {
                    triggerLightHaptic()
                    appState.selectPhoropterLens(.lens1)
                }

                lensButton(
                    number: "2",
                    label: session.lens2Label,
                    isActive: session.activeLens == .lens2,
                    accent: mintAccent
                ) {
                    triggerLightHaptic()
                    appState.selectPhoropterLens(.lens2)
                }
            }

            HStack(spacing: 6) {
                choiceButton(title: "1 更好", tint: Color(red: 0.22, green: 0.62, blue: 1.0)) {
                    triggerMediumHaptic()
                    appState.choosePhoropterOption(.prefer1)
                }

                choiceButton(title: "一样（锁定）", tint: .white.opacity(0.78)) {
                    triggerMediumHaptic()
                    appState.choosePhoropterOption(.same)
                }

                choiceButton(title: "2 更好", tint: Color(red: 0.08, green: 0.86, blue: 0.58)) {
                    triggerMediumHaptic()
                    appState.choosePhoropterOption(.prefer2)
                }
            }
        }
    }

    private var completionStrip: some View {
        let working = session.workingSettings
        return VStack(spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(mintAccent)

                Text(isShowingBefore ? "正在预览校准前（原样）" : "眼动校准完成 · 参数已就绪")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isShowingBefore ? amberAccent : .white)
                    .lineLimit(1)

                Spacer(minLength: 4)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    prescriptionChip("翻转X", working.flipHorizontalTracking ? "开" : "关")
                    prescriptionChip("锁定", String(format: "%.0f%%", working.centerLockStrength * 100.0))
                    prescriptionChip("纵深Z", String(format: "%+.0fmm", working.stageDepthOffsetMeters * 1000.0))
                    prescriptionChip("俯仰", String(format: "%+.1f°", working.cameraPitchOffsetDegrees))
                    if working.autoCenterSeated {
                        prescriptionChip("微调X", String(format: "%+.0fmm", working.seatedTrimXMeters * 1000.0))
                    } else {
                        prescriptionChip("偏移X", String(format: "%+.0fmm", working.cameraOffsetMeters.x * 1000.0))
                    }
                    prescriptionChip("视差X", String(format: "%.2f×", working.parallaxGain))
                    prescriptionChip("视差Y", String(format: "%.2f×", working.verticalParallaxGain))
                    prescriptionChip("折角", String(format: "%+.1f°", working.hingeAngleOffsetDegrees))
                    prescriptionChip("模式", working.autoCenterSeated ? "自动居中" : "物理空间")
                    prescriptionChip("背景", backWallShortLabel(working.backWallMode))
                }
            }

            persistentActionFooter
        }
    }

    private var persistentActionFooter: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "eye.trianglebadge.exclamationmark")
                    .font(.system(size: 10, weight: .semibold))
                Text(isShowingBefore ? "原样中" : "按住对比原样")
                    .font(.system(size: 10, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(isShowingBefore ? .black : .white.opacity(0.92))
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isShowingBefore ? amberAccent : .white.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(.white.opacity(0.30), lineWidth: 1)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if session.activeLens != .original {
                            triggerLightHaptic()
                            appState.selectPhoropterLens(.original)
                        }
                    }
                    .onEnded { _ in
                        if session.activeLens == .original {
                            triggerLightHaptic()
                            appState.selectPhoropterLens(.lens1)
                        }
                    }
            )

            Button {
                let report = appState.currentFullEyeExamReport()
                UIPasteboard.general.string = report
                triggerLightHaptic()
                copiedDiagnostic = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_800_000_000)
                    copiedDiagnostic = false
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: copiedDiagnostic ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .semibold))
                    Text(copiedDiagnostic ? "已复制" : "复制诊断")
                        .font(.system(size: 10, weight: .bold))
                        .lineLimit(1)
                }
                .foregroundStyle(copiedDiagnostic ? mintAccent : .white.opacity(0.92))
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.white.opacity(0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(.white.opacity(0.30), lineWidth: 1)
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

            Button {
                triggerMediumHaptic()
                appState.applyPhoropterAndDismiss()
            } label: {
                Text("保存并完成")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(mintAccent)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private func compactSliderControl(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        tint: Color
    ) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))
                .frame(width: 54, alignment: .leading)

            Slider(
                value: value,
                in: range,
                step: step,
                onEditingChanged: { editing in
                    if editing {
                        appState.beginPhoropterSliderEdit()
                    } else {
                        appState.endPhoropterSliderEdit()
                    }
                }
            )
            .tint(tint)
            .controlSize(.mini)

            Text(valueText)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(tint)
                .frame(width: 48, alignment: .trailing)
        }
        .frame(height: 26)
    }

    private func dialRow(
        title: String,
        valueText: String,
        value: Double,
        range: ClosedRange<Double>,
        step: Double,
        tint: Color,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                Spacer()
                Text(valueText)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(tint)
            }

            stepperSliderStrip(
                label: title,
                valueText: valueText,
                value: value,
                range: range,
                step: step,
                tint: tint,
                onChange: onChange
            )
        }
    }

    private func stepperSliderStrip(
        label: String,
        valueText: String,
        value: Double,
        range: ClosedRange<Double>,
        step: Double,
        tint: Color,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return HStack(spacing: 6) {
            Button {
                triggerLightHaptic()
                onChange(max(range.lowerBound, clamped - step))
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 24, height: 24)
                    .background(.white.opacity(0.12), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.24), lineWidth: 0.8))
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Slider(
                value: Binding(
                    get: { clamped },
                    set: { onChange($0) }
                ),
                in: range,
                step: step,
                onEditingChanged: { editing in
                    if editing {
                        appState.beginPhoropterSliderEdit()
                    } else {
                        appState.endPhoropterSliderEdit()
                    }
                }
            )
            .tint(tint)
            .controlSize(.mini)
            .accessibilityLabel(label)
            .accessibilityValue(valueText)

            Button {
                triggerLightHaptic()
                onChange(min(range.upperBound, clamped + step))
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 24, height: 24)
                    .background(.white.opacity(0.12), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.24), lineWidth: 0.8))
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(height: 28)
    }

    private func labToggleChip(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button {
            triggerLightHaptic()
            action()
        } label: {
            Text("\(title): \(isOn ? "开" : "关")")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(isOn ? .black : .white.opacity(0.90))
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(
                    Capsule()
                        .fill(isOn ? cyanAccent : .white.opacity(0.12))
                        .overlay(Capsule().stroke(isOn ? Color.clear : .white.opacity(0.26), lineWidth: 0.8))
                )
                .frame(minHeight: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func backdropChip(_ mode: BackWallMode, _ title: String, active: Bool) -> some View {
        Button {
            triggerLightHaptic()
            appState.setPhoropterBackWallMode(mode)
        } label: {
            Text(title)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(active ? .black : .white.opacity(0.86))
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(Capsule().fill(active ? cyanAccent : Color.clear))
                .frame(minHeight: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func lensButton(
        number: String,
        label: String,
        isActive: Bool,
        accent: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(number)
                    .font(.system(size: 11, weight: .black, design: .monospaced))
                    .foregroundStyle(isActive ? .black : .white)
                    .frame(width: 19, height: 19)
                    .background(isActive ? .white : accent.opacity(0.42), in: Circle())

                Text(label)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isActive ? .white : .white.opacity(0.90))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isActive ? accent.opacity(0.45) : .white.opacity(0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(isActive ? accent : .white.opacity(0.30), lineWidth: isActive ? 1.8 : 1.0)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func choiceButton(title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white.opacity(0.96))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(tint.opacity(0.22))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(tint.opacity(0.56), lineWidth: 1)
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func prescriptionChip(_ key: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
            Text(value)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.cyan)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(.white.opacity(0.10), in: Capsule())
    }

    private func localizedTabLabel(_ tab: EyeExamTab) -> String {
        switch tab {
        case .sway: return "晃动锁定"
        case .lab: return "微调实验"
        case .guided: return "A/B 验光"
        }
    }

    private func presetShortLabel(_ preset: CalibrationPreset) -> String {
        switch preset {
        case .centerLocked: return "居中锁定"
        case .glassPlane: return "贴合镜面"
        case .physicalRoom: return "物理空间"
        case .resetDefaults: return "恢复默认"
        }
    }

    private func stageShortTitle(_ stage: PhoropterStage) -> String {
        switch stage {
        case .flipX: return "左右"
        case .centerLock: return "锁定"
        case .stageDepthZ: return "纵深"
        case .seatedMode: return "模式"
        case .cameraPitch: return "仰角"
        case .cameraOffsetX: return "居中"
        case .parallaxGain: return "立体"
        case .hingeOffset: return "折角"
        case .backdropMode: return "空间"
        case .complete: return "完成"
        }
    }

    private func localizedStageTitle(_ stage: PhoropterStage) -> String {
        switch stage {
        case .flipX: return "左右方向"
        case .centerLock: return "居中锁定"
        case .stageDepthZ: return "纵深平面"
        case .seatedMode: return "追踪模式"
        case .cameraPitch: return "垂直视角"
        case .cameraOffsetX: return "水平对齐"
        case .parallaxGain: return "立体深度"
        case .hingeOffset: return "折痕对齐"
        case .backdropMode: return "舞台纵深"
        case .complete: return "校准完成"
        }
    }

    private func localizedInstructionText(_ stage: PhoropterStage) -> String {
        switch stage {
        case .flipX: return "左右轻晃头部，哪一组圣诞树移动更自然？"
        case .centerLock: return "左右晃动时，哪一组树身更稳地锁在中央？"
        case .stageDepthZ: return "晃动视角，哪一组纵深最贴合屏面不飘移？"
        case .seatedMode: return "保持自然坐姿，偏好物理空间还是自动居中？"
        case .cameraPitch: return "哪一组视角让圣诞树在立屏上的高度更舒适？"
        case .cameraOffsetX: return "正坐注视，哪一组让圣诞树笔直居中不偏斜？"
        case .parallaxGain: return "轻轻左右偏头，哪一组裸眼立体感更扎实？"
        case .hingeOffset: return "观察折痕衔接处，哪一组树底与倒影更顺畅？"
        case .backdropMode: return "透过立屏看深处，偏好深邃空间还是平贴镜面？"
        case .complete: return "按住对比原样后点击保存即可应用。"
        }
    }

    private func backWallShortLabel(_ mode: BackWallMode) -> String {
        switch mode {
        case .deepRoom: return "深邃"
        case .coplanar: return "贴屏"
        case .vertical90: return "90°"
        }
    }

    private func triggerLightHaptic() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func triggerMediumHaptic() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
}
