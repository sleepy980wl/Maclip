import AppKit
import SwiftUI

/// Invisible Teleprompter window: ONLY visible to the presenter!
/// Uses BOTH `sharingType = .none` AND `SCContentFilter(excludingWindows:)` so neither
/// local recordings nor Zoom/Meet/Teams/OBS screen shares ever see it.
final class TeleprompterWindow: NSPanel {
    init(appState: AppState, screen: NSScreen, onClose: @escaping () -> Void) {
        let visible = screen.visibleFrame
        let width: CGFloat = 520
        let height: CGFloat = 210
        let origin = NSPoint(x: visible.midX - width / 2, y: visible.maxY - height - 44)

        super.init(
            contentRect: NSRect(origin: origin, size: NSSize(width: width, height: height)),
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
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

        self.contentView = NSHostingView(rootView: TeleprompterView(appState: appState, onClose: onClose))
    }

    func moveToScreen(_ screen: NSScreen) {
        let visible = screen.visibleFrame
        let size = self.frame.size
        let origin = NSPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 44)
        self.setFrameOrigin(origin)
    }

    override var canBecomeKey: Bool { true }
}

private struct TextHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct TeleprompterView: View {
    @ObservedObject var appState: AppState
    let onClose: () -> Void

    @State private var scrollOffset: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var viewportHeight: CGFloat = 150
    @State private var isEditing: Bool = false
    @State private var activeTimer: Timer?

    private var maxScrollOffset: CGFloat {
        max(0, contentHeight - viewportHeight + 24)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                    Text("提词器 · 仅你可见")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white.opacity(0.9))
                }

                Spacer()

                Button {
                    isEditing = false
                    if scrollOffset >= maxScrollOffset && maxScrollOffset > 0 {
                        scrollOffset = 0
                    }
                    appState.isTeleprompterScrolling.toggle()
                } label: {
                    Image(systemName: appState.isTeleprompterScrolling ? "pause.fill" : "play.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.white)
                        .frame(width: 24, height: 22)
                        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("开始/暂停自动滚动")

                Button {
                    scrollOffset = 0
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 11))
                        .foregroundColor(.white)
                        .frame(width: 24, height: 22)
                        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("回到开头")

                HStack(spacing: 4) {
                    Image(systemName: "hare")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.65))
                    Slider(value: $appState.teleprompterSpeed, in: 12...90)
                        .frame(width: 64)
                        .controlSize(.mini)
                }

                Button {
                    appState.isTeleprompterScrolling = false
                    isEditing.toggle()
                } label: {
                    Text(isEditing ? "完成" : "编辑")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(isEditing ? Color.accentColor : Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)

                // Properly calls AppController via onClose to orderOut & refresh SCContentFilter
                Button {
                    appState.isTeleprompterScrolling = false
                    stopTimer()
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.75))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color.black.opacity(0.45))

            if isEditing {
                TextEditor(text: $appState.teleprompterText)
                    .font(.system(size: 15))
                    .foregroundColor(.white)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .background(Color.black.opacity(0.72))
            } else {
                GeometryReader { geo in
                    ScrollView(.vertical, showsIndicators: false) {
                        Text(appState.teleprompterText)
                            .font(.system(size: appState.teleprompterFontSize, weight: .medium))
                            .lineSpacing(8)
                            .foregroundColor(.white.opacity(0.95))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 14)
                            .background(
                                GeometryReader { textGeo in
                                    Color.clear.preference(key: TextHeightPreferenceKey.self, value: textGeo.size.height)
                                }
                            )
                            .offset(y: -scrollOffset)
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .onAppear { viewportHeight = geo.size.height }
                    .onChange(of: geo.size.height) { _, newH in viewportHeight = newH }
                }
                .onPreferenceChange(TextHeightPreferenceKey.self) { height in
                    contentHeight = height
                }
                .background(Color.black.opacity(0.76))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
        .onChange(of: appState.isTeleprompterScrolling) { _, scrolling in
            updateTimerState(scrolling: scrolling && appState.isTeleprompterVisible && !isEditing)
        }
        .onChange(of: appState.isTeleprompterVisible) { _, visible in
            if !visible {
                appState.isTeleprompterScrolling = false
                stopTimer()
            }
        }
        .onDisappear {
            stopTimer()
        }
    }

    private func updateTimerState(scrolling: Bool) {
        stopTimer()
        guard scrolling else { return }
        activeTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { _ in
            Task { @MainActor in
                guard appState.isTeleprompterScrolling && appState.isTeleprompterVisible && !isEditing else {
                    stopTimer()
                    return
                }
                let nextOffset = scrollOffset + CGFloat(appState.teleprompterSpeed * 0.03)
                if nextOffset >= maxScrollOffset {
                    scrollOffset = maxScrollOffset
                    appState.isTeleprompterScrolling = false
                    stopTimer()
                } else {
                    scrollOffset = nextOffset
                }
            }
        }
    }

    private func stopTimer() {
        activeTimer?.invalidate()
        activeTimer = nil
    }
}
