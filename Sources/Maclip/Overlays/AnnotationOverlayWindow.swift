import AppKit
import SwiftUI

/// Fullscreen transparent overlay for live on-screen drawing (pen/circle highlights).
/// Visible in ScreenCaptureKit output so annotations are burned directly into the recording & broadcast.
final class AnnotationOverlayWindow: NSWindow {
    init(appState: AppState, screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.level = .statusBar
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.ignoresMouseEvents = true
        self.sharingType = .readOnly

        let hostingView = NSHostingView(rootView: AnnotationCanvasView(appState: appState))
        hostingView.frame = NSRect(origin: .zero, size: screen.frame.size)
        self.contentView = hostingView
    }

    func moveToScreen(_ screen: NSScreen) {
        self.setFrame(screen.frame, display: true)
    }

    func setDrawingInteractive(_ enabled: Bool) {
        self.ignoresMouseEvents = !enabled
        if enabled {
            self.makeKeyAndOrderFront(nil)
        }
    }
}

struct AnnotationCanvasView: View {
    @ObservedObject var appState: AppState
    @State private var currentPoints: [CGPoint] = []
    private let minPointDistance: CGFloat = 2.5

    var body: some View {
        ZStack {
            Canvas { context, _ in
                for stroke in appState.strokes {
                    drawSmoothStroke(in: &context, points: stroke.points, color: stroke.color, lineWidth: stroke.lineWidth)
                }
                if !currentPoints.isEmpty {
                    drawSmoothStroke(in: &context, points: currentPoints, color: appState.annotationColor, lineWidth: appState.annotationLineWidth)
                }
            }
            .allowsHitTesting(appState.isDrawingEnabled)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard appState.isDrawingEnabled else { return }
                        let loc = value.location
                        if let last = currentPoints.last {
                            if hypot(loc.x - last.x, loc.y - last.y) < minPointDistance {
                                return
                            }
                        }
                        currentPoints.append(loc)
                    }
                    .onEnded { _ in
                        guard appState.isDrawingEnabled, !currentPoints.isEmpty else { return }
                        appState.strokes.append(
                            AnnotationStroke(
                                points: currentPoints,
                                color: appState.annotationColor,
                                lineWidth: appState.annotationLineWidth
                            )
                        )
                        currentPoints.removeAll()
                    }
            )
        }
        .ignoresSafeArea()
    }

    private func drawSmoothStroke(in context: inout GraphicsContext, points: [CGPoint], color: Color, lineWidth: CGFloat) {
        guard points.count > 1 else {
            if let first = points.first {
                let dot = CGRect(x: first.x - lineWidth / 2, y: first.y - lineWidth / 2, width: lineWidth, height: lineWidth)
                context.fill(Path(ellipseIn: dot), with: .color(color))
            }
            return
        }

        var path = Path()
        path.move(to: points[0])
        for i in 1..<points.count {
            let prev = points[i - 1]
            let curr = points[i]
            let mid = CGPoint(x: (prev.x + curr.x) / 2, y: (prev.y + curr.y) / 2)
            path.addQuadCurve(to: mid, control: prev)
        }
        if let last = points.last {
            path.addLine(to: last)
        }

        context.stroke(
            path,
            with: .color(color),
            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        )
    }
}
