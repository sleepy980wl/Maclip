import AppKit
import SwiftUI

/// Floating click-through Cat Paw cursor companion that follows the mouse globally.
final class CatPawOverlayWindow: NSWindow {
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private let pawState = CatPawRuntimeState()

    init(appState: AppState) {
        let size = NSSize(width: 92, height: 92)
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.maximumWindow)))
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.ignoresMouseEvents = true
        self.sharingType = .readOnly

        self.contentView = NSHostingView(rootView: CatPawCursorView(appState: appState, runtime: pawState))
        installMouseMonitors()
        updatePosition(to: NSEvent.mouseLocation)
    }

    deinit {
        if let gm = globalMonitor { NSEvent.removeMonitor(gm) }
        if let lm = localMonitor { NSEvent.removeMonitor(lm) }
    }

    private func installMouseMonitors() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .leftMouseDown, .leftMouseUp]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleMouseEvent(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleMouseEvent(event)
            return event
        }
    }

    private func handleMouseEvent(_ event: NSEvent) {
        let location = NSEvent.mouseLocation
        DispatchQueue.main.async { [weak self] in
            self?.updatePosition(to: location)
            if event.type == .leftMouseDown {
                self?.pawState.isPressed = true
                self?.pawState.rippleTrigger &+= 1
            } else if event.type == .leftMouseUp {
                self?.pawState.isPressed = false
            }
        }
    }

    private func updatePosition(to mouseLoc: NSPoint) {
        let origin = NSPoint(x: mouseLoc.x - 20, y: mouseLoc.y - 72)
        self.setFrameOrigin(origin)
    }
}

final class CatPawRuntimeState: ObservableObject {
    @Published var isPressed: Bool = false
    @Published var rippleTrigger: Int = 0
}

struct CatPawCursorView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var runtime: CatPawRuntimeState
    @State private var rippleProgress: CGFloat = 1.0

    var body: some View {
        ZStack {
            // Clearly visible click ripple expanding outward from 0.85 opacity to 0.0
            Circle()
                .stroke(appState.catPawStyle.padColor, lineWidth: 3.5)
                .frame(width: 48, height: 48)
                .scaleEffect(0.28 + rippleProgress * 1.15)
                .opacity(rippleProgress < 1.0 ? Double(1.0 - rippleProgress) * 0.88 : 0.0)
                .offset(x: -16, y: -16)

            // Cute stylized Cat Paw vector
            ZStack {
                Capsule()
                    .fill(appState.catPawStyle.furColor)
                    .frame(width: 32, height: 48)
                    .overlay(
                        VStack(spacing: 5) {
                            Capsule().fill(appState.catPawStyle.stripeColor.opacity(0.6)).frame(width: 20, height: 3.5)
                            Capsule().fill(appState.catPawStyle.stripeColor.opacity(0.6)).frame(width: 16, height: 3.5)
                        }
                        .offset(y: 8)
                    )
                    .offset(y: 12)

                Circle()
                    .fill(appState.catPawStyle.furColor)
                    .frame(width: 38, height: 36)
                    .offset(y: -4)

                HStack(spacing: -2) {
                    Circle().fill(appState.catPawStyle.furColor).frame(width: 12, height: 14).offset(y: 4)
                    Circle().fill(appState.catPawStyle.furColor).frame(width: 13, height: 16).offset(y: -1)
                    Circle().fill(appState.catPawStyle.furColor).frame(width: 13, height: 16).offset(y: -1)
                    Circle().fill(appState.catPawStyle.furColor).frame(width: 12, height: 14).offset(y: 4)
                }
                .offset(y: -18)

                HStack(spacing: 2) {
                    Ellipse().fill(appState.catPawStyle.padColor).frame(width: 6, height: 7).offset(y: 3)
                    Ellipse().fill(appState.catPawStyle.padColor).frame(width: 6.5, height: 8).offset(y: -1)
                    Ellipse().fill(appState.catPawStyle.padColor).frame(width: 6.5, height: 8).offset(y: -1)
                    Ellipse().fill(appState.catPawStyle.padColor).frame(width: 6, height: 7).offset(y: 3)
                }
                .offset(y: -16)

                Ellipse()
                    .fill(appState.catPawStyle.padColor)
                    .frame(width: 16, height: 12)
                    .offset(y: -2)
            }
            .rotationEffect(.degrees(-28))
            .scaleEffect(runtime.isPressed ? 0.86 : 1.0)
            .shadow(color: .black.opacity(0.28), radius: 5, x: 0, y: 3)
            .animation(.spring(response: 0.16, dampingFraction: 0.65), value: runtime.isPressed)
        }
        .frame(width: 92, height: 92)
        .onChange(of: runtime.rippleTrigger) { _, _ in
            rippleProgress = 0.0
            withAnimation(.easeOut(duration: 0.36)) {
                rippleProgress = 1.0
            }
        }
    }
}
