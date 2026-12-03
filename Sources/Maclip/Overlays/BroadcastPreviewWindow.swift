import AppKit
import CoreGraphics

/// Dedicated Clean Composite Output Window for Zoom / Google Meet / Teams / Tencent Meeting / Feishu / OBS.
/// `sharingType = .readOnly` intentionally allows external meeting/streaming apps to capture THIS window,
/// while infinite mirror recursion is prevented by always passing this window's ID in `excludedWindowNumbers`
/// inside ScreenRecorderEngine's centralized `buildContentFilter`.
final class BroadcastPreviewWindow: NSWindow, NSWindowDelegate {
    private let frameLayer = CALayer()
    var onUserClose: (() -> Void)?

    init() {
        let rect = NSRect(x: 120, y: 180, width: 960, height: 540)
        super.init(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        self.title = "Maclip · 会议/直播专用输出画面（在会议软件中选择共享此窗口）"
        self.backgroundColor = .black
        self.isReleasedWhenClosed = false
        self.sharingType = .readOnly
        self.delegate = self

        let container = NSView(frame: NSRect(origin: .zero, size: rect.size))
        container.wantsLayer = true
        frameLayer.frame = container.bounds
        frameLayer.contentsGravity = .resizeAspect
        frameLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        container.layer = frameLayer
        self.contentView = container
    }

    /// Receives an immutable CGImage already converted on a background queue (zero main-thread CIContext stalls).
    func displayImage(_ cgImage: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frameLayer.contents = cgImage
        CATransaction.commit()
    }

    func windowWillClose(_ notification: Notification) {
        onUserClose?()
    }
}
