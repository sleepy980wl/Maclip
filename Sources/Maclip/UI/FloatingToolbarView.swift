import AppKit
import SwiftUI
import AVFoundation

/// Floating bottom-center translucent pill toolbar (excluded from recordings).
final class FloatingToolbarWindow: NSPanel {
    init(appState: AppState, controller: AppController, screen: NSScreen) {
        let visible = screen.visibleFrame
        let width: CGFloat = 900
        let height: CGFloat = 58
        let origin = NSPoint(x: visible.midX - width / 2, y: visible.minY + 22)

        super.init(
            contentRect: NSRect(origin: origin, size: NSSize(width: width, height: height)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.isMovableByWindowBackground = true
        self.sharingType = .none

        let hostingView = NSHostingView(rootView: FloatingToolbarView(appState: appState, controller: controller))
        self.contentView = hostingView
    }

    func moveToScreen(_ screen: NSScreen) {
        let visible = screen.visibleFrame
        let size = self.frame.size
        let origin = NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 22)
        self.setFrameOrigin(origin)
    }
}

/// Compact completion toast shown immediately after stopping recording.
final class CompletionToastWindow: NSPanel {
    init(appState: AppState, controller: AppController, screen: NSScreen) {
        let visible = screen.visibleFrame
        let width: CGFloat = 350
        let height: CGFloat = 54
        let origin = NSPoint(x: visible.midX - width / 2, y: visible.minY + 92)

        super.init(
            contentRect: NSRect(origin: origin, size: NSSize(width: width, height: height)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.sharingType = .none

        self.contentView = NSHostingView(rootView: CompletionToastView(appState: appState, controller: controller))
    }

    func moveToScreen(_ screen: NSScreen) {
        let visible = screen.visibleFrame
        let size = self.frame.size
        let origin = NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 92)
        self.setFrameOrigin(origin)
    }
}

struct AudioLevelBarsView: View {
    let level: Float
    let isActive: Bool
    let accent: Color

    private let barCount = 4

    var body: some View {
        HStack(spacing: 1.5) {
            ForEach(0..<barCount, id: \.self) { index in
                let threshold = Float(index + 1) / Float(barCount + 1)
                let heightRatio = isActive ? max(0.22, min(1.0, CGFloat((level - threshold * 0.5) * 1.8))) : 0.22
                RoundedRectangle(cornerRadius: 1)
                    .fill(isActive && level > threshold * 0.45 ? accent : Color.primary.opacity(0.22))
                    .frame(width: 2.5, height: 14 * heightRatio)
                    .animation(.easeOut(duration: 0.08), value: level)
            }
        }
        .frame(height: 14)
    }
}

struct FloatingToolbarView: View {
    @ObservedObject var appState: AppState
    unowned let controller: AppController

    private var pillTint: Color {
        switch appState.recordingState {
        case .idle: return Color.white.opacity(0.08)
        case .recording: return Color.red.opacity(0.07)
        case .paused: return Color.green.opacity(0.18)
        }
    }

    private var borderTint: Color {
        switch appState.recordingState {
        case .idle: return Color.white.opacity(0.35)
        case .recording: return Color.red.opacity(0.35)
        case .paused: return Color.green.opacity(0.55)
        }
    }

    var body: some View {
        HStack(spacing: 9) {
            if appState.recordingState == .idle {
                Button {
                    controller.hideToMenuBar()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Color.primary.opacity(0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .help("隐藏工具栏到菜单栏")

                // Multi-Display Picker (when multiple monitors exist)
                if appState.availableDisplays.count > 1 {
                    Menu {
                        ForEach(appState.availableDisplays) { display in
                            Button {
                                controller.selectDisplay(display.id)
                            } label: {
                                HStack {
                                    Text("\(display.name) (\(Int(display.framePoints.width))×\(Int(display.framePoints.height)))")
                                    if appState.selectedDisplayID == display.id { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "display.2")
                            .font(.system(size: 13))
                            .foregroundColor(.primary)
                            .frame(width: 28, height: 28)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("切换目标显示器")
                }

                // Capture Mode buttons
                HStack(spacing: 4) {
                    ForEach(CaptureMode.allCases) { mode in
                        Button {
                            controller.selectCaptureMode(mode)
                        } label: {
                            Image(systemName: mode.iconName)
                                .font(.system(size: 13))
                                .foregroundColor(appState.captureMode == mode ? .accentColor : .primary.opacity(0.75))
                                .frame(width: 28, height: 28)
                                .background(
                                    appState.captureMode == mode ? Color.accentColor.opacity(0.15) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(mode.rawValue)
                    }
                }

                Button {
                    controller.startRecording()
                } label: {
                    HStack(spacing: 5) {
                        Circle().fill(Color.white).frame(width: 8, height: 8)
                        Text("录制")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                HStack(spacing: 8) {
                    Circle()
                        .fill(appState.recordingState == .paused ? Color.green : Color.red)
                        .frame(width: 8, height: 8)

                    Text(appState.formattedDuration)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundColor(.primary)
                        .frame(width: 64, alignment: .leading)

                    if appState.recordingState == .paused {
                        Text("节能待机")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.16), in: Capsule())
                    }

                    Button {
                        controller.stopRecording(discard: false)
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 12))
                            .foregroundColor(.white)
                            .frame(width: 28, height: 28)
                            .background(Color.red, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .help("停止并立即保存至桌面")

                    Button {
                        controller.togglePause()
                    } label: {
                        Image(systemName: appState.recordingState == .paused ? "play.fill" : "pause.fill")
                            .font(.system(size: 12))
                            .foregroundColor(appState.recordingState == .paused ? .white : .primary)
                            .frame(width: 28, height: 28)
                            .background(
                                appState.recordingState == .paused ? Color.green : Color.primary.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 8)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(appState.recordingState == .paused ? "继续录制（无缝衔接）" : "暂停录制（省电待机）")

                    Button {
                        controller.stopRecording(discard: true)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .frame(width: 26, height: 26)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .help("放弃本次录制")
                }
            }

            Divider().frame(height: 22)

            // Camera Selector Menu
            Menu {
                Button {
                    controller.selectCamera(nil)
                } label: {
                    HStack {
                        Text("关闭摄像头")
                        if appState.selectedCameraID == nil { Image(systemName: "checkmark") }
                    }
                }
                Divider()
                ForEach(appState.availableCameras, id: \.uniqueID) { cam in
                    Button {
                        controller.selectCamera(cam.uniqueID)
                    } label: {
                        HStack {
                            Text(cam.localizedName)
                            if appState.selectedCameraID == cam.uniqueID { Image(systemName: "checkmark") }
                        }
                    }
                }
                if appState.selectedCameraID != nil {
                    Divider()
                    ForEach(CameraLayoutMode.allCases) { layout in
                        Button {
                            controller.setCameraLayout(layout)
                        } label: {
                            HStack {
                                Text(layout.rawValue)
                                if appState.cameraLayoutMode == layout { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: appState.selectedCameraID != nil ? "video.fill" : "video.slash")
                        .font(.system(size: 12))
                        .foregroundColor(appState.selectedCameraID != nil ? .primary : .secondary)
                    Text(cameraDisplayName)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: 62, alignment: .leading)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("选择摄像头与人像布局")

            // Microphone Selector Menu + Live Level Meter (live toggleable mid-recording!)
            Menu {
                Button {
                    controller.selectMicrophone(nil)
                } label: {
                    HStack {
                        Text("关闭麦克风")
                        if appState.selectedMicrophoneID == nil { Image(systemName: "checkmark") }
                    }
                }
                Divider()
                ForEach(appState.availableMicrophones, id: \.uniqueID) { mic in
                    Button {
                        controller.selectMicrophone(mic.uniqueID)
                    } label: {
                        HStack {
                            Text(mic.localizedName)
                            if appState.selectedMicrophoneID == mic.uniqueID { Image(systemName: "checkmark") }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: appState.selectedMicrophoneID != nil ? "mic.fill" : "mic.slash")
                        .font(.system(size: 12))
                        .foregroundColor(appState.selectedMicrophoneID != nil ? .primary : .secondary)
                    AudioLevelBarsView(
                        level: appState.micAudioLevel,
                        isActive: appState.selectedMicrophoneID != nil && appState.recordingState != .paused,
                        accent: .green
                    )
                    Text(micDisplayName)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: 56, alignment: .leading)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("麦克风选择与实时音量电平（支持录中实时开关）")

            // System Audio Toggle + Live Level Meter (live toggleable mid-recording!)
            Button {
                controller.toggleSystemAudio()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: appState.captureSystemAudio ? "speaker.wave.2.fill" : "speaker.slash")
                        .font(.system(size: 12))
                        .foregroundColor(appState.captureSystemAudio ? .primary : .secondary)
                    AudioLevelBarsView(
                        level: appState.systemAudioLevel,
                        isActive: appState.captureSystemAudio && appState.recordingState == .recording,
                        accent: .blue
                    )
                    Text("系统声音")
                        .font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    appState.captureSystemAudio ? Color.primary.opacity(0.06) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8)
                )
            }
            .buttonStyle(.plain)
            .help("开启/关闭系统声音录制（支持录中实时开关）")

            Divider().frame(height: 22)

            // Interactive Tools
            HStack(spacing: 6) {
                Button {
                    controller.toggleDrawing()
                } label: {
                    Image(systemName: "pencil.tip")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(appState.isDrawingEnabled ? .white : .primary)
                        .frame(width: 28, height: 28)
                        .background(appState.isDrawingEnabled ? Color.red : Color.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .help("屏幕画笔标注（按 Esc 退出）")

                if !appState.strokes.isEmpty {
                    Button {
                        appState.clearAnnotations()
                    } label: {
                        Image(systemName: "eraser.fill")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Color.primary.opacity(0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("清空屏幕标注")
                }

                Button {
                    controller.toggleRegionZoom()
                } label: {
                    Image(systemName: appState.isZoomed ? "minus.magnifyingglass" : "plus.magnifyingglass")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(appState.isZoomed ? .white : .primary)
                        .frame(width: 28, height: 28)
                        .background(appState.isZoomed ? Color.accentColor : Color.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .help(appState.isZoomed ? "恢复全屏视图（按 ⌥Esc 恢复）" : "框选区域全屏放大")

                Menu {
                    Button {
                        controller.toggleCatPaw()
                    } label: {
                        Text(appState.isCatPawEnabled ? "隐藏猫爪指针" : "显示猫爪指针")
                    }
                    Divider()
                    ForEach(CatPawStyle.allCases) { style in
                        Button {
                            appState.catPawStyle = style
                            if !appState.isCatPawEnabled {
                                controller.toggleCatPaw()
                            }
                        } label: {
                            HStack {
                                Text(style.rawValue)
                                if appState.catPawStyle == style { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "pawprint.fill")
                        .font(.system(size: 12))
                        .foregroundColor(appState.isCatPawEnabled ? .orange : .secondary)
                        .frame(width: 28, height: 28)
                        .background(appState.isCatPawEnabled ? Color.orange.opacity(0.16) : Color.primary.opacity(0.06), in: Circle())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("猫爪指路指针与款式切换")

                Button {
                    controller.toggleTeleprompter()
                } label: {
                    Image(systemName: "text.alignleft")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(appState.isTeleprompterVisible ? .white : .primary)
                        .frame(width: 28, height: 28)
                        .background(appState.isTeleprompterVisible ? Color.purple : Color.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .help("隐形提词器（仅你可见，录屏与直播自动隐藏）")

                Button {
                    controller.toggleBroadcastWindow()
                } label: {
                    Image(systemName: "tv.and.mediabox")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(appState.isBroadcastWindowVisible ? .white : .primary)
                        .frame(width: 28, height: 28)
                        .background(appState.isBroadcastWindowVisible ? Color.teal : Color.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .help("开会/直播专用合成输出画面（支持同步本地高清录像）")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .background(pillTint, in: Capsule())
        .overlay(
            Capsule().stroke(borderTint, lineWidth: 1.2)
        )
        .animation(.easeInOut(duration: 0.22), value: appState.recordingState)
    }

    private var cameraDisplayName: String {
        guard let id = appState.selectedCameraID,
              let dev = appState.availableCameras.first(where: { $0.uniqueID == id }) else {
            return "无镜头"
        }
        return dev.localizedName
    }

    private var micDisplayName: String {
        guard let id = appState.selectedMicrophoneID,
              let dev = appState.availableMicrophones.first(where: { $0.uniqueID == id }) else {
            return "静音"
        }
        return dev.localizedName
    }
}

struct CompletionToastView: View {
    @ObservedObject var appState: AppState
    unowned let controller: AppController

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 20))
                .foregroundColor(.green)

            VStack(alignment: .leading, spacing: 1) {
                Text(appState.lastSavedToDesktop ? "已实时保存至桌面" : "已保存至临时目录（重启可能清理）")
                    .font(.system(size: 12, weight: .semibold))
                if let url = appState.lastSavedFileURL {
                    Text(url.lastPathComponent)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            Button("在访达中显示") {
                if let url = appState.lastSavedFileURL {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                controller.dismissCompletionToast()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button {
                controller.dismissCompletionToast()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.35), lineWidth: 1))
    }
}
