import Foundation
import SwiftUI
import AppKit
import AVFoundation

enum RecordingState: Equatable {
    case idle
    case recording
    case paused
}

enum CaptureMode: String, CaseIterable, Identifiable {
    case fullScreen = "全屏"
    case region = "框选区域"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .fullScreen: return "macwindow"
        case .region: return "viewfinder"
        }
    }
}

enum CameraLayoutMode: String, CaseIterable, Identifiable {
    case pip = "圆角画中画"
    case portraitThird = "1/3 柔光人像"

    var id: String { rawValue }
}

enum CatPawStyle: String, CaseIterable, Identifiable {
    case orangeTabby = "橘猫爪"
    case tuxedo = "奶牛爪"
    case siamese = "暹罗爪"
    case pink = "粉嫩爪"

    var id: String { rawValue }

    var furColor: Color {
        switch self {
        case .orangeTabby: return Color(red: 0.96, green: 0.67, blue: 0.36)
        case .tuxedo: return Color(red: 0.22, green: 0.22, blue: 0.25)
        case .siamese: return Color(red: 0.87, green: 0.78, blue: 0.68)
        case .pink: return Color(red: 0.99, green: 0.84, blue: 0.86)
        }
    }

    var stripeColor: Color {
        switch self {
        case .orangeTabby: return Color(red: 0.80, green: 0.44, blue: 0.16)
        case .tuxedo: return Color.white
        case .siamese: return Color(red: 0.38, green: 0.28, blue: 0.22)
        case .pink: return Color(red: 0.96, green: 0.65, blue: 0.72)
        }
    }

    var padColor: Color {
        switch self {
        case .orangeTabby: return Color(red: 0.98, green: 0.62, blue: 0.66)
        case .tuxedo: return Color(red: 0.95, green: 0.60, blue: 0.66)
        case .siamese: return Color(red: 0.45, green: 0.30, blue: 0.28)
        case .pink: return Color(red: 0.95, green: 0.48, blue: 0.58)
        }
    }
}

struct DisplayItem: Identifiable, Equatable {
    let id: CGDirectDisplayID
    let name: String
    let framePoints: CGRect
    let backingScale: CGFloat
}

struct AnnotationStroke: Identifiable {
    let id = UUID()
    var points: [CGPoint]
    var color: Color
    var lineWidth: CGFloat
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }
}

@MainActor
final class AppState: ObservableObject {
    private enum PrefKey {
        static let hasInitialized = "maclip.hasInitialized"
        static let selectedCameraID = "maclip.selectedCameraID"
        static let selectedMicID = "maclip.selectedMicID"
        static let captureSystemAudio = "maclip.captureSystemAudio"
        static let cameraLayoutMode = "maclip.cameraLayoutMode"
        static let isCatPawEnabled = "maclip.isCatPawEnabled"
        static let catPawStyle = "maclip.catPawStyle"
        static let teleprompterText = "maclip.teleprompterText"
        static let teleprompterSpeed = "maclip.teleprompterSpeed"
        static let teleprompterFontSize = "maclip.teleprompterFontSize"
        static let selectedDisplayID = "maclip.selectedDisplayID"
    }

    private let defaults = UserDefaults.standard

    @Published var recordingState: RecordingState = .idle
    @Published var captureMode: CaptureMode = .fullScreen
    @Published var elapsedSeconds: TimeInterval = 0

    @Published var availableDisplays: [DisplayItem] = []
    @Published var selectedDisplayID: CGDirectDisplayID = CGMainDisplayID() {
        didSet { defaults.set(Int(selectedDisplayID), forKey: PrefKey.selectedDisplayID) }
    }

    @Published var availableCameras: [AVCaptureDevice] = []
    @Published var availableMicrophones: [AVCaptureDevice] = []

    @Published var selectedCameraID: String? = nil {
        didSet { defaults.set(selectedCameraID ?? "", forKey: PrefKey.selectedCameraID) }
    }
    @Published var selectedMicrophoneID: String? = nil {
        didSet { defaults.set(selectedMicrophoneID ?? "", forKey: PrefKey.selectedMicID) }
    }
    @Published var captureSystemAudio: Bool = true {
        didSet { defaults.set(captureSystemAudio, forKey: PrefKey.captureSystemAudio) }
    }
    @Published var cameraLayoutMode: CameraLayoutMode = .pip {
        didSet { defaults.set(cameraLayoutMode.rawValue, forKey: PrefKey.cameraLayoutMode) }
    }

    @Published var micAudioLevel: Float = 0.0
    @Published var systemAudioLevel: Float = 0.0

    @Published var isDrawingEnabled: Bool = false
    @Published var annotationColor: Color = Color(red: 0.95, green: 0.24, blue: 0.20)
    @Published var annotationLineWidth: CGFloat = 5.0
    @Published var strokes: [AnnotationStroke] = []

    /// Strictly in display-local points (DIPs), top-left origin.
    @Published var customCaptureRegion: CGRect? = nil
    @Published var activeZoomRect: CGRect? = nil

    @Published var isCatPawEnabled: Bool = true {
        didSet { defaults.set(isCatPawEnabled, forKey: PrefKey.isCatPawEnabled) }
    }
    @Published var catPawStyle: CatPawStyle = .orangeTabby {
        didSet { defaults.set(catPawStyle.rawValue, forKey: PrefKey.catPawStyle) }
    }

    @Published var isTeleprompterVisible: Bool = false
    @Published var teleprompterText: String = """
    大家好，今天我们用最简单的方法把重点讲透。
    点一下画笔圈出重点，再点一下放大镜框选区域，全屏直接拉近看清。
    放心，这段稿子只有你自己能看到，录屏和直播画面里完全不会出现。
    """ {
        didSet { defaults.set(teleprompterText, forKey: PrefKey.teleprompterText) }
    }
    @Published var isTeleprompterScrolling: Bool = false
    @Published var teleprompterSpeed: Double = 36.0 {
        didSet { defaults.set(teleprompterSpeed, forKey: PrefKey.teleprompterSpeed) }
    }
    @Published var teleprompterFontSize: Double = 22.0 {
        didSet { defaults.set(teleprompterFontSize, forKey: PrefKey.teleprompterFontSize) }
    }

    @Published var isBroadcastWindowVisible: Bool = false

    @Published var lastSavedFileURL: URL? = nil
    @Published var lastSavedToDesktop: Bool = true
    @Published var showCompletionToast: Bool = false

    init() {
        loadPersistedPreferences()
    }

    var formattedDuration: String {
        let total = max(0, Int(elapsedSeconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }

    var isZoomed: Bool {
        activeZoomRect != nil
    }

    /// Safe optional lookup without force-unwrapping (handles headless / lid-closed display transitions).
    var selectedNSScreen: NSScreen? {
        NSScreen.screens.first(where: { $0.displayID == selectedDisplayID })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func loadPersistedPreferences() {
        if defaults.object(forKey: PrefKey.captureSystemAudio) != nil {
            captureSystemAudio = defaults.bool(forKey: PrefKey.captureSystemAudio)
        }
        if let rawLayout = defaults.string(forKey: PrefKey.cameraLayoutMode),
           let layout = CameraLayoutMode(rawValue: rawLayout) {
            cameraLayoutMode = layout
        }
        if defaults.object(forKey: PrefKey.isCatPawEnabled) != nil {
            isCatPawEnabled = defaults.bool(forKey: PrefKey.isCatPawEnabled)
        }
        if let rawStyle = defaults.string(forKey: PrefKey.catPawStyle),
           let style = CatPawStyle(rawValue: rawStyle) {
            catPawStyle = style
        }
        if let savedText = defaults.string(forKey: PrefKey.teleprompterText), !savedText.isEmpty {
            teleprompterText = savedText
        }
        let savedSpeed = defaults.double(forKey: PrefKey.teleprompterSpeed)
        if savedSpeed >= 12 { teleprompterSpeed = savedSpeed }
        let savedFont = defaults.double(forKey: PrefKey.teleprompterFontSize)
        if savedFont >= 14 { teleprompterFontSize = savedFont }
    }

    func refreshDisplays() {
        let items = NSScreen.screens.enumerated().map { idx, screen in
            DisplayItem(
                id: screen.displayID,
                name: screen.localizedName.isEmpty ? "显示器 \(idx + 1)" : screen.localizedName,
                framePoints: screen.frame,
                backingScale: screen.backingScaleFactor
            )
        }
        availableDisplays = items

        let savedID = CGDirectDisplayID(defaults.integer(forKey: PrefKey.selectedDisplayID))
        if items.contains(where: { $0.id == selectedDisplayID }) {
            // keep current
        } else if savedID != 0, items.contains(where: { $0.id == savedID }) {
            selectedDisplayID = savedID
        } else if let first = items.first {
            selectedDisplayID = first.id
        }
    }

    func refreshDevices(isInitialLaunch: Bool = false) {
        // Discover built-in, external/CMIO virtual, Continuity, and Desk View cameras
        let videoDiscovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
            mediaType: .video,
            position: .unspecified
        )
        // Also merge any virtual/muxed video devices not returned by standard types
        var camsByID: [String: AVCaptureDevice] = [:]
        for dev in videoDiscovery.devices {
            camsByID[dev.uniqueID] = dev
        }
        let muxedDiscovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external],
            mediaType: .muxed,
            position: .unspecified
        )
        for dev in muxedDiscovery.devices where camsByID[dev.uniqueID] == nil {
            camsByID[dev.uniqueID] = dev
        }
        availableCameras = Array(camsByID.values).sorted { $0.localizedName < $1.localizedName }

        let audioDiscovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        availableMicrophones = audioDiscovery.devices

        let hasInitializedBefore = defaults.bool(forKey: PrefKey.hasInitialized)

        if isInitialLaunch {
            if hasInitializedBefore {
                let savedCam = defaults.string(forKey: PrefKey.selectedCameraID) ?? ""
                selectedCameraID = (!savedCam.isEmpty && availableCameras.contains(where: { $0.uniqueID == savedCam })) ? savedCam : nil

                let savedMic = defaults.string(forKey: PrefKey.selectedMicID) ?? ""
                selectedMicrophoneID = (!savedMic.isEmpty && availableMicrophones.contains(where: { $0.uniqueID == savedMic })) ? savedMic : nil
            } else {
                selectedCameraID = availableCameras.first?.uniqueID
                selectedMicrophoneID = (AVCaptureDevice.default(for: .audio) ?? availableMicrophones.first)?.uniqueID
                defaults.set(true, forKey: PrefKey.hasInitialized)
            }
        } else {
            if let camID = selectedCameraID, !availableCameras.contains(where: { $0.uniqueID == camID }) {
                selectedCameraID = nil
            }
            if let micID = selectedMicrophoneID, !availableMicrophones.contains(where: { $0.uniqueID == micID }) {
                selectedMicrophoneID = nil
            }
        }
    }

    func clearAnnotations() {
        strokes.removeAll()
    }

    func undoLastAnnotation() {
        _ = strokes.popLast()
    }
}
