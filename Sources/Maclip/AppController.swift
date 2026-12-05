import Foundation
import AppKit
import SwiftUI
import AVFoundation

@MainActor
final class AppController: NSObject {
    let appState = AppState()
    let cameraManager = CameraManager()
    let micMonitor = MicrophoneMonitor()
    let recorder = ScreenRecorderEngine()

    private var statusItem: NSStatusItem?
    private var toolbarWindow: FloatingToolbarWindow?
    private var annotationWindow: AnnotationOverlayWindow?
    private var catPawWindow: CatPawOverlayWindow?
    private var cameraWindow: CameraPiPWindow?
    private var teleprompterWindow: TeleprompterWindow?
    private var broadcastWindow: BroadcastPreviewWindow?
    private var completionToastWindow: CompletionToastWindow?
    private var regionSelectorWindow: RegionSelectionOverlay?

    private var durationTimer: Timer?
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var notificationTokens: [NSObjectProtocol] = []

    func launch() {
        appState.refreshDisplays()
        appState.refreshDevices(isInitialLaunch: true)
        setupStatusBarItem()
        setupWindows()
        setupCallbacks()
        setupShortcuts()
        setupSystemNotifications()

        cameraManager.selectCamera(deviceID: appState.selectedCameraID)
        micMonitor.configure(deviceID: appState.selectedMicrophoneID)
        recorder.isSystemAudioEnabled = appState.captureSystemAudio
        recorder.isMicEnabled = (appState.selectedMicrophoneID != nil)

        if appState.selectedCameraID != nil, let screen = appState.selectedNSScreen {
            cameraWindow?.updateLayout(mode: appState.cameraLayoutMode, on: screen)
            cameraWindow?.orderFront(nil)
        }
        if appState.isCatPawEnabled {
            catPawWindow?.orderFront(nil)
        }
        toolbarWindow?.orderFront(nil)
    }

    // MARK: - Menu Bar

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = menuBarIcon(recording: false, paused: false)
                ?? NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Maclip")
        }
        self.statusItem = item
        rebuildStatusMenu()
    }

    /// Menu bar icon built from the app icon (the cat), with a small state dot:
    /// red while recording, green while paused. Falls back to nil if the app icon is unavailable.
    private func menuBarIcon(recording: Bool, paused: Bool) -> NSImage? {
        guard let appIcon = NSApp.applicationIconImage else { return nil }
        let points = NSSize(width: 18, height: 18)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 36, pixelsHigh: 36,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = points
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        appIcon.draw(in: NSRect(origin: .zero, size: points))
        if recording {
            // White ring + colored dot at the bottom-right corner.
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(x: 11, y: 0, width: 7, height: 7)).fill()
            (paused ? NSColor.systemGreen : NSColor.systemRed).setFill()
            NSBezierPath(ovalIn: NSRect(x: 12, y: 1, width: 5, height: 5)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: points)
        image.addRepresentation(rep)
        image.isTemplate = false
        return image
    }

    private func rebuildStatusMenu() {
        let menu = NSMenu()

        let toggleToolbarItem = NSMenuItem(title: "显示 / 隐藏悬浮工具栏", action: #selector(toggleToolbarFromMenuBar), keyEquivalent: "")
        toggleToolbarItem.target = self
        menu.addItem(toggleToolbarItem)

        let recordTitle = (appState.recordingState == .idle) ? "开始录制" : "停止并保存录制"
        let recordItem = NSMenuItem(title: recordTitle, action: #selector(toggleRecordFromMenuBar), keyEquivalent: "")
        recordItem.target = self
        menu.addItem(recordItem)

        if appState.availableDisplays.count > 1 {
            menu.addItem(.separator())
            let displaySubmenu = NSMenu()
            for d in appState.availableDisplays {
                let dItem = NSMenuItem(
                    title: "\(d.name) (\(Int(d.framePoints.width))×\(Int(d.framePoints.height)))",
                    action: #selector(selectDisplayFromMenu(_:)),
                    keyEquivalent: ""
                )
                dItem.target = self
                dItem.representedObject = d.id
                dItem.state = (d.id == appState.selectedDisplayID) ? .on : .off
                displaySubmenu.addItem(dItem)
            }
            let parentItem = NSMenuItem(title: "选择录制显示器", action: nil, keyEquivalent: "")
            parentItem.submenu = displaySubmenu
            menu.addItem(parentItem)
        }

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出 Maclip", action: #selector(quitAppFromMenuBar), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
    }

    @objc private func toggleToolbarFromMenuBar() {
        guard let toolbar = toolbarWindow else { return }
        if toolbar.isVisible {
            toolbar.orderOut(nil)
        } else {
            toolbar.orderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    @objc private func toggleRecordFromMenuBar() {
        if appState.recordingState == .idle {
            startRecording()
        } else {
            stopRecording(discard: false)
        }
    }

    @objc private func selectDisplayFromMenu(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? CGDirectDisplayID {
            selectDisplay(id)
        }
    }

    @objc private func quitAppFromMenuBar() {
        NSApp.terminate(nil)
    }

    func hideToMenuBar() {
        toolbarWindow?.orderOut(nil)
    }

    // MARK: - Window Setup

    private func setupWindows() {
        ensureWindowsCreatedIfNeeded()
    }

    /// Lazily creates all UI windows once a display is available (supports headless / lid-closed startup).
    private func ensureWindowsCreatedIfNeeded() {
        guard toolbarWindow == nil, let screen = appState.selectedNSScreen else { return }
        toolbarWindow = FloatingToolbarWindow(appState: appState, controller: self, screen: screen)
        annotationWindow = AnnotationOverlayWindow(appState: appState, screen: screen)
        catPawWindow = CatPawOverlayWindow(appState: appState)
        cameraWindow = CameraPiPWindow(appState: appState, cameraManager: cameraManager, screen: screen)
        teleprompterWindow = TeleprompterWindow(appState: appState, screen: screen) { [weak self] in
            Task { @MainActor in
                self?.setTeleprompterVisible(false)
            }
        }
        broadcastWindow = BroadcastPreviewWindow()
        broadcastWindow?.onUserClose = { [weak self] in
            Task { @MainActor in
                self?.setBroadcastWindowVisible(false)
            }
        }
        completionToastWindow = CompletionToastWindow(appState: appState, controller: self, screen: screen)

        annotationWindow?.orderFront(nil)
        if appState.selectedCameraID != nil {
            cameraWindow?.updateLayout(mode: appState.cameraLayoutMode, on: screen)
            cameraWindow?.orderFront(nil)
        }
        if appState.isCatPawEnabled {
            catPawWindow?.orderFront(nil)
        }
        toolbarWindow?.orderFront(nil)
    }

    private func setupCallbacks() {
        cameraManager.onPermissionDenied = { [weak self] in
            Task { @MainActor in
                guard let self = self else { return }
                self.appState.selectedCameraID = nil
                self.cameraWindow?.orderOut(nil)
                self.showAlert(
                    title: "未获得摄像头权限",
                    message: "请前往「系统设置 → 隐私与安全性 → 摄像头」中允许 Maclip 使用摄像头。"
                )
            }
        }
        micMonitor.onLevelUpdate = { [weak self] level in
            Task { @MainActor in
                self?.appState.micAudioLevel = level
            }
        }
        micMonitor.onAudioSampleBuffer = { [weak self] sampleBuffer, clock in
            self?.recorder.appendMicrophoneSampleBuffer(sampleBuffer, sourceClock: clock)
        }
        recorder.onSystemAudioLevel = { [weak self] level in
            Task { @MainActor in
                self?.appState.systemAudioLevel = level
            }
        }
        recorder.onPreviewImage = { [weak self] cgImage in
            Task { @MainActor in
                guard let self = self, self.appState.isBroadcastWindowVisible else { return }
                self.broadcastWindow?.displayImage(cgImage)
            }
        }
        recorder.onStreamInterrupted = { [weak self] message in
            Task { @MainActor in
                await self?.handleStreamInterrupted(reason: message)
            }
        }
    }

    private func setupShortcuts() {
        // Global shortcut uses Option+Esc (⌥Esc) so bare Esc NEVER hijacks Zoom/Keynote/IDE fullscreen exit!
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53, event.modifierFlags.contains(.option) {
                Task { @MainActor in
                    guard let self = self else { return }
                    if self.appState.isDrawingEnabled {
                        self.toggleDrawing()
                    } else if self.appState.isZoomed {
                        self.resetZoom()
                    }
                }
            }
        }

        // Local shortcut handles Esc ONLY when our own region selector / drawing / zoom is active, otherwise passes event through
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            if event.keyCode == 53 {
                if let selector = self.regionSelectorWindow, selector.isVisible {
                    selector.cancel()
                    return nil
                }
                if self.appState.isDrawingEnabled {
                    self.toggleDrawing()
                    return nil
                }
                if self.appState.isZoomed {
                    self.resetZoom()
                    return nil
                }
                return event
            }
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "q" {
                NSApp.terminate(nil)
                return nil
            }
            return event
        }
    }

    private func setupSystemNotifications() {
        let nc = NotificationCenter.default
        notificationTokens.append(
            nc.addObserver(forName: .AVCaptureDeviceWasConnected, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.handleDeviceListChanged() }
            }
        )
        notificationTokens.append(
            nc.addObserver(forName: .AVCaptureDeviceWasDisconnected, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.handleDeviceListChanged() }
            }
        )
        notificationTokens.append(
            nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self = self else { return }
                    self.appState.refreshDisplays()
                    self.ensureWindowsCreatedIfNeeded()
                    self.repositionWindowsForSelectedScreen()
                    self.rebuildStatusMenu()
                }
            }
        )
    }

    private func handleDeviceListChanged() {
        let prevCam = appState.selectedCameraID
        let prevMic = appState.selectedMicrophoneID
        appState.refreshDevices(isInitialLaunch: false)
        if prevCam != appState.selectedCameraID {
            selectCamera(appState.selectedCameraID)
        }
        if prevMic != appState.selectedMicrophoneID {
            selectMicrophone(appState.selectedMicrophoneID)
        }
    }

    // MARK: - Multi-Display Switching

    func selectDisplay(_ displayID: CGDirectDisplayID) {
        guard appState.recordingState == .idle else { return }
        appState.selectedDisplayID = displayID
        appState.customCaptureRegion = nil
        appState.captureMode = .fullScreen
        repositionWindowsForSelectedScreen()
        rebuildStatusMenu()
    }

    private func repositionWindowsForSelectedScreen() {
        guard let screen = appState.selectedNSScreen else { return }
        toolbarWindow?.moveToScreen(screen)
        annotationWindow?.moveToScreen(screen)
        teleprompterWindow?.moveToScreen(screen)
        completionToastWindow?.moveToScreen(screen)
        if appState.selectedCameraID != nil {
            cameraWindow?.updateLayout(mode: appState.cameraLayoutMode, on: screen)
        }
    }

    // MARK: - Window Exclusion List

    private var excludedWindowNumbers: [Int] {
        var ids: [Int] = []
        if let n = toolbarWindow?.windowNumber, n > 0 { ids.append(n) }
        if let n = teleprompterWindow?.windowNumber, n > 0 { ids.append(n) }
        if let n = completionToastWindow?.windowNumber, n > 0 { ids.append(n) }
        if let n = broadcastWindow?.windowNumber, n > 0 { ids.append(n) }
        if let n = regionSelectorWindow?.windowNumber, n > 0 { ids.append(n) }
        return ids
    }

    // MARK: - Recording Lifecycle

    func selectCaptureMode(_ mode: CaptureMode) {
        appState.captureMode = mode
        if mode == .region {
            guard let screen = appState.selectedNSScreen else { return }
            let overlay = RegionSelectionOverlay(screen: screen, titleHint: "拖拽框选要录制的屏幕区域") { [weak self] rect in
                Task { @MainActor in
                    self?.appState.customCaptureRegion = rect
                    if rect == nil {
                        self?.appState.captureMode = .fullScreen
                    }
                }
            }
            self.regionSelectorWindow = overlay
            overlay.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            appState.customCaptureRegion = nil
        }
    }

    func startRecording() {
        guard appState.recordingState == .idle else { return }
        guard let screen = appState.selectedNSScreen else {
            showAlert(title: "无法开始录制", message: "当前未检测到可用显示器。")
            return
        }
        dismissCompletionToast()

        Task {
            do {
                let region = (appState.captureMode == .region) ? appState.customCaptureRegion : nil
                _ = try await recorder.startRecording(
                    targetDisplayID: appState.selectedDisplayID,
                    screenFramePoints: screen.frame,
                    backingScale: screen.backingScaleFactor,
                    captureSystemAudio: appState.captureSystemAudio,
                    captureMicAudio: appState.selectedMicrophoneID != nil,
                    customRegionPoints: region,
                    excludedWindowNumbers: excludedWindowNumbers
                )

                appState.recordingState = .recording
                appState.elapsedSeconds = 0
                startDurationTimer()
                updateMenuBarIcon(recording: true, paused: false)
                rebuildStatusMenu()
            } catch {
                showAlert(
                    title: "无法开始录制",
                    message: "请检查「系统设置 → 隐私与安全性 → 录屏与系统录音」中已勾选 Maclip。\n\n错误详情：\(error.localizedDescription)"
                )
            }
        }
    }

    func togglePause() {
        switch appState.recordingState {
        case .recording:
            appState.recordingState = .paused
            recorder.pauseRecording()
            cameraManager.setLowPowerStandby(true)
            micMonitor.setLowPowerStandby(true)
            updateMenuBarIcon(recording: true, paused: true)
        case .paused:
            appState.recordingState = .recording
            cameraManager.setLowPowerStandby(false)
            micMonitor.setLowPowerStandby(false)
            recorder.resumeRecording()
            updateMenuBarIcon(recording: true, paused: false)
        case .idle:
            break
        }
    }

    func stopRecording(discard: Bool) {
        guard appState.recordingState != .idle else { return }
        durationTimer?.invalidate()
        durationTimer = nil

        cameraManager.setLowPowerStandby(false)
        micMonitor.setLowPowerStandby(false)

        Task {
            let result = await recorder.stopRecording(discard: discard)
            resetAfterRecordingStop()

            if !discard, let url = result.url {
                appState.lastSavedFileURL = url
                appState.lastSavedToDesktop = result.isSavedToDesktop
                showCompletionToast()
            }

            if appState.isBroadcastWindowVisible, let screen = appState.selectedNSScreen {
                try? await recorder.startBroadcastPreview(
                    targetDisplayID: appState.selectedDisplayID,
                    screenFramePoints: screen.frame,
                    backingScale: screen.backingScaleFactor,
                    excludedWindowNumbers: excludedWindowNumbers
                )
            }
        }
    }

    private func handleStreamInterrupted(reason: String) async {
        guard appState.recordingState != .idle else {
            showAlert(title: "画面流中断", message: reason)
            return
        }
        durationTimer?.invalidate()
        durationTimer = nil
        cameraManager.setLowPowerStandby(false)
        micMonitor.setLowPowerStandby(false)

        let result = await recorder.stopRecording(discard: false)
        resetAfterRecordingStop()

        if let url = result.url {
            appState.lastSavedFileURL = url
            appState.lastSavedToDesktop = result.isSavedToDesktop
            let locHint = result.isSavedToDesktop ? "桌面" : "临时目录（\(url.deletingLastPathComponent().path)，重启可能清理）"
            showCompletionToast()
            if result.isPartialFragmentRecovery {
                showAlert(
                    title: "写入异常（已保留分段落盘文件）",
                    message: "\(reason)\n\n写入器进入失败状态无法正常封装，已保留异常前分段落盘的部分文件至\(locHint)：\(url.lastPathComponent)"
                )
            } else {
                showAlert(
                    title: "录屏已中断（已封装保存已录片段）",
                    message: "\(reason)\n\n文件已保存至\(locHint)：\(url.lastPathComponent)"
                )
            }
        } else {
            showAlert(title: "录屏已中断（未能保存视频文件）", message: reason)
        }
    }

    private func resetAfterRecordingStop() {
        appState.recordingState = .idle
        appState.activeZoomRect = nil
        appState.systemAudioLevel = 0
        updateMenuBarIcon(recording: false, paused: false)
        rebuildStatusMenu()
    }

    func shutdownGracefully() async {
        durationTimer?.invalidate()
        durationTimer = nil

        if let gm = globalKeyMonitor { NSEvent.removeMonitor(gm); globalKeyMonitor = nil }
        if let lm = localKeyMonitor { NSEvent.removeMonitor(lm); localKeyMonitor = nil }
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()

        if appState.recordingState != .idle {
            _ = await recorder.stopRecording(discard: false)
            resetAfterRecordingStop()
        } else {
            await recorder.stopBroadcastPreviewIfIdle()
        }
        cameraManager.stop()
        micMonitor.stop()
    }

    private func startDurationTimer() {
        durationTimer?.invalidate()
        durationTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, self.appState.recordingState == .recording else { return }
                self.appState.elapsedSeconds += 1
            }
        }
    }

    private func updateMenuBarIcon(recording: Bool, paused: Bool) {
        guard let button = statusItem?.button else { return }
        button.image = menuBarIcon(recording: recording, paused: paused)
            ?? NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Maclip")
        // Full-color app icon: no tint.
        button.contentTintColor = nil
    }

    // MARK: - Devices & Tools

    func selectCamera(_ deviceID: String?) {
        appState.selectedCameraID = deviceID
        cameraManager.selectCamera(deviceID: deviceID)
        if deviceID != nil, let screen = appState.selectedNSScreen {
            cameraWindow?.updateLayout(mode: appState.cameraLayoutMode, on: screen)
            cameraWindow?.orderFront(nil)
        } else {
            cameraWindow?.orderOut(nil)
        }
    }

    func setCameraLayout(_ mode: CameraLayoutMode) {
        appState.cameraLayoutMode = mode
        if let screen = appState.selectedNSScreen {
            cameraWindow?.updateLayout(mode: mode, on: screen)
        }
    }

    func selectMicrophone(_ deviceID: String?) {
        appState.selectedMicrophoneID = deviceID
        recorder.isMicEnabled = (deviceID != nil)
        micMonitor.configure(deviceID: deviceID)
    }

    func toggleSystemAudio() {
        appState.captureSystemAudio.toggle()
        recorder.isSystemAudioEnabled = appState.captureSystemAudio
    }

    func toggleDrawing() {
        appState.isDrawingEnabled.toggle()
        annotationWindow?.setDrawingInteractive(appState.isDrawingEnabled)
    }

    func toggleRegionZoom() {
        if appState.isZoomed {
            resetZoom()
        } else {
            guard let screen = appState.selectedNSScreen else { return }
            let overlay = RegionSelectionOverlay(screen: screen, titleHint: "拖拽框选要全屏放大的重点区域") { [weak self] rect in
                Task { @MainActor in
                    guard let self = self, let rect = rect else { return }
                    self.appState.activeZoomRect = rect
                    self.recorder.animateZoom(to: rect)
                }
            }
            self.regionSelectorWindow = overlay
            overlay.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func resetZoom() {
        appState.activeZoomRect = nil
        recorder.resetZoom()
    }

    func toggleCatPaw() {
        appState.isCatPawEnabled.toggle()
        if appState.isCatPawEnabled {
            catPawWindow?.orderFront(nil)
        } else {
            catPawWindow?.orderOut(nil)
        }
    }

    func toggleTeleprompter() {
        setTeleprompterVisible(!appState.isTeleprompterVisible)
    }

    func setTeleprompterVisible(_ visible: Bool) {
        appState.isTeleprompterVisible = visible
        if visible {
            teleprompterWindow?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            appState.isTeleprompterScrolling = false
            teleprompterWindow?.orderOut(nil)
        }
        Task {
            await recorder.updateExcludedWindows(excludedWindowNumbers)
        }
    }

    func toggleBroadcastWindow() {
        setBroadcastWindowVisible(!appState.isBroadcastWindowVisible)
    }

    func setBroadcastWindowVisible(_ visible: Bool) {
        appState.isBroadcastWindowVisible = visible
        recorder.isBroadcastVisible = visible
        if visible {
            broadcastWindow?.makeKeyAndOrderFront(nil)
            guard let screen = appState.selectedNSScreen else { return }
            Task {
                if appState.recordingState == .idle {
                    try? await recorder.startBroadcastPreview(
                        targetDisplayID: appState.selectedDisplayID,
                        screenFramePoints: screen.frame,
                        backingScale: screen.backingScaleFactor,
                        excludedWindowNumbers: excludedWindowNumbers
                    )
                } else {
                    await recorder.updateExcludedWindows(excludedWindowNumbers)
                }
            }
        } else {
            broadcastWindow?.orderOut(nil)
            Task {
                await recorder.stopBroadcastPreviewIfIdle()
            }
        }
    }

    // MARK: - Toast & Alerts

    private func showCompletionToast() {
        appState.showCompletionToast = true
        completionToastWindow?.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { [weak self] in
            self?.dismissCompletionToast()
        }
    }

    func dismissCompletionToast() {
        appState.showCompletionToast = false
        completionToastWindow?.orderOut(nil)
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好的")
        alert.runModal()
    }
}
