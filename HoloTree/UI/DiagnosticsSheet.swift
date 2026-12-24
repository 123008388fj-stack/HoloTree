import SwiftUI
import UIKit
import simd

struct DiagnosticsSheet: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var copiedFeedback: Bool = false
    @State private var copiedPrescriptionFeedback: Bool = false

    private var settings: Binding<CalibrationSettings> {
        Binding(
            get: { appState.calibrationStore.settings },
            set: { appState.calibrationStore.settings = $0 }
        )
    }

    private var accentGold: Color {
        Color(red: 0.98, green: 0.78, blue: 0.34)
    }

    var body: some View {
        NavigationStack {
            Form {
                manualFoldOverrideSection
                eyeExamBannerSection
                telemetrySection
                faceTrackingDebugSection
                eyeAndTrackingSection
                physicalCalibrationSection
                manualFilmingSection
                actionsSection
            }
            .scrollContentBackground(.hidden)
            .background(Color(red: 0.04, green: 0.05, blue: 0.08))
            .navigationTitle("诊断与折叠校准")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationBackground(.ultraThinMaterial)
    }

    private var manualFoldOverrideSection: some View {
        let isOverrideOn = appState.calibrationStore.settings.manualFoldOverride
        return Section {
            Toggle("手动指定折叠角与折痕", isOn: settings.manualFoldOverride)
                .tint(accentGold)
                .font(.system(size: 14, weight: .semibold))

            VStack(alignment: .leading, spacing: 6) {
                sliderRow(
                    title: "手动折叠角",
                    valueText: String(format: "%.1f°", appState.calibrationStore.settings.manualHingeAngleDegrees),
                    value: settings.manualHingeAngleDegrees,
                    range: 85.0...165.0,
                    step: 0.5
                )
                HStack(spacing: 8) {
                    ForEach([90.0, 115.0, 119.0, 135.0], id: \.self) { preset in
                        Button(String(format: "%.0f°", preset)) {
                            appState.calibrationStore.settings.manualHingeAngleDegrees = preset
                        }
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .buttonStyle(.bordered)
                    }
                }
            }
            .disabled(!isOverrideOn)
            .opacity(isOverrideOn ? 1.0 : 0.45)

            VStack(alignment: .leading, spacing: 6) {
                sliderRow(
                    title: "手动折痕分割比例",
                    valueText: String(format: "%.1f%%", appState.calibrationStore.settings.manualSplitFraction * 100.0),
                    value: settings.manualSplitFraction,
                    range: 0.35...0.65,
                    step: 0.005
                )
                HStack(spacing: 8) {
                    ForEach([0.45, 0.50, 0.55], id: \.self) { preset in
                        Button(String(format: "%.0f%%", preset * 100.0)) {
                            appState.calibrationStore.settings.manualSplitFraction = preset
                        }
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .buttonStyle(.bordered)
                    }
                }
            }
            .disabled(!isOverrideOn)
            .opacity(isOverrideOn ? 1.0 : 0.45)
        } header: {
            Label("LiveContainer / 手动折叠兜底", systemImage: "laptopcomputer.and.iphone")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(accentGold)
        } footer: {
            Text("若宿主环境（如 LiveContainer 或非折叠设备）未透传折叠角与折痕区域，开启后将忽略系统折角回调，锁定指定折叠角与折痕线并隐藏姿态提醒。")
        }
        .listRowBackground(
            isOverrideOn
                ? Color(red: 0.22, green: 0.16, blue: 0.06).opacity(0.65)
                : Color.white.opacity(0.05)
        )
    }

    private var eyeExamBannerSection: some View {
        Section {
            Button {
                dismiss()
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    appState.startEyeExam(initialTab: .guided)
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "eyeglasses")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 38, height: 38)
                        .background(Color(red: 0.28, green: 0.90, blue: 1.0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("启动 A/B Exam 眼动验光校准")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                        Text("通过 1/2 镜片对比与晃动检测，微调居中锁定、视差与纵深")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.85))
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(red: 0.28, green: 0.90, blue: 1.0))
                }
                .padding(.vertical, 4)
            }
            .listRowBackground(Color(red: 0.08, green: 0.20, blue: 0.36).opacity(0.84))
        }
    }

    private var telemetrySection: some View {
        Section("实时追踪遥测") {
            let telemetry = appState.telemetry
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                metricTile("Camera FPS", String(format: "%.1f", telemetry.cameraFPS))
                metricTile("Display FPS", String(format: "%.1f", telemetry.displayFPS))
                metricTile("Pose Age", String(format: "%.1f ms", telemetry.poseAgeMs))
                metricTile("Glass Lat.", String(format: "%.1f ms", telemetry.glassLatencyMs))
                metricTile("p95 Age", String(format: "%.1f ms", telemetry.p95PoseAgeMs))
                metricTile("当前折角", String(format: "%.1f°", appState.effectiveHingeAngleDegrees))
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))

            HStack {
                Text("Metal 渲染器")
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(appState.renderer != nil ? Color.green : Color.red)
                        .frame(width: 8, height: 8)
                    Text(appState.renderer != nil ? "就绪 (Metal)" : "初始化失败")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(appState.renderer != nil ? .green : .red)
                }
            }

            if let rendererError = appState.rendererStartupError {
                Text(rendererError)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.red.opacity(0.92))
            }

            HStack {
                Text("人脸追踪状态")
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(telemetry.isFaceTracked ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(telemetry.isFaceTracked ? "已锁定 (\(telemetry.activeProviderName))" : "未锁定 (\(telemetry.activeProviderName))")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(telemetry.isFaceTracked ? .green : .secondary)
                }
            }

            HStack {
                Text("视点坐标 (mm)")
                Spacer()
                Text(String(format: "X %.0f  Y %.0f  Z %.0f", telemetry.activeEyeStageMm.x, telemetry.activeEyeStageMm.y, telemetry.activeEyeStageMm.z))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(.cyan)
            }

            HStack {
                Text("折叠姿态")
                Spacer()
                Text(postureLabel(appState.stageGeometry.posture, isManual: appState.stageGeometry.manualFoldOverride))
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(appState.stageGeometry.posture == .valid ? .green : .orange)
            }

            HStack {
                Text("折痕切分 / 弯折带")
                Spacer()
                Text(String(
                    format: "%.1f%% · %.1f mm · %d jumps",
                    appState.stageGeometry.splitFraction * 100.0,
                    appState.stageGeometry.curvedBandWidthMeters * 1000.0,
                    telemetry.droppedJumpCount
                ))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
            }
        }
    }

    private var faceTrackingDebugSection: some View {
        Section("眼动追踪管线") {
            let telemetry = appState.telemetry

            debugRow("追踪后端", telemetry.trackingBackend, valueColor: .cyan)
            debugRow("摄像头设备", telemetry.captureDeviceLabel)
            debugRow("相机权限", telemetry.cameraAuthStatus)
            debugRow("ARKit 支持", telemetry.arKitSupported ? "支持" : "不支持", valueColor: telemetry.arKitSupported ? .green : .orange)
            debugRow("采集会话", telemetry.isSessionRunning ? "运行中" : "已停止", valueColor: telemetry.isSessionRunning ? .green : .secondary)
            debugRow("帧数 / 人脸数", "\(telemetry.rawFrameCount) / \(telemetry.rawFaceCount)")
            debugRow("质量评估", telemetry.trackingQuality)

            if !telemetry.visionOrientationLabel.isEmpty {
                debugRow("Vision 朝向", telemetry.visionOrientationLabel, valueColor: .cyan)
            }

            debugRow("时钟差", String(format: "%.1f ms", telemetry.rawClockDeltaMs))
            debugRow(
                "相机坐标 (mm)",
                String(format: "X %.0f  Y %.0f  Z %.0f", telemetry.rawCameraEyeMm.x, telemetry.rawCameraEyeMm.y, telemetry.rawCameraEyeMm.z),
                valueColor: .cyan
            )

            if !telemetry.lastError.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("最近错误")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.orange)
                    Text(telemetry.lastError)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.red.opacity(0.95))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var eyeAndTrackingSection: some View {
        Section("追踪、刷新率与视差") {
            Picker("追踪来源", selection: Binding(
                get: { appState.trackingMode },
                set: { appState.setTrackingMode($0) }
            )) {
                Text("相机追踪").tag(TrackingMode.live)
                Text("手动视角").tag(TrackingMode.manual)
            }
            .pickerStyle(.segmented)

            Picker("双眼选择", selection: settings.eyeSelection) {
                Text("左眼").tag(EyeSelection.left)
                Text("右眼").tag(EyeSelection.right)
                Text("双眼中心").tag(EyeSelection.both)
            }
            .pickerStyle(.segmented)

            Picker("刷新率上限", selection: settings.preferredMaxFPS) {
                Text("60 Hz").tag(60)
                Text("120 Hz").tag(120)
            }
            .pickerStyle(.segmented)

            Toggle("水平翻转追踪 (X)", isOn: settings.flipHorizontalTracking)
            Toggle("坐姿自动居中", isOn: settings.autoCenterSeated)

            if appState.calibrationStore.settings.autoCenterSeated {
                sliderRow(
                    title: "坐姿水平微调",
                    valueText: String(format: "%+.1f mm", appState.calibrationStore.settings.seatedTrimXMeters * 1000.0),
                    value: Binding(
                        get: { Double(appState.calibrationStore.settings.seatedTrimXMeters * 1000.0) },
                        set: { appState.calibrationStore.settings.seatedTrimXMeters = Float($0 / 1000.0) }
                    ),
                    range: -80...80,
                    step: 1.0
                )
            }

            Button {
                appState.recenterNow()
            } label: {
                Label("以当前位置立即居中", systemImage: "scope")
                    .fontWeight(.semibold)
                    .foregroundStyle(.cyan)
            }

            sliderRow(
                title: "居中锁定强度",
                valueText: String(format: "%.0f%%", appState.calibrationStore.settings.centerLockStrength * 100.0),
                value: floatBinding(settings.centerLockStrength),
                range: 0.0...1.0,
                step: 0.05
            )

            sliderRow(
                title: "舞台纵深偏移 (Z)",
                valueText: String(format: "%+.0f mm", appState.calibrationStore.settings.stageDepthOffsetMeters * 1000.0),
                value: Binding(
                    get: { Double(appState.calibrationStore.settings.stageDepthOffsetMeters * 1000.0) },
                    set: { appState.calibrationStore.settings.stageDepthOffsetMeters = Float($0 / 1000.0) }
                ),
                range: -65...35,
                step: 1.0
            )

            sliderRow(
                title: "水平视差增益 (X)",
                valueText: String(format: "%.2f×", appState.calibrationStore.settings.parallaxGain),
                value: floatBinding(settings.parallaxGain),
                range: 0.50...2.00,
                step: 0.02
            )

            sliderRow(
                title: "垂直视差增益 (Y)",
                valueText: String(format: "%.2f×", appState.calibrationStore.settings.verticalParallaxGain),
                value: floatBinding(settings.verticalParallaxGain),
                range: 0.50...2.00,
                step: 0.02
            )

            Toggle("圣诞树自动缓慢旋转", isOn: $appState.autoSpinEnabled)
            Toggle("自动隐藏右侧缩放条 (6s)", isOn: settings.autoHideControls)
            Toggle("显示帧预测提前量", isOn: settings.predictionEnabled)

            sliderRow(
                title: "最大预测提前量",
                valueText: String(format: "%.0f ms", appState.calibrationStore.settings.maxPredictionLeadSeconds * 1000.0),
                value: Binding(
                    get: { Double(appState.calibrationStore.settings.maxPredictionLeadSeconds * 1000.0) },
                    set: { appState.calibrationStore.settings.maxPredictionLeadSeconds = Float($0 / 1000.0) }
                ),
                range: 0...60,
                step: 1
            )

            sliderRow(
                title: "最大预测位移",
                valueText: String(format: "%.0f mm", appState.calibrationStore.settings.maxPredictionOffsetMeters * 1000.0),
                value: Binding(
                    get: { Double(appState.calibrationStore.settings.maxPredictionOffsetMeters * 1000.0) },
                    set: { appState.calibrationStore.settings.maxPredictionOffsetMeters = Float($0 / 1000.0) }
                ),
                range: 0...25,
                step: 1
            )

            sliderRow(
                title: "One Euro XY 截止频率",
                valueText: String(format: "%.2f Hz", appState.calibrationStore.settings.minCutoffXY),
                value: floatBinding(settings.minCutoffXY),
                range: 0.2...4.0,
                step: 0.05
            )

            sliderRow(
                title: "One Euro XY Beta",
                valueText: String(format: "%.3f", appState.calibrationStore.settings.betaXYPerMm),
                value: floatBinding(settings.betaXYPerMm),
                range: 0.0...0.08,
                step: 0.002
            )

            sliderRow(
                title: "One Euro Z 截止频率",
                valueText: String(format: "%.2f Hz", appState.calibrationStore.settings.minCutoffZ),
                value: floatBinding(settings.minCutoffZ),
                range: 0.2...3.0,
                step: 0.05
            )

            sliderRow(
                title: "One Euro Z Beta",
                valueText: String(format: "%.3f", appState.calibrationStore.settings.betaZPerMm),
                value: floatBinding(settings.betaZPerMm),
                range: 0.0...0.05,
                step: 0.002
            )
        }
    }

    private var physicalCalibrationSection: some View {
        Section("物理与镜头参数") {
            sliderRow(
                title: "屏幕物理缩放",
                valueText: String(format: "%.3f×", appState.calibrationStore.settings.panelScale),
                value: floatBinding(settings.panelScale),
                range: 0.90...1.10,
                step: 0.002
            )

            sliderRow(
                title: "折叠角微调偏移",
                valueText: String(format: "%+.2f°", appState.calibrationStore.settings.hingeAngleOffsetDegrees),
                value: floatBinding(settings.hingeAngleOffsetDegrees),
                range: -15...20,
                step: 0.25
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("原始系统折角（模拟器调试）")
                        .font(.system(size: 13))
                    Spacer()
                    Text(String(format: "%.0f°", appState.rawHingeAngleDegrees))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.cyan)
                }
                Slider(
                    value: Binding(
                        get: { Double(appState.rawHingeAngleDegrees) },
                        set: { appState.setRawHingeAngleDegrees(Float($0)) }
                    ),
                    in: 0...180,
                    step: 1
                )
                HStack(spacing: 8) {
                    ForEach([90, 119, 135, 180], id: \.self) { preset in
                        Button("\(preset)°") {
                            appState.setRawHingeAngleDegrees(Float(preset))
                        }
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .buttonStyle(.bordered)
                    }
                }
            }
            .disabled(appState.calibrationStore.settings.manualFoldOverride)
            .opacity(appState.calibrationStore.settings.manualFoldOverride ? 0.45 : 1.0)

            Picker("折痕几何模型", selection: settings.creaseModel) {
                Text("锐角铰链").tag(CreaseModel.sharpHinge)
                Text("弯折半径").tag(CreaseModel.bendRadiusTangent)
            }
            .pickerStyle(.segmented)

            Picker("舞台背景空间", selection: settings.backWallMode) {
                Text("深邃空间").tag(BackWallMode.deepRoom)
                Text("平贴镜面").tag(BackWallMode.coplanar)
                Text("垂直 90°").tag(BackWallMode.vertical90)
            }
            .pickerStyle(.segmented)

            sliderRow(
                title: "镜头偏移 X",
                valueText: String(format: "%+.1f mm", appState.calibrationStore.settings.cameraOffsetMeters.x * 1000.0),
                value: Binding(
                    get: { Double(appState.calibrationStore.settings.cameraOffsetMeters.x * 1000.0) },
                    set: { appState.calibrationStore.settings.cameraOffsetMeters.x = Float($0 / 1000.0) }
                ),
                range: -160...160,
                step: 1.0
            )

            sliderRow(
                title: "镜头偏移 Y",
                valueText: String(format: "%+.1f mm", appState.calibrationStore.settings.cameraOffsetMeters.y * 1000.0),
                value: Binding(
                    get: { Double(appState.calibrationStore.settings.cameraOffsetMeters.y * 1000.0) },
                    set: { appState.calibrationStore.settings.cameraOffsetMeters.y = Float($0 / 1000.0) }
                ),
                range: -30...30,
                step: 0.5
            )

            sliderRow(
                title: "镜头偏移 Z (景深)",
                valueText: String(format: "%+.1f mm", appState.calibrationStore.settings.cameraOffsetMeters.z * 1000.0),
                value: Binding(
                    get: { Double(appState.calibrationStore.settings.cameraOffsetMeters.z * 1000.0) },
                    set: { appState.calibrationStore.settings.cameraOffsetMeters.z = Float($0 / 1000.0) }
                ),
                range: -30...30,
                step: 0.5
            )

            sliderRow(
                title: "镜头俯仰 Pitch",
                valueText: String(format: "%+.1f°", appState.calibrationStore.settings.cameraPitchOffsetDegrees),
                value: floatBinding(settings.cameraPitchOffsetDegrees),
                range: -15...48,
                step: 0.5
            )

            sliderRow(
                title: "镜头偏航 Yaw",
                valueText: String(format: "%+.1f°", appState.calibrationStore.settings.cameraYawOffsetDegrees),
                value: floatBinding(settings.cameraYawOffsetDegrees),
                range: -8...8,
                step: 0.2
            )

            sliderRow(
                title: "径向深度缩放",
                valueText: String(format: "%.2f×", appState.calibrationStore.settings.radialDepthScale),
                value: floatBinding(settings.radialDepthScale),
                range: 0.60...1.50,
                step: 0.01
            )

            Toggle("折痕弯折带覆盖提示", isOn: settings.showCurvedBandOverlay)
        }
    }

    private var manualFilmingSection: some View {
        Section("手动视角坐标（三脚架 / 拍摄模式）") {
            manualAxisRow(
                label: "视角 X (mm)",
                valueMm: Binding(
                    get: { Double(appState.calibrationStore.settings.manualEyeMeters.x * 1000.0) },
                    set: { appState.setManualEyeAxisMeters(x: Float($0 / 1000.0)) }
                ),
                range: -300...300
            )

            manualAxisRow(
                label: "视角 Y (mm)",
                valueMm: Binding(
                    get: { Double(appState.calibrationStore.settings.manualEyeMeters.y * 1000.0) },
                    set: { appState.setManualEyeAxisMeters(y: Float($0 / 1000.0)) }
                ),
                range: 90...650
            )

            manualAxisRow(
                label: "视角 Z (mm)",
                valueMm: Binding(
                    get: { Double(appState.calibrationStore.settings.manualEyeMeters.z * 1000.0) },
                    set: { appState.setManualEyeAxisMeters(z: Float($0 / 1000.0)) }
                ),
                range: 140...900
            )

            Button {
                appState.resetManualViewpoint()
            } label: {
                Label("重置默认视角 (0, 230, 420 mm)", systemImage: "arrow.counterclockwise")
            }
        }
    }

    private var actionsSection: some View {
        Section("导出与重置") {
            Button {
                let prescription = appState.currentPrescriptionLine()
                UIPasteboard.general.string = prescription
                copiedPrescriptionFeedback = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_800_000_000)
                    copiedPrescriptionFeedback = false
                }
            } label: {
                Label(
                    copiedPrescriptionFeedback ? "已复制校准参数行" : "复制校准参数行",
                    systemImage: copiedPrescriptionFeedback ? "checkmark.circle.fill" : "eyeglasses"
                )
                .foregroundStyle(copiedPrescriptionFeedback ? .green : Color(red: 0.36, green: 0.94, blue: 1.0))
            }

            Button {
                let json = appState.exportDiagnosticsJSON()
                UIPasteboard.general.string = json
                copiedFeedback = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_800_000_000)
                    copiedFeedback = false
                }
            } label: {
                Label(
                    copiedFeedback ? "已复制 JSON 诊断信息" : "复制 JSON 诊断报告",
                    systemImage: copiedFeedback ? "checkmark.circle.fill" : "doc.on.doc"
                )
                .foregroundStyle(copiedFeedback ? .green : .cyan)
            }

            Button(role: .destructive) {
                appState.resetAllCalibration()
            } label: {
                Label("重置全部校准参数", systemImage: "trash")
            }
        }
    }

    private func debugRow(_ title: String, _ value: String, valueColor: Color = .secondary) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func metricTile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 13))
                Spacer()
                Text(valueText)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.cyan)
            }
            Slider(value: value, in: range, step: step)
                .accessibilityLabel(title)
                .accessibilityValue(valueText)
        }
    }

    private func manualAxisRow(
        label: String,
        valueMm: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.system(size: 13))
                Spacer()
                TextField("mm", value: valueMm, format: .number.precision(.fractionLength(0...1)))
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.trailing)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.cyan)
                    .frame(width: 78)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
            Slider(value: valueMm, in: range, step: 1)
                .accessibilityLabel(label)
        }
    }

    private func floatBinding(_ source: Binding<Float>) -> Binding<Double> {
        Binding(
            get: { Double(source.wrappedValue) },
            set: { source.wrappedValue = Float($0) }
        )
    }

    private func postureLabel(_ posture: TabletopPosture, isManual: Bool) -> String {
        if isManual {
            return "手动折叠已锁定"
        }
        switch posture {
        case .valid: return "标准桌面姿态"
        case .closedCoverDisplay: return "合盖外屏"
        case .reversedCameraOnFloor: return "上下颠倒（请翻转）"
        case .flatOrUnfolded: return "展平状态"
        case .unknown: return "未知"
        }
    }
}
