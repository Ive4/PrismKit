// SPDX-License-Identifier: MIT

import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

final class VoiceAudioCapture: @unchecked Sendable {
    static let targetSampleRate: Double = 16_000
    /// 最多缓冲 5 分钟（16kHz 单声道 Float32）
    static let maxBufferedSamples = 16_000 * 300

    private var engine: AVAudioEngine?
    private let stateLock = NSLock()
    private var samples16k: [Float] = []
    private var smoothedLevel: Float = 0
    private var isRunning = false
    private var converter: AVAudioConverter?
    private var converterSourceFormat: AVAudioFormat?
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: targetSampleRate,
        channels: 1,
        interleaved: false
    )!

    var onRawBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onPCM16kChunk: (([Float]) -> Void)?
    var onLevelChanged: ((Float) -> Void)?

    /// 解析录音输入设备 ID；返回 `nil` 表示保持系统默认输入。
    static func resolveInputDeviceID(
        preferredUID: String,
        devices: [AudioInputDevice],
        defaultDeviceID: AudioDeviceID?
    ) -> AudioDeviceID? {
        let trimmed = preferredUID.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == VoiceInputConfig.systemDefaultMicrophoneSentinel {
            return nil
        }
        if !trimmed.isEmpty {
            return devices.first(where: { $0.id == trimmed })?.deviceID
        }
        // 默认自动模式：仅当系统默认输入为蓝牙设备（如 AirPods）时切到内置或非蓝牙麦克风，避免触发低音质 HFP 通话模式。
        guard let defaultDeviceID,
              let current = devices.first(where: { $0.deviceID == defaultDeviceID }),
              current.isBluetooth else {
            return nil
        }
        return devices.first(where: { $0.isBuiltIn })?.deviceID
            ?? devices.first(where: { !$0.isBluetooth })?.deviceID
    }

    func start(
        preferredInputDeviceUID: String = "",
        devices: [AudioInputDevice] = [],
        defaultDeviceID: AudioDeviceID? = nil
    ) throws {
        stateLock.lock()
        if isRunning {
            stateLock.unlock()
            return
        }
        samples16k.removeAll(keepingCapacity: true)
        smoothedLevel = 0
        converter = nil
        converterSourceFormat = nil
        stateLock.unlock()

        // 每次录音重建 AVAudioEngine，避免设备切换后的旧采样率缓存与释放蓝牙 HFP 不及时。
        let newEngine = AVAudioEngine()
        let inputNode = newEngine.inputNode

        if let targetDeviceID = Self.resolveInputDeviceID(
            preferredUID: preferredInputDeviceUID,
            devices: devices,
            defaultDeviceID: defaultDeviceID
        ), let audioUnit = inputNode.audioUnit {
            var mutableID = targetDeviceID
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &mutableID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            if status != noErr {
                Log.voice.warning("Failed to bind preferred input device (\(targetDeviceID, privacy: .public)), status=\(status, privacy: .public); falling back to default")
            }
        }

        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw VoiceASRError.noMicrophoneInput
        }

        inputNode.removeTap(onBus: 0)
        let formatCopy = inputFormat
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: formatCopy) { [weak self] buffer, _ in
            self?.handleTapBuffer(buffer)
        }

        newEngine.prepare()
        do {
            try newEngine.start()
            stateLock.lock()
            engine = newEngine
            isRunning = true
            stateLock.unlock()
        } catch {
            inputNode.removeTap(onBus: 0)
            throw VoiceASRError.audioCaptureFailed(error.localizedDescription)
        }
    }

    func stop() -> [Float] {
        stateLock.lock()
        let wasRunning = isRunning
        let activeEngine = engine
        isRunning = false
        engine = nil
        let captured = samples16k
        samples16k.removeAll(keepingCapacity: false)
        smoothedLevel = 0
        converter = nil
        converterSourceFormat = nil
        stateLock.unlock()

        if wasRunning, let activeEngine {
            activeEngine.inputNode.removeTap(onBus: 0)
            activeEngine.stop()
        }
        return captured
    }

    func cancel() {
        _ = stop()
    }

    var currentBufferedSamples: [Float] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return samples16k
    }

    var currentLevel: Float {
        stateLock.lock()
        defer { stateLock.unlock() }
        return smoothedLevel
    }

    private func handleTapBuffer(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        onRawBuffer?(buffer)

        let mono16k = convertTo16kMono(buffer)
        guard !mono16k.isEmpty else { return }

        var sumSquares: Float = 0
        for sample in mono16k {
            sumSquares += sample * sample
        }
        let rms = (sumSquares / Float(mono16k.count)).squareRoot()
        let normalized = min(1, max(0, rms * 5.0))

        let levelToEmit: Float
        stateLock.lock()
        guard isRunning else {
            stateLock.unlock()
            return
        }
        smoothedLevel = smoothedLevel * 0.65 + normalized * 0.35
        levelToEmit = smoothedLevel
        let remaining = Self.maxBufferedSamples - samples16k.count
        if remaining > 0 {
            if mono16k.count <= remaining {
                samples16k.append(contentsOf: mono16k)
            } else {
                samples16k.append(contentsOf: mono16k.prefix(remaining))
            }
        }
        stateLock.unlock()

        onPCM16kChunk?(mono16k)
        onLevelChanged?(levelToEmit)
    }

    private func convertTo16kMono(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let srcFormat = buffer.format
        if srcFormat.sampleRate == Self.targetSampleRate,
           srcFormat.channelCount == 1,
           srcFormat.commonFormat == .pcmFormatFloat32,
           let channel = buffer.floatChannelData?[0] {
            return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }

        stateLock.lock()
        let activeConverter: AVAudioConverter?
        if let existing = converter,
           let existingFormat = converterSourceFormat,
           existingFormat == srcFormat {
            activeConverter = existing
        } else {
            let created = AVAudioConverter(from: srcFormat, to: targetFormat)
            converter = created
            converterSourceFormat = srcFormat
            activeConverter = created
        }
        stateLock.unlock()

        guard let activeConverter else { return [] }
        let ratio = Self.targetSampleRate / srcFormat.sampleRate
        let outFrames = AVAudioFrameCount(max(1, ceil(Double(buffer.frameLength) * ratio) + 16))
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrames) else {
            return []
        }

        var consumed = false
        var convertError: NSError?
        let status = activeConverter.convert(to: outputBuffer, error: &convertError) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, convertError == nil,
              outputBuffer.frameLength > 0,
              let channel = outputBuffer.floatChannelData?[0] else {
            return []
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(outputBuffer.frameLength)))
    }
}

enum VoiceWAVCodec {
    static func write16kMonoWAV(samples: [Float], to url: URL, sampleRate: Int32 = 16_000) throws {
        let numSamples = samples.count
        let dataByteCount = UInt32(numSamples * 2)
        let riffSize = UInt32(36) + dataByteCount
        var data = Data(capacity: 44 + numSamples * 2)

        func appendASCII(_ s: String) { data.append(contentsOf: s.utf8) }
        func appendUInt32LE(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendUInt16LE(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        appendASCII("RIFF")
        appendUInt32LE(riffSize)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendUInt32LE(16)
        appendUInt16LE(1) // PCM
        appendUInt16LE(1) // mono
        appendUInt32LE(UInt32(sampleRate))
        appendUInt32LE(UInt32(sampleRate * 2))
        appendUInt16LE(2)
        appendUInt16LE(16)
        appendASCII("data")
        appendUInt32LE(dataByteCount)

        for sample in samples {
            let clamped = max(-1.0 as Float, min(1.0 as Float, sample.isFinite ? sample : 0))
            let intSample = Int16((clamped * Float(Int16.max)).rounded())
            var le = intSample.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    static func readMonoFloatSamples(from url: URL) throws -> (sampleRate: Int32, samples: [Float]) {
        let data = try Data(contentsOf: url)
        guard data.count >= 44 else {
            throw VoiceASRError.invalidAudioFile(url.lastPathComponent)
        }
        func ascii(_ offset: Int, _ len: Int) -> String {
            String(decoding: data[offset ..< offset + len], as: UTF8.self)
        }
        func u16(_ offset: Int) -> UInt16 {
            let b0 = UInt16(data[offset])
            let b1 = UInt16(data[offset + 1]) << 8
            return b0 | b1
        }
        func u32(_ offset: Int) -> UInt32 {
            let b0 = UInt32(data[offset])
            let b1 = UInt32(data[offset + 1]) << 8
            let b2 = UInt32(data[offset + 2]) << 16
            let b3 = UInt32(data[offset + 3]) << 24
            return b0 | b1 | b2 | b3
        }

        guard ascii(0, 4) == "RIFF", ascii(8, 4) == "WAVE" else {
            throw VoiceASRError.invalidAudioFile(url.lastPathComponent)
        }

        var cursor = 12
        var audioFormat: UInt16 = 0
        var channels: Int = 0
        var sampleRate: Int32 = 0
        var bitsPerSample: UInt16 = 0
        var pcmRange: Range<Int>?

        while cursor + 8 <= data.count {
            let chunkID = ascii(cursor, 4)
            let chunkSize = Int(u32(cursor + 4))
            let bodyStart = cursor + 8
            let bodyEnd = min(data.count, bodyStart + chunkSize)
            if chunkID == "fmt ", bodyEnd - bodyStart >= 16 {
                audioFormat = u16(bodyStart)
                channels = max(1, Int(u16(bodyStart + 2)))
                sampleRate = Int32(u32(bodyStart + 4))
                bitsPerSample = u16(bodyStart + 14)
            } else if chunkID == "data" {
                pcmRange = bodyStart ..< bodyEnd
            }
            cursor = bodyStart + chunkSize + (chunkSize & 1)
        }

        guard let pcmRange, sampleRate > 0 else {
            throw VoiceASRError.invalidAudioFile(url.lastPathComponent)
        }

        let bytes = Array(data[pcmRange])
        if audioFormat == 1, bitsPerSample == 16 {
            let frameStride = channels * 2
            let frameCount = bytes.count / frameStride
            var out: [Float] = []
            out.reserveCapacity(frameCount)
            for f in 0 ..< frameCount {
                var sum: Float = 0
                for c in 0 ..< channels {
                    let off = f * frameStride + c * 2
                    let raw = Int16(bitPattern: UInt16(bytes[off]) | (UInt16(bytes[off + 1]) << 8))
                    sum += Float(raw) / 32768.0
                }
                out.append(sum / Float(channels))
            }
            return (sampleRate, out)
        } else if audioFormat == 3, bitsPerSample == 32 {
            let frameStride = channels * 4
            let frameCount = bytes.count / frameStride
            var out: [Float] = []
            out.reserveCapacity(frameCount)
            for f in 0 ..< frameCount {
                var sum: Float = 0
                for c in 0 ..< channels {
                    let off = f * frameStride + c * 4
                    let bits = UInt32(bytes[off])
                        | (UInt32(bytes[off + 1]) << 8)
                        | (UInt32(bytes[off + 2]) << 16)
                        | (UInt32(bytes[off + 3]) << 24)
                    sum += Float(bitPattern: bits)
                }
                out.append(sum / Float(channels))
            }
            return (sampleRate, out)
        }

        throw VoiceASRError.invalidAudioFile(url.lastPathComponent)
    }
}
