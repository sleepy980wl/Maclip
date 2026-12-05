import Foundation
import AppKit
import ScreenCaptureKit
import AVFoundation
import CoreMedia
import CoreVideo
import Accelerate

struct StopRecordingResult {
    let url: URL?
    /// True when AVAssetWriter entered `.failed`, so finishWriting could not run,
    /// but >= 2s of fragmented `.mov` data was already flushed and preserved on disk.
    let isPartialFragmentRecovery: Bool
    /// True when saved in user's Desktop directory; false when fallen back to temporary directory.
    let isSavedToDesktop: Bool
}

/// High-performance native macOS screen recorder built on ScreenCaptureKit + AVAssetWriter.
final class ScreenRecorderEngine: NSObject, SCStreamOutput, SCStreamDelegate {
    private let videoQueue = DispatchQueue(label: "com.maclip.video.queue", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "com.maclip.audio.queue", qos: .userInteractive)
    private let writerQueue = DispatchQueue(label: "com.maclip.writer.queue", qos: .userInitiated)
    private let previewQueue = DispatchQueue(label: "com.maclip.preview.queue", qos: .utility)

    private let previewSemaphore = DispatchSemaphore(value: 1)
    private var lastPreviewRenderTime: CFTimeInterval = 0
    private let sRGBColorSpace = CGColorSpaceCreateDeviceRGB()

    // Thread-safe flags protected by stateLock
    private let stateLock = NSLock()
    private var _isBroadcastVisible: Bool = false
    private var _isSystemAudioEnabled: Bool = true
    private var _isMicEnabled: Bool = true

    var isBroadcastVisible: Bool {
        get { stateLock.withLock { _isBroadcastVisible } }
        set { stateLock.withLock { _isBroadcastVisible = newValue } }
    }

    var isSystemAudioEnabled: Bool {
        get { stateLock.withLock { _isSystemAudioEnabled } }
        set {
            stateLock.withLock { _isSystemAudioEnabled = newValue }
            if !newValue {
                DispatchQueue.main.async { self.onSystemAudioLevel?(0) }
            }
        }
    }

    var isMicEnabled: Bool {
        get { stateLock.withLock { _isMicEnabled } }
        set { stateLock.withLock { _isMicEnabled = newValue } }
    }

    private var stream: SCStream?
    private var currentDisplay: SCDisplay?
    private var activeOutputWidth: Int = 1920
    private var activeOutputHeight: Int = 1080

    // Strictly display-local points (DIPs, top-left origin)
    private var fullDisplayBoundsPoints: CGRect = .zero
    private var baseCaptureRectPoints: CGRect = .zero
    private var currentSourceRectPoints: CGRect = .zero
    private var isStreamPausedForConfig: Bool = false
    private var zoomTask: Task<Void, Never>?

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var systemAudioInput: AVAssetWriterInput?
    private var micAudioInput: AVAssetWriterInput?

    private var outputURL: URL?
    private var outputIsOnDesktop: Bool = true
    private var isWritingSessionStarted = false
    private var isRecording = false
    private var isPaused = false
    private var isBroadcastOnlyMode = false
    private var hasReportedWriterFailure = false

    // Unified Host Clock Pause & Monotonic PTS State (accessed only on writerQueue)
    private let hostClock = CMClockGetHostTimeClock()
    private var pauseStartHostTime: CMTime?
    private var totalPausedDuration: CMTime = .zero
    private var sessionStartPTS: CMTime = .invalid
    private var lastVideoPTS: CMTime = .invalid
    private var lastSystemAudioPTS: CMTime = .invalid
    private var lastMicPTS: CMTime = .invalid

    // Callbacks
    var onSystemAudioLevel: ((Float) -> Void)?
    var onPreviewImage: ((CGImage) -> Void)?
    var onStreamInterrupted: ((String) -> Void)?

    // MARK: - Public API

    func startRecording(
        targetDisplayID: CGDirectDisplayID,
        screenFramePoints: CGRect,
        backingScale: CGFloat,
        captureSystemAudio: Bool,
        captureMicAudio: Bool,
        customRegionPoints: CGRect?,
        excludedWindowNumbers: [Int]
    ) async throws -> URL {
        await stopBroadcastPreviewIfIdle()

        self.isSystemAudioEnabled = captureSystemAudio
        self.isMicEnabled = captureMicAudio

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == targetDisplayID }) ?? content.displays.first else {
            throw NSError(domain: "Maclip", code: -1, userInfo: [NSLocalizedDescriptionKey: "未找到可用的显示器"])
        }
        self.currentDisplay = display

        self.fullDisplayBoundsPoints = CGRect(origin: .zero, size: screenFramePoints.size)
        let captureRect = clampedRect(customRegionPoints ?? fullDisplayBoundsPoints, within: fullDisplayBoundsPoints)
        self.baseCaptureRectPoints = captureRect
        self.currentSourceRectPoints = captureRect
        self.isStreamPausedForConfig = false

        let rawPixelW = captureRect.width * backingScale
        let rawPixelH = captureRect.height * backingScale
        let capScale = min(1.0, min(3840.0 / max(1.0, rawPixelW), 2160.0 / max(1.0, rawPixelH)))
        let targetWidth = ensureEven(Int(round(rawPixelW * capScale)))
        let targetHeight = ensureEven(Int(round(rawPixelH * capScale)))
        self.activeOutputWidth = targetWidth
        self.activeOutputHeight = targetHeight

        let filter = buildContentFilter(display: display, allWindows: content.windows, excludedWindowNumbers: excludedWindowNumbers)
        let config = makeStreamConfiguration(
            width: targetWidth,
            height: targetHeight,
            sourceRectPoints: captureRect,
            fps: 60,
            capturesAudio: true
        )

        let (fileURL, isDesktop) = makeUniqueDesktopOutputURL()
        self.outputIsOnDesktop = isDesktop

        do {
            try setupAssetWriter(url: fileURL, width: targetWidth, height: targetHeight)

            writerQueue.sync {
                self.outputURL = fileURL
                self.isWritingSessionStarted = false
                self.totalPausedDuration = .zero
                self.pauseStartHostTime = nil
                self.sessionStartPTS = .invalid
                self.lastVideoPTS = .invalid
                self.lastSystemAudioPTS = .invalid
                self.lastMicPTS = .invalid
                self.isPaused = false
                self.hasReportedWriterFailure = false
                self.isBroadcastOnlyMode = false
                self.isRecording = true
            }

            let newStream = SCStream(filter: filter, configuration: config, delegate: self)
            try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
            try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
            try await newStream.startCapture()
            self.stream = newStream
            return fileURL
        } catch {
            writerQueue.sync {
                self.isRecording = false
                self.assetWriter?.cancelWriting()
                self.cleanupWriterLocked()
            }
            try? FileManager.default.removeItem(at: fileURL)
            self.stream = nil
            throw error
        }
    }

    func startBroadcastPreview(
        targetDisplayID: CGDirectDisplayID,
        screenFramePoints: CGRect,
        backingScale: CGFloat,
        excludedWindowNumbers: [Int]
    ) async throws {
        guard stream == nil else { return }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == targetDisplayID }) ?? content.displays.first else { return }
        self.currentDisplay = display
        self.fullDisplayBoundsPoints = CGRect(origin: .zero, size: screenFramePoints.size)
        self.baseCaptureRectPoints = fullDisplayBoundsPoints
        self.currentSourceRectPoints = fullDisplayBoundsPoints
        self.isStreamPausedForConfig = false

        let rawW = screenFramePoints.width * backingScale
        let rawH = screenFramePoints.height * backingScale
        let capScale = min(1.0, min(1920.0 / max(1.0, rawW), 1080.0 / max(1.0, rawH)))
        self.activeOutputWidth = ensureEven(Int(round(rawW * capScale)))
        self.activeOutputHeight = ensureEven(Int(round(rawH * capScale)))

        let filter = buildContentFilter(display: display, allWindows: content.windows, excludedWindowNumbers: excludedWindowNumbers)
        let config = makeStreamConfiguration(
            width: activeOutputWidth,
            height: activeOutputHeight,
            sourceRectPoints: fullDisplayBoundsPoints,
            fps: 30,
            capturesAudio: false
        )
        self.isBroadcastOnlyMode = true

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        try await newStream.startCapture()
        self.stream = newStream
    }

    func stopBroadcastPreviewIfIdle() async {
        guard isBroadcastOnlyMode, !isRecording, let activeStream = stream else { return }
        try? await activeStream.stopCapture()
        self.stream = nil
        self.isBroadcastOnlyMode = false
    }

    func updateExcludedWindows(_ excludedWindowNumbers: [Int]) async {
        guard let activeStream = stream, let display = currentDisplay else { return }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return }
        let filter = buildContentFilter(display: display, allWindows: content.windows, excludedWindowNumbers: excludedWindowNumbers)
        try? await activeStream.updateContentFilter(filter)
    }

    func pauseRecording() {
        writerQueue.sync {
            guard self.isRecording, !self.isPaused else { return }
            self.isPaused = true
            self.pauseStartHostTime = CMClockGetTime(self.hostClock)
        }
        isStreamPausedForConfig = true
        Task { await applyCurrentStreamConfiguration() }
        DispatchQueue.main.async { self.onSystemAudioLevel?(0) }
    }

    func resumeRecording() {
        writerQueue.sync {
            guard self.isRecording, self.isPaused else { return }
            if let pStart = self.pauseStartHostTime {
                let now = CMClockGetTime(self.hostClock)
                let delta = CMTimeSubtract(now, pStart)
                if delta.seconds > 0 {
                    self.totalPausedDuration = CMTimeAdd(self.totalPausedDuration, delta)
                }
                self.pauseStartHostTime = nil
            }
            self.isPaused = false
        }
        isStreamPausedForConfig = false
        Task { await applyCurrentStreamConfiguration() }
    }

    func stopRecording(discard: Bool = false) async -> StopRecordingResult {
        zoomTask?.cancel()
        zoomTask = nil

        let activeStream = self.stream
        let fileURL = self.outputURL

        if let activeStream = activeStream {
            try? await activeStream.stopCapture()
        }
        self.stream = nil
        self.isBroadcastOnlyMode = false

        let savedOnDesktop = self.outputIsOnDesktop
        return await withCheckedContinuation { continuation in
            writerQueue.async { [weak self] in
                guard let self = self else {
                    continuation.resume(returning: StopRecordingResult(url: nil, isPartialFragmentRecovery: false, isSavedToDesktop: savedOnDesktop))
                    return
                }
                self.isRecording = false
                self.isPaused = false

                guard let writer = self.assetWriter else {
                    continuation.resume(returning: StopRecordingResult(url: nil, isPartialFragmentRecovery: false, isSavedToDesktop: savedOnDesktop))
                    return
                }

                let recordedSec: Double = (self.sessionStartPTS.isValid && self.lastVideoPTS.isValid)
                    ? CMTimeSubtract(self.lastVideoPTS, self.sessionStartPTS).seconds
                    : 0.0

                // Discarded or stopped before first video frame arrived -> cancel & delete empty file
                if discard || !self.isWritingSessionStarted {
                    writer.cancelWriting()
                    if let url = fileURL {
                        try? FileManager.default.removeItem(at: url)
                    }
                    self.cleanupWriterLocked()
                    continuation.resume(returning: StopRecordingResult(url: nil, isPartialFragmentRecovery: false, isSavedToDesktop: savedOnDesktop))
                    return
                }

                let hasFlushedFragment: (URL) -> Bool = { url in
                    guard recordedSec >= 2.2,
                          let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                          let size = attrs[.size] as? NSNumber else {
                        return false
                    }
                    return size.int64Value > 65_536
                }

                // If writer already entered .failed, finishWriting cannot be called;
                // preserve file ONLY if at least one 2s movie fragment was flushed, else remove header-only file.
                if writer.status == .failed {
                    self.cleanupWriterLocked()
                    if let url = fileURL, hasFlushedFragment(url) {
                        continuation.resume(returning: StopRecordingResult(url: url, isPartialFragmentRecovery: true, isSavedToDesktop: savedOnDesktop))
                    } else {
                        if let url = fileURL { try? FileManager.default.removeItem(at: url) }
                        continuation.resume(returning: StopRecordingResult(url: nil, isPartialFragmentRecovery: false, isSavedToDesktop: savedOnDesktop))
                    }
                    return
                }

                guard writer.status == .writing else {
                    self.cleanupWriterLocked()
                    continuation.resume(returning: StopRecordingResult(url: nil, isPartialFragmentRecovery: false, isSavedToDesktop: savedOnDesktop))
                    return
                }

                self.videoInput?.markAsFinished()
                self.systemAudioInput?.markAsFinished()
                self.micAudioInput?.markAsFinished()

                writer.finishWriting { [weak self] in
                    let completed = (writer.status == .completed)
                    self?.cleanupWriterLocked()
                    if completed {
                        continuation.resume(returning: StopRecordingResult(url: fileURL, isPartialFragmentRecovery: false, isSavedToDesktop: savedOnDesktop))
                    } else if let url = fileURL, hasFlushedFragment(url) {
                        continuation.resume(returning: StopRecordingResult(url: url, isPartialFragmentRecovery: true, isSavedToDesktop: savedOnDesktop))
                    } else {
                        if let url = fileURL { try? FileManager.default.removeItem(at: url) }
                        continuation.resume(returning: StopRecordingResult(url: nil, isPartialFragmentRecovery: false, isSavedToDesktop: savedOnDesktop))
                    }
                }
            }
        }
    }

    func appendMicrophoneSampleBuffer(_ sampleBuffer: CMSampleBuffer, sourceClock: CMClock?) {
        guard isMicEnabled else { return }

        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let hostPTS: CMTime
        if let srcClock = sourceClock {
            hostPTS = CMSyncConvertTime(rawPTS, from: srcClock, to: hostClock)
        } else {
            hostPTS = rawPTS
        }

        writerQueue.async { [weak self] in
            guard let self = self,
                  self.isRecording,
                  !self.isPaused,
                  self.isWritingSessionStarted,
                  let writer = self.assetWriter,
                  writer.status == .writing,
                  let micInput = self.micAudioInput,
                  micInput.isReadyForMoreMediaData else {
                return
            }

            let adjustedPTS = CMTimeSubtract(hostPTS, self.totalPausedDuration)
            guard adjustedPTS.isValid,
                  CMTimeCompare(adjustedPTS, self.sessionStartPTS) >= 0 else {
                return
            }
            if self.lastMicPTS.isValid && CMTimeCompare(adjustedPTS, self.lastMicPTS) <= 0 {
                return
            }

            guard let retimed = self.retimeSampleBuffer(sampleBuffer, newPTS: adjustedPTS) else { return }
            if micInput.append(retimed) {
                self.lastMicPTS = adjustedPTS
            } else {
                self.checkWriterFailureLocked(writer)
            }
        }
    }

    func animateZoom(to targetRectPoints: CGRect) {
        let clampedTarget = clampedRect(targetRectPoints, within: fullDisplayBoundsPoints)
        zoomTask?.cancel()
        zoomTask = Task { [weak self] in
            guard let self = self else { return }
            let startRect = self.currentSourceRectPoints
            let steps = 10
            for step in 1...steps {
                if Task.isCancelled { return }
                let t = CGFloat(step) / CGFloat(steps)
                let ease = 1 - pow(1 - t, 3)
                self.currentSourceRectPoints = CGRect(
                    x: startRect.origin.x + (clampedTarget.origin.x - startRect.origin.x) * ease,
                    y: startRect.origin.y + (clampedTarget.origin.y - startRect.origin.y) * ease,
                    width: max(64, startRect.width + (clampedTarget.width - startRect.width) * ease),
                    height: max(64, startRect.height + (clampedTarget.height - startRect.height) * ease)
                )
                await self.applyCurrentStreamConfiguration()
                try? await Task.sleep(nanoseconds: 18_000_000)
            }
        }
    }

    func resetZoom() {
        animateZoom(to: baseCaptureRectPoints.isEmpty ? fullDisplayBoundsPoints : baseCaptureRectPoints)
    }

    // MARK: - Centralized Filter & Configuration Helpers

    private func buildContentFilter(
        display: SCDisplay,
        allWindows: [SCWindow],
        excludedWindowNumbers: [Int]
    ) -> SCContentFilter {
        let excludedSet = Set(excludedWindowNumbers)
        let excludedSCWindows = allWindows.filter { excludedSet.contains(Int($0.windowID)) }
        return SCContentFilter(display: display, excludingWindows: excludedSCWindows)
    }

    private func makeStreamConfiguration(
        width: Int,
        height: Int,
        sourceRectPoints: CGRect,
        fps: Int32,
        capturesAudio: Bool
    ) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.sourceRect = sourceRectPoints
        config.minimumFrameInterval = CMTime(value: 1, timescale: fps)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = 5
        config.showsCursor = true
        config.capturesAudio = capturesAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        return config
    }

    private func applyCurrentStreamConfiguration() async {
        guard let activeStream = stream else { return }
        let fps: Int32 = isStreamPausedForConfig ? 5 : (isBroadcastOnlyMode ? 30 : 60)
        let config = makeStreamConfiguration(
            width: activeOutputWidth,
            height: activeOutputHeight,
            sourceRectPoints: currentSourceRectPoints,
            fps: fps,
            capturesAudio: !isBroadcastOnlyMode
        )
        try? await activeStream.updateConfiguration(config)
    }

    // MARK: - AVAssetWriter Setup

    private func setupAssetWriter(url: URL, width: Int, height: Int) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 2.0, preferredTimescale: 600)

        // HEVC (H.265) keeps the same visual quality at roughly half the bitrate of H.264,
        // so recordings come out ~50% smaller. Hardware-encoded on Apple Silicon.
        let pixels = Double(width * height)
        let dynamicBitrate = Int(min(22_500_000.0, max(3_000_000.0, pixels * 60.0 * 0.055)))

        let hevcSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: dynamicBitrate,
                AVVideoExpectedSourceFrameRateKey: 60,
                AVVideoMaxKeyFrameIntervalKey: 120
                // No AVVideoProfileLevelKey: there is no HEVC profile-level constant in
                // AVFoundation (AVVideoProfileLevelHEVCMainAutoLevel does not exist);
                // the encoder defaults to Main AutoLevel when it is unspecified.
            ]
        ]
        let hevcInput = AVAssetWriterInput(mediaType: .video, outputSettings: hevcSettings)
        hevcInput.expectsMediaDataInRealTime = true
        if writer.canAdd(hevcInput) {
            writer.add(hevcInput)
            self.videoInput = hevcInput
        } else {
            // Fall back to H.264 on hardware without HEVC encoding.
            let h264Bitrate = Int(min(45_000_000.0, max(6_000_000.0, pixels * 60.0 * 0.11)))
            let h264Settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: h264Bitrate,
                    AVVideoExpectedSourceFrameRateKey: 60,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                ]
            ]
            let h264Input = AVAssetWriterInput(mediaType: .video, outputSettings: h264Settings)
            h264Input.expectsMediaDataInRealTime = true
            if writer.canAdd(h264Input) {
                writer.add(h264Input)
                self.videoInput = h264Input
            }
        }

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000
        ]

        let sysInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        sysInput.expectsMediaDataInRealTime = true
        if writer.canAdd(sysInput) {
            writer.add(sysInput)
            self.systemAudioInput = sysInput
        }

        let mInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        mInput.expectsMediaDataInRealTime = true
        if writer.canAdd(mInput) {
            writer.add(mInput)
            self.micAudioInput = mInput
        }

        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "Maclip", code: -2, userInfo: [NSLocalizedDescriptionKey: "无法初始化本地视频写入器"])
        }
        self.assetWriter = writer
    }

    private func cleanupWriterLocked() {
        assetWriter = nil
        videoInput = nil
        systemAudioInput = nil
        micAudioInput = nil
        isWritingSessionStarted = false
        pauseStartHostTime = nil
        totalPausedDuration = .zero
        sessionStartPTS = .invalid
        lastVideoPTS = .invalid
        lastSystemAudioPTS = .invalid
        lastMicPTS = .invalid
    }

    private func checkWriterFailureLocked(_ writer: AVAssetWriter) {
        if writer.status == .failed && !hasReportedWriterFailure {
            hasReportedWriterFailure = true
            let msg = writer.error?.localizedDescription ?? "磁盘写入失败"
            DispatchQueue.main.async { [weak self] in
                self?.onStreamInterrupted?("视频写入异常：\(msg)")
            }
        }
    }

    private func makeUniqueDesktopOutputURL() -> (URL, Bool) {
        let fm = FileManager.default
        let desktopDir: URL = fm.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
        let hasDesktop = fm.fileExists(atPath: desktopDir.path)
        let targetDir = hasDesktop ? desktopDir : fm.temporaryDirectory

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss_SSS"
        let baseName = "Maclip_\(formatter.string(from: Date()))"
        var candidate = targetDir.appendingPathComponent("\(baseName).mov")
        var suffix = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = targetDir.appendingPathComponent("\(baseName)_\(suffix).mov")
            suffix += 1
        }
        return (candidate, hasDesktop)
    }

    private func ensureEven(_ value: Int) -> Int {
        max(2, value % 2 == 0 ? value : value - 1)
    }

    private func clampedRect(_ rect: CGRect, within bounds: CGRect) -> CGRect {
        guard !bounds.isEmpty else { return rect }
        let x = max(bounds.minX, min(rect.origin.x, bounds.maxX - 64))
        let y = max(bounds.minY, min(rect.origin.y, bounds.maxY - 64))
        let w = max(64, min(rect.width, bounds.maxX - x))
        let h = max(64, min(rect.height, bounds.maxY - y))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard CMSampleBufferIsValid(sampleBuffer) else { return }

        switch type {
        case .screen:
            guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let attachments = attachmentsArray.first,
                  let statusRaw = attachments[SCStreamFrameInfo.status] as? Int,
                  let status = SCFrameStatus(rawValue: statusRaw),
                  status == .complete else {
                return
            }

            // Zero-tearing, low-bandwidth 30fps preview: downscale directly to <=960px wide via Accelerate vImageScale_ARGB8888
            // (~2MB instead of 33MB for 4K) before unlocking CVPixelBuffer, then build immutable CGImage on previewQueue.
            if isBroadcastVisible, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
                let now = CACurrentMediaTime()
                if now - lastPreviewRenderTime >= (1.0 / 30.0),
                   previewSemaphore.wait(timeout: .now()) == .success {
                    lastPreviewRenderTime = now

                    CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
                    let srcW = CVPixelBufferGetWidth(pixelBuffer)
                    let srcH = CVPixelBufferGetHeight(pixelBuffer)
                    let srcBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)

                    let scale = min(1.0, 960.0 / Double(max(1, srcW)))
                    let dstW = max(2, Int(Double(srcW) * scale))
                    let dstH = max(2, Int(Double(srcH) * scale))
                    let dstBytesPerRow = dstW * 4
                    var previewData: Data?

                    if let srcBase = CVPixelBufferGetBaseAddress(pixelBuffer), srcBytesPerRow > 0, srcH > 0 {
                        var dstData = Data(count: dstBytesPerRow * dstH)
                        let vImageErr: vImage_Error = dstData.withUnsafeMutableBytes { dstPtr in
                            guard let dstBase = dstPtr.baseAddress else { return kvImageNullPointerArgument }
                            var srcBuf = vImage_Buffer(
                                data: srcBase,
                                height: vImagePixelCount(srcH),
                                width: vImagePixelCount(srcW),
                                rowBytes: srcBytesPerRow
                            )
                            var dstBuf = vImage_Buffer(
                                data: dstBase,
                                height: vImagePixelCount(dstH),
                                width: vImagePixelCount(dstW),
                                rowBytes: dstBytesPerRow
                            )
                            return vImageScale_ARGB8888(&srcBuf, &dstBuf, nil, vImage_Flags(kvImageNoFlags))
                        }
                        if vImageErr == kvImageNoError {
                            previewData = dstData
                        }
                    }
                    CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)

                    if let data = previewData {
                        previewQueue.async { [weak self] in
                            defer { self?.previewSemaphore.signal() }
                            autoreleasepool {
                                guard let self = self, self.isBroadcastVisible else { return }
                                guard let provider = CGDataProvider(data: data as CFData) else { return }
                                let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                                if let cgImage = CGImage(
                                    width: dstW,
                                    height: dstH,
                                    bitsPerComponent: 8,
                                    bitsPerPixel: 32,
                                    bytesPerRow: dstBytesPerRow,
                                    space: self.sRGBColorSpace,
                                    bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                                    provider: provider,
                                    decode: nil,
                                    shouldInterpolate: true,
                                    intent: .defaultIntent
                                ) {
                                    DispatchQueue.main.async { [weak self] in
                                        self?.onPreviewImage?(cgImage)
                                    }
                                }
                            }
                        }
                    } else {
                        previewSemaphore.signal()
                    }
                }
            }

            writerQueue.async { [weak self] in
                guard let self = self,
                      self.isRecording,
                      !self.isPaused,
                      let writer = self.assetWriter,
                      writer.status == .writing,
                      let vInput = self.videoInput else {
                    return
                }

                let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                let adjustedPTS = CMTimeSubtract(rawPTS, self.totalPausedDuration)
                guard adjustedPTS.isValid else { return }

                if self.lastVideoPTS.isValid && CMTimeCompare(adjustedPTS, self.lastVideoPTS) <= 0 {
                    return
                }

                if !self.isWritingSessionStarted {
                    writer.startSession(atSourceTime: adjustedPTS)
                    self.sessionStartPTS = adjustedPTS
                    self.isWritingSessionStarted = true
                }

                guard vInput.isReadyForMoreMediaData else { return }
                guard let retimed = self.retimeSampleBuffer(sampleBuffer, newPTS: adjustedPTS) else { return }

                if vInput.append(retimed) {
                    self.lastVideoPTS = adjustedPTS
                } else {
                    self.checkWriterFailureLocked(writer)
                }
            }

        case .audio:
            guard isSystemAudioEnabled else { return }

            let level = AudioMeterUtility.normalizedLevel(from: sampleBuffer)
            DispatchQueue.main.async { [weak self] in
                self?.onSystemAudioLevel?(self?.isPaused == true ? 0 : level)
            }

            writerQueue.async { [weak self] in
                guard let self = self,
                      self.isRecording,
                      !self.isPaused,
                      self.isWritingSessionStarted,
                      let writer = self.assetWriter,
                      writer.status == .writing,
                      let sysInput = self.systemAudioInput,
                      sysInput.isReadyForMoreMediaData else {
                    return
                }

                let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                let adjustedPTS = CMTimeSubtract(rawPTS, self.totalPausedDuration)
                guard adjustedPTS.isValid,
                      CMTimeCompare(adjustedPTS, self.sessionStartPTS) >= 0 else {
                    return
                }
                if self.lastSystemAudioPTS.isValid && CMTimeCompare(adjustedPTS, self.lastSystemAudioPTS) <= 0 {
                    return
                }

                guard let retimed = self.retimeSampleBuffer(sampleBuffer, newPTS: adjustedPTS) else { return }
                if sysInput.append(retimed) {
                    self.lastSystemAudioPTS = adjustedPTS
                } else {
                    self.checkWriterFailureLocked(writer)
                }
            }

        @unknown default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.onStreamInterrupted?("录屏流异常中断：\(error.localizedDescription)")
        }
    }

    private func retimeSampleBuffer(_ sampleBuffer: CMSampleBuffer, newPTS: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard count > 0 else { return sampleBuffer }

        var timingInfo = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &timingInfo, entriesNeededOut: &count)

        let originalPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let shift = CMTimeSubtract(newPTS, originalPTS)

        for i in 0..<count {
            if timingInfo[i].presentationTimeStamp.isValid {
                timingInfo[i].presentationTimeStamp = CMTimeAdd(timingInfo[i].presentationTimeStamp, shift)
            }
            if timingInfo[i].decodeTimeStamp.isValid {
                timingInfo[i].decodeTimeStamp = CMTimeAdd(timingInfo[i].decodeTimeStamp, shift)
            }
        }

        var adjustedBuffer: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: count,
            sampleTimingArray: &timingInfo,
            sampleBufferOut: &adjustedBuffer
        )
        return (status == noErr) ? adjustedBuffer : nil
    }
}
