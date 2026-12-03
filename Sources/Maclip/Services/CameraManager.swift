import Foundation
import AVFoundation
import AppKit

/// Manages webcam capture session for the floating PiP / 1/3 portrait overlay.
/// Uses a monotonic selectionToken to eliminate requestAccess race conditions on rapid device switching.
final class CameraManager: ObservableObject {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.maclip.camera.queue", qos: .userInitiated)
    private let tokenLock = NSLock()
    private var selectionToken: UInt64 = 0
    private var currentDeviceID: String?

    @Published var isRunning: Bool = false
    var onPermissionDenied: (() -> Void)?

    func selectCamera(deviceID: String?) {
        let token: UInt64 = tokenLock.withLock {
            selectionToken &+= 1
            return selectionToken
        }

        guard let deviceID = deviceID else {
            queue.async { [weak self] in
                guard let self = self, self.isCurrentToken(token) else { return }
                self.currentDeviceID = nil
                if self.session.isRunning { self.session.stopRunning() }
                self.session.beginConfiguration()
                self.session.inputs.forEach { self.session.removeInput($0) }
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.isRunning = false }
            }
            return
        }

        let authStatus = AVCaptureDevice.authorizationStatus(for: .video)
        switch authStatus {
        case .authorized:
            configureSession(deviceID: deviceID, token: token)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self = self, self.isCurrentToken(token) else { return }
                if granted {
                    self.configureSession(deviceID: deviceID, token: token)
                } else {
                    DispatchQueue.main.async {
                        guard self.isCurrentToken(token) else { return }
                        self.isRunning = false
                        self.onPermissionDenied?()
                    }
                }
            }
        case .denied, .restricted:
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.isCurrentToken(token) else { return }
                self.isRunning = false
                self.onPermissionDenied?()
            }
        @unknown default:
            break
        }
    }

    private func isCurrentToken(_ token: UInt64) -> Bool {
        tokenLock.withLock { selectionToken == token }
    }

    private func configureSession(deviceID: String, token: UInt64) {
        queue.async { [weak self] in
            guard let self = self, self.isCurrentToken(token) else { return }
            if self.currentDeviceID == deviceID && self.session.isRunning {
                return
            }
            self.currentDeviceID = deviceID

            if self.session.isRunning {
                self.session.stopRunning()
            }

            self.session.beginConfiguration()
            self.session.inputs.forEach { self.session.removeInput($0) }

            guard let device = AVCaptureDevice(uniqueID: deviceID),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.isRunning = false }
                return
            }

            self.session.addInput(input)

            if self.session.canSetSessionPreset(.hd1280x720) {
                self.session.sessionPreset = .hd1280x720
            } else if self.session.canSetSessionPreset(.high) {
                self.session.sessionPreset = .high
            } else if self.session.canSetSessionPreset(.medium) {
                self.session.sessionPreset = .medium
            }

            self.session.commitConfiguration()
            self.session.startRunning()
            DispatchQueue.main.async { self.isRunning = true }
        }
    }

    func setLowPowerStandby(_ standby: Bool) {
        queue.async { [weak self] in
            guard let self = self else { return }
            if standby {
                if self.session.isRunning {
                    self.session.stopRunning()
                }
            } else if self.currentDeviceID != nil && !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.session.stopRunning()
            DispatchQueue.main.async { self?.isRunning = false }
        }
    }
}
