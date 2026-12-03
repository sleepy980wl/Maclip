import AppKit
import SwiftUI
import AVFoundation

/// Floating draggable webcam PiP window (supports compact rounded PiP and 1/3 Portrait Mode).
final class CameraPiPWindow: NSPanel {
    init(appState: AppState, cameraManager: CameraManager, screen: NSScreen) {
        let visible = screen.visibleFrame
        let pipSize = NSSize(width: 240, height: 160)
        let origin = NSPoint(x: visible.maxX - pipSize.width - 28, y: visible.minY + 96)

        super.init(
            contentRect: NSRect(origin: origin, size: pipSize),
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
        self.sharingType = .readOnly

        self.contentView = NSHostingView(rootView: CameraPiPView(appState: appState, cameraManager: cameraManager))
    }

    func updateLayout(mode: CameraLayoutMode, on screen: NSScreen) {
        let visible = screen.visibleFrame
        let targetFrame: NSRect
        switch mode {
        case .pip:
            let size = NSSize(width: 240, height: 160)
            targetFrame = NSRect(x: visible.maxX - size.width - 28, y: visible.minY + 96, width: size.width, height: size.height)
        case .portraitThird:
            let width = min(380, visible.width * 0.30)
            let height = visible.height * 0.72
            targetFrame = NSRect(x: visible.maxX - width - 24, y: visible.midY - height / 2, width: width, height: height)
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            self.animator().setFrame(targetFrame, display: true)
        }
    }
}

struct CameraPiPView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var cameraManager: CameraManager

    var body: some View {
        ZStack(alignment: .topTrailing) {
            CameraPreviewRepresentable(session: cameraManager.session)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.white.opacity(0.85), lineWidth: 2.5)
                )
                .shadow(color: .black.opacity(0.28), radius: 12, x: 0, y: 6)

            if appState.recordingState == .paused {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        VStack(spacing: 4) {
                            Image(systemName: "cup.and.saucer.fill")
                                .font(.system(size: 20))
                            Text("节能待机")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundColor(.primary)
                    )
            }
        }
    }
}

struct CameraPreviewRepresentable: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer = previewLayer
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let previewLayer = nsView.layer as? AVCaptureVideoPreviewLayer {
            previewLayer.frame = nsView.bounds
        }
    }
}
