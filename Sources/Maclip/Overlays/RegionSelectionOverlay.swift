import AppKit
import SwiftUI

/// Fullscreen crosshair overlay on the selected NSScreen to drag-select a screen region
/// in display-local points (top-left origin), matching SCStreamConfiguration.sourceRect.
final class RegionSelectionOverlay: NSWindow {
    private var completionHandler: ((CGRect?) -> Void)?
    private var hasCompleted = false

    init(screen: NSScreen, titleHint: String, onSelection: @escaping (CGRect?) -> Void) {
        self.completionHandler = onSelection
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.level = .screenSaver
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.sharingType = .none

        let view = RegionSelectionView(titleHint: titleHint) { [weak self] rect in
            self?.finish(with: rect)
        }
        self.contentView = NSHostingView(rootView: view)
    }

    override var canBecomeKey: Bool { true }

    func cancel() {
        finish(with: nil)
    }

    private func finish(with rect: CGRect?) {
        guard !hasCompleted else { return }
        hasCompleted = true
        self.orderOut(nil)
        completionHandler?(rect)
        completionHandler = nil
    }
}

struct RegionSelectionView: View {
    let titleHint: String
    let onComplete: (CGRect?) -> Void

    @State private var startPoint: CGPoint?
    @State private var currentPoint: CGPoint?

    private var selectedRect: CGRect? {
        guard let s = startPoint, let c = currentPoint else { return nil }
        let x = min(s.x, c.x)
        let y = min(s.y, c.y)
        let w = abs(c.x - s.x)
        let h = abs(c.y - s.y)
        guard w > 32, h > 32 else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.22)
                .ignoresSafeArea()

            VStack {
                HStack(spacing: 8) {
                    Image(systemName: "viewfinder")
                    Text(titleHint)
                        .font(.system(size: 13, weight: .medium))
                    Text("· 按 Esc 取消")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.75))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.top, 48)
                Spacer()
            }

            if let rect = selectedRect {
                Rectangle()
                    .fill(Color.blue.opacity(0.12))
                    .overlay(
                        Rectangle()
                            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    )
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)

                Text("\(Int(rect.width)) × \(Int(rect.height)) pt")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .position(x: rect.midX, y: max(20, rect.minY - 16))
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { value in
                    if startPoint == nil {
                        startPoint = value.startLocation
                    }
                    currentPoint = value.location
                }
                .onEnded { _ in
                    onComplete(selectedRect)
                }
        )
        .onExitCommand {
            onComplete(nil)
        }
    }
}
