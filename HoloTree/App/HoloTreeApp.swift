import SwiftUI
import UIKit

final class HoloTreeAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        .portrait
    }
}

@main
struct HoloTreeApp: App {
    @UIApplicationDelegateAdaptor(HoloTreeAppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            HoloTreeRootView(appState: appState)
        }
    }
}

struct HoloTreeRootView: View {
    @ObservedObject var appState: AppState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let totalHeight = max(proxy.size.height, 1)
            let splitY = totalHeight * CGFloat(min(max(appState.stageGeometry.splitFraction, 0.25), 0.75))
            let zoomSliderVisible = !appState.pureDisplayMode
                && !appState.isHUDAutoHidden
                && !appState.isPhoropterActive
            let manualFoldOverride = appState.activeRenderCalibration.manualFoldOverride

            ZStack(alignment: .top) {
                MetalStageRepresentable(
                    device: appState.device,
                    preferredMaxFPS: appState.calibrationStore.settings.preferredMaxFPS,
                    isPaused: appState.isScenePaused,
                    isCameraActive: appState.isCameraActive,
                    splitFraction: appState.stageGeometry.splitFraction,
                    manualFoldOverride: manualFoldOverride,
                    onRenderFrame: { drawable, targetTS, presentationTS in
                        appState.handleRenderFrame(
                            drawable: drawable,
                            targetTimestamp: targetTS,
                            targetPresentationTimestamp: presentationTS
                        )
                    },
                    onReservedRegionsChanged: { snapshot in
                        appState.handleReservedRegionsChanged(snapshot)
                    },
                    onFloorDrag: { point, delta, phase in
                        appState.handleFloorDrag(point: point, delta: delta, phase: phase)
                    },
                    onFloorPinch: { scale in
                        appState.handleFloorPinch(scale: scale)
                    },
                    onFloorDoubleTap: {
                        appState.handleFloorDoubleTap()
                    },
                    onFloorSingleTap: {
                        appState.handleFloorSingleTap()
                    }
                )
                .ignoresSafeArea()

                VStack(spacing: 0) {
                    ZStack(alignment: .trailing) {
                        Color.clear
                            .allowsHitTesting(false)

                        if appState.isPhoropterActive && appState.activeRenderCalibration.showExamReticle {
                            EyeExamReticleOverlay(
                                stageGeometry: appState.stageGeometry,
                                liveDriftXMm: appState.phoropterSession.liveDriftXMm,
                                liveHeadXMm: appState.phoropterSession.liveHeadXMm
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                        }

                        VerticalZoomSliderPill(appState: appState)
                            .padding(.trailing, 10)
                            .opacity(zoomSliderVisible ? 1 : 0)
                            .allowsHitTesting(zoomSliderVisible)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: zoomSliderVisible)
                    }
                    .frame(height: splitY)

                    ZStack(alignment: .bottom) {
                        if appState.renderer == nil || appState.rendererStartupError != nil {
                            RendererStartupErrorView(
                                message: appState.rendererStartupError ?? "3D Metal 渲染器初始化失败。",
                                onOpenDiagnostics: { appState.showDiagnostics = true }
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                            .padding(.bottom, appState.pureDisplayMode ? 16 : 96)
                        } else if !manualFoldOverride
                            && !appState.isPhoropterActive
                            && !appState.pureDisplayMode
                            && !appState.isPostureOverlayDismissed
                            && (appState.stageGeometry.posture == .reversedCameraOnFloor ||
                                appState.stageGeometry.posture == .flatOrUnfolded ||
                                appState.stageGeometry.posture == .closedCoverDisplay)
                        {
                            PostureOverlayView(
                                posture: appState.stageGeometry.posture,
                                hingeAngleDegrees: appState.rawHingeAngleDegrees,
                                isManualFoldOverride: manualFoldOverride,
                                onDismiss: {
                                    withAnimation(.easeOut(duration: 0.2)) {
                                        appState.isPostureOverlayDismissed = true
                                    }
                                    appState.noteUserInteraction()
                                }
                            )
                            .frame(
                                maxWidth: .infinity,
                                maxHeight: .infinity,
                                alignment: appState.stageGeometry.posture == .closedCoverDisplay ? .bottom : .center
                            )
                            .padding(
                                .bottom,
                                appState.stageGeometry.posture == .closedCoverDisplay
                                    ? max(proxy.safeAreaInsets.bottom, 8) + 96
                                    : 96
                            )
                        }

                        if appState.isPhoropterActive {
                            let floorAvailableHeight = max(180, (totalHeight - splitY) - max(proxy.safeAreaInsets.bottom, 6) - 10)
                            PhoropterOverlayView(
                                appState: appState,
                                session: appState.phoropterSession
                            )
                            .frame(maxHeight: floorAvailableHeight, alignment: .bottom)
                            .padding(.bottom, max(proxy.safeAreaInsets.bottom, 6))
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        } else if appState.pureDisplayMode {
                            HStack {
                                Spacer()
                                Button {
                                    appState.exitPureDisplayMode()
                                } label: {
                                    Image(systemName: "slider.horizontal.below.rectangle")
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.26))
                                        .frame(width: 34, height: 34)
                                        .background(
                                            Circle()
                                                .fill(.white.opacity(0.04))
                                                .overlay(Circle().stroke(.white.opacity(0.10), lineWidth: 0.8))
                                        )
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("退出纯净摆件模式")
                            }
                            .padding(.trailing, 14)
                            .padding(.bottom, max(proxy.safeAreaInsets.bottom, 10))
                            .transition(.opacity)
                        } else {
                            FloorControlBar(
                                appState: appState,
                                onOpenGreetingEditor: { appState.showGreetingEditor = true },
                                onStartEyeExam: { appState.startEyeExam(initialTab: .sway) },
                                onOpenDiagnostics: { appState.showDiagnostics = true }
                            )
                            .padding(.bottom, max(proxy.safeAreaInsets.bottom, 8))
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background(Color.black)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: appState.pureDisplayMode)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: appState.isPhoropterActive)
        }
        .ignoresSafeArea()
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .modifier(DeviceHingeObserverModifier { angleDegrees in
            appState.handleSystemHingeAngle(degrees: angleDegrees)
        })
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            appState.handleScenePhaseChange(scenePhase)
        }
        .onChange(of: scenePhase) { _, newPhase in
            appState.handleScenePhaseChange(newPhase)
        }
        .sheet(isPresented: $appState.showDiagnostics) {
            DiagnosticsSheet(appState: appState)
        }
        .sheet(isPresented: $appState.showGreetingEditor) {
            GreetingEditorSheet(appState: appState)
        }
    }
}

private struct RendererStartupErrorView: View {
    let message: String
    let onOpenDiagnostics: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Color(red: 1.0, green: 0.44, blue: 0.40))

            Text("3D 舞台渲染器不可用")
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)

            Text(message)
                .font(.system(size: 12, weight: .regular, design: .monospaced))
                .foregroundStyle(.white.opacity(0.78))
                .multilineTextAlignment(.center)

            Button(action: onOpenDiagnostics) {
                Text("打开诊断设置")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(.white.opacity(0.92), in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: 340)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.black.opacity(0.84))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color(red: 1.0, green: 0.44, blue: 0.40).opacity(0.55), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.6), radius: 18, y: 8)
    }
}

struct DeviceHingeObserverModifier: ViewModifier {
    let onAngleDegrees: @MainActor @Sendable (Float) -> Void

    @available(iOS 27.1, *)
    nonisolated static func makeHingeChangeHandler(
        onAngleDegrees: @escaping @MainActor @Sendable (Float) -> Void
    ) -> (_ oldContext: DeviceHingeContext, _ newContext: DeviceHingeContext) -> Void {
        return { _, newContext in
            if let degrees = newContext.hinge?.angle.degrees {
                let degreesFloat = Float(degrees)
                Task { @MainActor in
                    onAngleDegrees(degreesFloat)
                }
            }
        }
    }

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.onHingeChange(Self.makeHingeChangeHandler(onAngleDegrees: onAngleDegrees))
        } else {
            content
        }
    }
}
