import Foundation
import AVFoundation
import CoreMedia
import Accelerate

enum AudioMeterUtility {
    /// Computes a normalized audio level in 0.0...1.0 from an uncompressed LPCM CMSampleBuffer.
    /// Vectorized with Accelerate (vDSP) across all channels/buffers; supports Float32, Int16, and Int24 LPCM.
    static func normalizedLevel(from sampleBuffer: CMSampleBuffer) -> Float {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return 0
        }
        let asbd = asbdPtr.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM else { return 0 }

        var bufferListSizeNeeded: Int = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &bufferListSizeNeeded,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: nil
        )
        guard bufferListSizeNeeded > 0 else { return 0 }

        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: bufferListSizeNeeded,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }

        let audioBufferListPtr = rawPtr.bindMemory(to: AudioBufferList.self, capacity: 1)
        var blockBuffer: CMBlockBuffer?

        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: audioBufferListPtr,
            bufferListSize: bufferListSizeNeeded,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return 0 }

        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferListPtr)
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let bits = asbd.mBitsPerChannel
        var maxRMS: Float = 0

        for buffer in buffers {
            guard let data = buffer.mData else { continue }
            let byteCount = Int(buffer.mDataByteSize)
            guard byteCount > 0 else { continue }

            var rms: Float = 0
            if isFloat && bits == 32 {
                let count = byteCount / MemoryLayout<Float>.size
                guard count > 0 else { continue }
                let ptr = data.assumingMemoryBound(to: Float.self)
                vDSP_rmsqv(ptr, 1, &rms, vDSP_Length(count))
            } else if !isFloat && bits == 16 {
                let count = byteCount / MemoryLayout<Int16>.size
                guard count > 0 else { continue }
                let ptr = data.assumingMemoryBound(to: Int16.self)
                var floats = [Float](repeating: 0, count: count)
                vDSP_vflt16(ptr, 1, &floats, 1, vDSP_Length(count))
                var scale = Float(1.0 / 32768.0)
                vDSP_vsmul(floats, 1, &scale, &floats, 1, vDSP_Length(count))
                vDSP_rmsqv(floats, 1, &rms, vDSP_Length(count))
            } else if !isFloat && bits == 24 {
                let count = byteCount / 3
                guard count > 0 else { continue }
                let bytes = data.assumingMemoryBound(to: UInt8.self)
                var floats = [Float](repeating: 0, count: count)
                let invMax: Float = 1.0 / 8_388_608.0
                for i in 0..<count {
                    let b0 = Int32(bytes[i * 3])
                    let b1 = Int32(bytes[i * 3 + 1]) << 8
                    let b2 = Int32(Int8(bitPattern: bytes[i * 3 + 2])) << 16
                    floats[i] = Float(b0 | b1 | b2) * invMax
                }
                vDSP_rmsqv(floats, 1, &rms, vDSP_Length(count))
            } else if !isFloat && bits == 32 {
                let count = byteCount / MemoryLayout<Int32>.size
                guard count > 0 else { continue }
                let ptr = data.assumingMemoryBound(to: Int32.self)
                var floats = [Float](repeating: 0, count: count)
                vDSP_vflt32(ptr, 1, &floats, 1, vDSP_Length(count))
                var scale = Float(1.0 / 2_147_483_648.0)
                vDSP_vsmul(floats, 1, &scale, &floats, 1, vDSP_Length(count))
                vDSP_rmsqv(floats, 1, &rms, vDSP_Length(count))
            }
            if rms > maxRMS { maxRMS = rms }
        }

        // Convert RMS to decibels (-55 dB ... 0 dB) and normalize to 0...1
        let db = 20.0 * log10(max(maxRMS, 1e-6))
        let minDb: Float = -55.0
        let clamped = max(minDb, min(0.0, db))
        return (clamped - minDb) / (-minDb)
    }
}

/// Continuously monitors the selected microphone for live audio level metering
/// and forwards CMSampleBuffers + synchronizationClock to ScreenRecorderEngine.
final class MicrophoneMonitor: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.maclip.mic.queue", qos: .userInteractive)
    private var currentDeviceID: String?

    var onLevelUpdate: ((Float) -> Void)?
    var onAudioSampleBuffer: ((CMSampleBuffer, CMClock?) -> Void)?

    func configure(deviceID: String?) {
        queue.async { [weak self] in
            guard let self = self else { return }
            if self.currentDeviceID == deviceID && self.session.isRunning {
                return
            }
            self.currentDeviceID = deviceID

            if self.session.isRunning {
                self.session.stopRunning()
            }

            self.session.beginConfiguration()
            self.session.inputs.forEach { self.session.removeInput($0) }
            self.session.outputs.forEach { self.session.removeOutput($0) }

            guard let deviceID = deviceID,
                  let device = AVCaptureDevice(uniqueID: deviceID),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.onLevelUpdate?(0) }
                return
            }

            self.session.addInput(input)

            let output = AVCaptureAudioDataOutput()
            output.setSampleBufferDelegate(self, queue: self.queue)
            if self.session.canAddOutput(output) {
                self.session.addOutput(output)
            }

            self.session.commitConfiguration()
            self.session.startRunning()
        }
    }

    func setLowPowerStandby(_ standby: Bool) {
        queue.async { [weak self] in
            guard let self = self else { return }
            if standby {
                if self.session.isRunning {
                    self.session.stopRunning()
                }
                DispatchQueue.main.async { self.onLevelUpdate?(0) }
            } else if self.currentDeviceID != nil && !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.session.stopRunning()
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let level = AudioMeterUtility.normalizedLevel(from: sampleBuffer)
        DispatchQueue.main.async { [weak self] in
            self?.onLevelUpdate?(level)
        }
        onAudioSampleBuffer?(sampleBuffer, session.synchronizationClock)
    }
}
