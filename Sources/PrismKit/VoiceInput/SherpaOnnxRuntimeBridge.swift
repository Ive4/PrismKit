// SPDX-License-Identifier: MIT

import CryptoKit
import CSherpaOnnxABI
import Darwin
import Foundation

// MARK: - 共享协议类型（主进程与 --voice-worker 子进程共用）

struct VoiceRuntimeProbeResult: Codable, Equatable, Sendable {
    var ok: Bool
    var runtimeDir: String
    var version: String
    var abiCompatible: Bool
    var hasVAD: Bool
    var isManaged: Bool
    var error: String?

    init(
        ok: Bool,
        runtimeDir: String,
        version: String = "",
        abiCompatible: Bool = false,
        hasVAD: Bool = false,
        isManaged: Bool = false,
        error: String? = nil
    ) {
        self.ok = ok
        self.runtimeDir = runtimeDir
        self.version = version
        self.abiCompatible = abiCompatible
        self.hasVAD = hasVAD
        self.isManaged = isManaged
        self.error = error
    }
}

enum VoicePCMCodec {
    static func encodePCMInt16Base64(_ samples: [Float]) -> String {
        guard !samples.isEmpty else { return "" }
        var bytes = [UInt8](repeating: 0, count: samples.count * 2)
        for i in 0 ..< samples.count {
            let s = samples[i]
            let clamped = s.isFinite ? max(-1.0 as Float, min(1.0 as Float, s)) : 0
            let intSample = Int16((clamped * Float(Int16.max)).rounded())
            let bits = UInt16(bitPattern: intSample)
            bytes[i * 2] = UInt8(bits & 0xFF)
            bytes[i * 2 + 1] = UInt8(bits >> 8)
        }
        return Data(bytes).base64EncodedString()
    }

    static func decodePCMInt16Base64(_ base64: String) -> [Float] {
        guard !base64.isEmpty,
              let data = Data(base64Encoded: base64),
              data.count >= 2 else {
            return []
        }
        let count = data.count / 2
        var samples = [Float]()
        samples.reserveCapacity(count)
        data.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for i in 0 ..< count {
                let lo = UInt16(ptr[i * 2])
                let hi = UInt16(ptr[i * 2 + 1]) << 8
                let intSample = Int16(bitPattern: lo | hi)
                samples.append(Float(intSample) / 32768.0)
            }
        }
        return samples
    }
}

struct VoiceWorkerRequest: Codable, Sendable {
    var op: String
    var runtimeDir: String?
    var architecture: VoiceONNXArchitecture?
    var files: VoiceONNXModelFiles?
    var wavPath: String?
    var pcmInt16Base64: String?
    var sampleRate: Int32?
    var language: String?
    var numThreads: Int?
    var useVAD: Bool?

    init(
        op: String,
        runtimeDir: String? = nil,
        architecture: VoiceONNXArchitecture? = nil,
        files: VoiceONNXModelFiles? = nil,
        wavPath: String? = nil,
        pcmInt16Base64: String? = nil,
        sampleRate: Int32? = nil,
        language: String? = nil,
        numThreads: Int? = nil,
        useVAD: Bool? = nil
    ) {
        self.op = op
        self.runtimeDir = runtimeDir
        self.architecture = architecture
        self.files = files
        self.wavPath = wavPath
        self.pcmInt16Base64 = pcmInt16Base64
        self.sampleRate = sampleRate
        self.language = language
        self.numThreads = numThreads
        self.useVAD = useVAD
    }
}

struct VoiceWorkerResponse: Codable, Sendable {
    var ok: Bool
    var text: String?
    var version: String?
    var error: String?
    var hasSpeech: Bool?
    var speechEnded: Bool?
    var vadUsed: Bool?
}

struct VoicePCMTranscribeResult: Sendable {
    let text: String
    let hasSpeech: Bool?
    let speechEnded: Bool?
    let vadUsed: Bool
}

// MARK: - 隔离子进程实现（仅在此处允许 dlopen 外部动态库）

enum VoiceWorkerCLI {
    static let workerArgument = "--voice-worker"
    static let probeArgument = "--probe-runtime"
    static let idleTimeoutArgument = "--idle-timeout"
    static let supportedABIVersions: Set<String> = ["2.0.3", "2.0.4"]

    static func run(arguments: [String]) -> Never {
        if let probeIdx = arguments.firstIndex(of: probeArgument), probeIdx + 1 < arguments.count {
            let dir = arguments[probeIdx + 1]
            let result = probeRuntime(at: dir)
            writeJSONLine(result, to: STDOUT_FILENO)
            exit(result.ok ? 0 : 1)
        }

        var idleTimeout: TimeInterval = 300
        if let timeoutIdx = arguments.firstIndex(of: idleTimeoutArgument), timeoutIdx + 1 < arguments.count,
           let parsed = TimeInterval(arguments[timeoutIdx + 1]) {
            idleTimeout = min(max(parsed, 10), 3600)
        }

        let engine = IsolatedSherpaEngine()
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        let decoder = JSONDecoder()

        while true {
            guard let line = readLine(fd: STDIN_FILENO, buffer: &buffer, chunk: &chunk, timeoutMs: Int(idleTimeout * 1000)) else {
                engine.unload()
                exit(0)
            }
            guard !line.isEmpty else { continue }
            guard let request = try? decoder.decode(VoiceWorkerRequest.self, from: line) else {
                writeJSONLine(VoiceWorkerResponse(ok: false, error: "Invalid request JSON"), to: STDOUT_FILENO)
                continue
            }

            switch request.op {
            case "ping":
                writeJSONLine(VoiceWorkerResponse(ok: true, version: engine.loadedVersion), to: STDOUT_FILENO)
            case "unload":
                engine.unload()
                writeJSONLine(VoiceWorkerResponse(ok: true), to: STDOUT_FILENO)
            case "shutdown":
                engine.unload()
                writeJSONLine(VoiceWorkerResponse(ok: true), to: STDOUT_FILENO)
                exit(0)
            case "transcribe_wav", "transcribe_streaming_wav":
                let response = engine.transcribe(request: request)
                writeJSONLine(response, to: STDOUT_FILENO)
            case "warmup":
                writeJSONLine(engine.warmup(request: request), to: STDOUT_FILENO)
            case "transcribe_pcm":
                writeJSONLine(engine.transcribePCM(request: request), to: STDOUT_FILENO)
            case "stream_start":
                writeJSONLine(engine.streamStart(request: request), to: STDOUT_FILENO)
            case "stream_chunk":
                writeJSONLine(engine.streamChunk(request: request), to: STDOUT_FILENO)
            case "stream_finish":
                writeJSONLine(engine.streamFinish(request: request), to: STDOUT_FILENO)
            case "stream_cancel":
                writeJSONLine(engine.streamCancel(), to: STDOUT_FILENO)
            default:
                writeJSONLine(VoiceWorkerResponse(ok: false, error: "Unsupported op: \(request.op)"), to: STDOUT_FILENO)
            }
        }
    }

    static func probeRuntime(at dirPath: String) -> VoiceRuntimeProbeResult {
        let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
        let cAPIURL = dirURL.appendingPathComponent("libsherpa-onnx-c-api.dylib")
        guard FileManager.default.fileExists(atPath: cAPIURL.path) else {
            return VoiceRuntimeProbeResult(
                ok: false,
                runtimeDir: dirPath,
                error: "Missing libsherpa-onnx-c-api.dylib"
            )
        }

        do {
            let api = try SherpaDynamicAPI.load(from: dirURL)
            let version = api.versionString
            let compatible = supportedABIVersions.contains(version)
            let hasVAD = FileManager.default.fileExists(atPath: dirURL.appendingPathComponent("silero_vad_v5.onnx").path)
                || FileManager.default.fileExists(atPath: dirURL.appendingPathComponent("silero_vad.onnx").path)
            return VoiceRuntimeProbeResult(
                ok: compatible,
                runtimeDir: dirPath,
                version: version,
                abiCompatible: compatible,
                hasVAD: hasVAD,
                error: compatible ? nil : "Unsupported sherpa-onnx ABI version: \(version)"
            )
        } catch {
            return VoiceRuntimeProbeResult(
                ok: false,
                runtimeDir: dirPath,
                error: error.localizedDescription
            )
        }
    }

    private static func readLine(fd: Int32, buffer: inout Data, chunk: inout [UInt8], timeoutMs: Int) -> Data? {
        let deadline = ProcessInfo.processInfo.systemUptime + Double(timeoutMs) / 1000.0
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex ..< nl])
                buffer.removeSubrange(buffer.startIndex ... nl)
                return line
            }
            let remainingMs = Int32(max(0, ((deadline - ProcessInfo.processInfo.systemUptime) * 1000).rounded(.up)))
            if remainingMs <= 0 { return nil }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0)
            let ready = poll(&pfd, 1, remainingMs)
            if ready < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if ready == 0 { return nil }
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count > 0 {
                buffer.append(contentsOf: chunk[0 ..< count])
            } else if count == 0 {
                if !buffer.isEmpty {
                    let line = buffer
                    buffer.removeAll(keepingCapacity: false)
                    return line
                }
                return nil
            } else if errno != EINTR {
                return nil
            }
        }
    }

    private static func writeJSONLine<T: Encodable>(_ value: T, to fd: Int32) {
        guard var data = try? JSONEncoder().encode(value) else { return }
        data.append(0x0A)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < data.count {
                let n = Darwin.write(fd, base.advanced(by: written), data.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }
}

private final class CStringArena {
    private var pointers: [UnsafeMutablePointer<CChar>] = []

    func dup(_ string: String?) -> UnsafePointer<CChar>? {
        guard let string, !string.isEmpty else { return nil }
        guard let ptr = strdup(string) else { return nil }
        pointers.append(ptr)
        return UnsafePointer(ptr)
    }

    deinit {
        for ptr in pointers {
            free(ptr)
        }
    }
}

private final class SherpaDynamicAPI {
    typealias GetVersionFn = @convention(c) () -> UnsafePointer<CChar>?
    typealias CreateOfflineRecognizerFn = @convention(c) (UnsafeRawPointer) -> OpaquePointer?
    typealias DestroyOfflineRecognizerFn = @convention(c) (OpaquePointer) -> Void
    typealias CreateOfflineStreamFn = @convention(c) (OpaquePointer) -> OpaquePointer?
    typealias DestroyOfflineStreamFn = @convention(c) (OpaquePointer) -> Void
    typealias AcceptWaveformOfflineFn = @convention(c) (OpaquePointer, Int32, UnsafePointer<Float>, Int32) -> Void
    typealias DecodeOfflineStreamFn = @convention(c) (OpaquePointer, OpaquePointer) -> Void
    typealias GetOfflineStreamResultAsJsonFn = @convention(c) (OpaquePointer) -> UnsafePointer<CChar>?
    typealias DestroyOfflineStreamResultJsonFn = @convention(c) (UnsafePointer<CChar>) -> Void

    typealias CreateOnlineRecognizerFn = @convention(c) (UnsafeRawPointer) -> OpaquePointer?
    typealias DestroyOnlineRecognizerFn = @convention(c) (OpaquePointer) -> Void
    typealias CreateOnlineStreamFn = @convention(c) (OpaquePointer) -> OpaquePointer?
    typealias DestroyOnlineStreamFn = @convention(c) (OpaquePointer) -> Void
    typealias OnlineAcceptWaveformFn = @convention(c) (OpaquePointer, Int32, UnsafePointer<Float>, Int32) -> Void
    typealias OnlineInputFinishedFn = @convention(c) (OpaquePointer) -> Void
    typealias IsOnlineStreamReadyFn = @convention(c) (OpaquePointer, OpaquePointer) -> Int32
    typealias DecodeOnlineStreamFn = @convention(c) (OpaquePointer, OpaquePointer) -> Void
    typealias GetOnlineStreamResultAsJsonFn = @convention(c) (OpaquePointer, OpaquePointer) -> UnsafePointer<CChar>?
    typealias DestroyOnlineStreamResultJsonFn = @convention(c) (UnsafePointer<CChar>) -> Void

    typealias CreateVADFn = @convention(c) (UnsafeRawPointer, Float) -> OpaquePointer?
    typealias DestroyVADFn = @convention(c) (OpaquePointer) -> Void
    typealias VADAcceptWaveformFn = @convention(c) (OpaquePointer, UnsafePointer<Float>, Int32) -> Void
    typealias VADEmptyFn = @convention(c) (OpaquePointer) -> Int32
    typealias VADDetectedFn = @convention(c) (OpaquePointer) -> Int32
    typealias VADFrontFn = @convention(c) (OpaquePointer) -> UnsafePointer<PrismSherpaSpeechSegment>?
    typealias VADPopFn = @convention(c) (OpaquePointer) -> Void
    typealias VADFlushFn = @convention(c) (OpaquePointer) -> Void
    typealias VADResetFn = @convention(c) (OpaquePointer) -> Void
    typealias VADClearFn = @convention(c) (OpaquePointer) -> Void
    typealias DestroySpeechSegmentFn = @convention(c) (UnsafePointer<PrismSherpaSpeechSegment>) -> Void

    let runtimeDir: URL
    let handle: UnsafeMutableRawPointer
    let ortHandle: UnsafeMutableRawPointer?
    let versionString: String

    let getVersionStr: GetVersionFn
    let createOfflineRecognizer: CreateOfflineRecognizerFn
    let destroyOfflineRecognizer: DestroyOfflineRecognizerFn
    let createOfflineStream: CreateOfflineStreamFn
    let destroyOfflineStream: DestroyOfflineStreamFn
    let acceptWaveformOffline: AcceptWaveformOfflineFn
    let decodeOfflineStream: DecodeOfflineStreamFn
    let getOfflineStreamResultAsJson: GetOfflineStreamResultAsJsonFn
    let destroyOfflineStreamResultJson: DestroyOfflineStreamResultJsonFn

    let createOnlineRecognizer: CreateOnlineRecognizerFn
    let destroyOnlineRecognizer: DestroyOnlineRecognizerFn
    let createOnlineStream: CreateOnlineStreamFn
    let destroyOnlineStream: DestroyOnlineStreamFn
    let onlineAcceptWaveform: OnlineAcceptWaveformFn
    let onlineInputFinished: OnlineInputFinishedFn
    let isOnlineStreamReady: IsOnlineStreamReadyFn
    let decodeOnlineStream: DecodeOnlineStreamFn
    let getOnlineStreamResultAsJson: GetOnlineStreamResultAsJsonFn
    let destroyOnlineStreamResultJson: DestroyOnlineStreamResultJsonFn

    let createVAD: CreateVADFn?
    let destroyVAD: DestroyVADFn?
    let vadAcceptWaveform: VADAcceptWaveformFn?
    let vadEmpty: VADEmptyFn?
    let vadDetected: VADDetectedFn?
    let vadFront: VADFrontFn?
    let vadPop: VADPopFn?
    let vadFlush: VADFlushFn?
    let vadReset: VADResetFn?
    let vadClear: VADClearFn?
    let destroySpeechSegment: DestroySpeechSegmentFn?

    static func load(from dirURL: URL) throws -> SherpaDynamicAPI {
        let ortURL = dirURL.appendingPathComponent("libonnxruntime.dylib")
        var ortHandle: UnsafeMutableRawPointer?
        if FileManager.default.fileExists(atPath: ortURL.path) {
            ortHandle = dlopen(ortURL.path, RTLD_NOW | RTLD_LOCAL)
        }
        let cAPIPath = dirURL.appendingPathComponent("libsherpa-onnx-c-api.dylib").path
        guard let handle = dlopen(cAPIPath, RTLD_NOW | RTLD_LOCAL) else {
            let reason = dlerror().map { String(cString: $0) } ?? "dlopen failed"
            throw NSError(domain: "PrismSherpa", code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
        }

        func req<T>(_ name: String, as type: T.Type) throws -> T {
            guard let sym = dlsym(handle, name) else {
                throw NSError(domain: "PrismSherpa", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing symbol \(name)"])
            }
            return unsafeBitCast(sym, to: type)
        }
        func opt<T>(_ name: String, as type: T.Type) -> T? {
            guard let sym = dlsym(handle, name) else { return nil }
            return unsafeBitCast(sym, to: type)
        }

        let getVer: GetVersionFn = try req("SherpaOnnxGetVersionStr", as: GetVersionFn.self)
        let version = getVer().map { String(cString: $0) } ?? ""
        return try SherpaDynamicAPI(
            runtimeDir: dirURL,
            handle: handle,
            ortHandle: ortHandle,
            versionString: version,
            getVersionStr: getVer,
            createOfflineRecognizer: req("SherpaOnnxCreateOfflineRecognizer", as: CreateOfflineRecognizerFn.self),
            destroyOfflineRecognizer: req("SherpaOnnxDestroyOfflineRecognizer", as: DestroyOfflineRecognizerFn.self),
            createOfflineStream: req("SherpaOnnxCreateOfflineStream", as: CreateOfflineStreamFn.self),
            destroyOfflineStream: req("SherpaOnnxDestroyOfflineStream", as: DestroyOfflineStreamFn.self),
            acceptWaveformOffline: req("SherpaOnnxAcceptWaveformOffline", as: AcceptWaveformOfflineFn.self),
            decodeOfflineStream: req("SherpaOnnxDecodeOfflineStream", as: DecodeOfflineStreamFn.self),
            getOfflineStreamResultAsJson: req("SherpaOnnxGetOfflineStreamResultAsJson", as: GetOfflineStreamResultAsJsonFn.self),
            destroyOfflineStreamResultJson: req("SherpaOnnxDestroyOfflineStreamResultJson", as: DestroyOfflineStreamResultJsonFn.self),
            createOnlineRecognizer: req("SherpaOnnxCreateOnlineRecognizer", as: CreateOnlineRecognizerFn.self),
            destroyOnlineRecognizer: req("SherpaOnnxDestroyOnlineRecognizer", as: DestroyOnlineRecognizerFn.self),
            createOnlineStream: req("SherpaOnnxCreateOnlineStream", as: CreateOnlineStreamFn.self),
            destroyOnlineStream: req("SherpaOnnxDestroyOnlineStream", as: DestroyOnlineStreamFn.self),
            onlineAcceptWaveform: req("SherpaOnnxOnlineStreamAcceptWaveform", as: OnlineAcceptWaveformFn.self),
            onlineInputFinished: req("SherpaOnnxOnlineStreamInputFinished", as: OnlineInputFinishedFn.self),
            isOnlineStreamReady: req("SherpaOnnxIsOnlineStreamReady", as: IsOnlineStreamReadyFn.self),
            decodeOnlineStream: req("SherpaOnnxDecodeOnlineStream", as: DecodeOnlineStreamFn.self),
            getOnlineStreamResultAsJson: req("SherpaOnnxGetOnlineStreamResultAsJson", as: GetOnlineStreamResultAsJsonFn.self),
            destroyOnlineStreamResultJson: req("SherpaOnnxDestroyOnlineStreamResultJson", as: DestroyOnlineStreamResultJsonFn.self),
            createVAD: opt("SherpaOnnxCreateVoiceActivityDetector", as: CreateVADFn.self),
            destroyVAD: opt("SherpaOnnxDestroyVoiceActivityDetector", as: DestroyVADFn.self),
            vadAcceptWaveform: opt("SherpaOnnxVoiceActivityDetectorAcceptWaveform", as: VADAcceptWaveformFn.self),
            vadEmpty: opt("SherpaOnnxVoiceActivityDetectorEmpty", as: VADEmptyFn.self),
            vadDetected: opt("SherpaOnnxVoiceActivityDetectorDetected", as: VADDetectedFn.self),
            vadFront: opt("SherpaOnnxVoiceActivityDetectorFront", as: VADFrontFn.self),
            vadPop: opt("SherpaOnnxVoiceActivityDetectorPop", as: VADPopFn.self),
            vadFlush: opt("SherpaOnnxVoiceActivityDetectorFlush", as: VADFlushFn.self),
            vadReset: opt("SherpaOnnxVoiceActivityDetectorReset", as: VADResetFn.self),
            vadClear: opt("SherpaOnnxVoiceActivityDetectorClear", as: VADClearFn.self),
            destroySpeechSegment: opt("SherpaOnnxDestroySpeechSegment", as: DestroySpeechSegmentFn.self)
        )
    }

    init(
        runtimeDir: URL,
        handle: UnsafeMutableRawPointer,
        ortHandle: UnsafeMutableRawPointer?,
        versionString: String,
        getVersionStr: GetVersionFn,
        createOfflineRecognizer: CreateOfflineRecognizerFn,
        destroyOfflineRecognizer: DestroyOfflineRecognizerFn,
        createOfflineStream: CreateOfflineStreamFn,
        destroyOfflineStream: DestroyOfflineStreamFn,
        acceptWaveformOffline: AcceptWaveformOfflineFn,
        decodeOfflineStream: DecodeOfflineStreamFn,
        getOfflineStreamResultAsJson: GetOfflineStreamResultAsJsonFn,
        destroyOfflineStreamResultJson: DestroyOfflineStreamResultJsonFn,
        createOnlineRecognizer: CreateOnlineRecognizerFn,
        destroyOnlineRecognizer: DestroyOnlineRecognizerFn,
        createOnlineStream: CreateOnlineStreamFn,
        destroyOnlineStream: DestroyOnlineStreamFn,
        onlineAcceptWaveform: OnlineAcceptWaveformFn,
        onlineInputFinished: OnlineInputFinishedFn,
        isOnlineStreamReady: IsOnlineStreamReadyFn,
        decodeOnlineStream: DecodeOnlineStreamFn,
        getOnlineStreamResultAsJson: GetOnlineStreamResultAsJsonFn,
        destroyOnlineStreamResultJson: DestroyOnlineStreamResultJsonFn,
        createVAD: CreateVADFn?,
        destroyVAD: DestroyVADFn?,
        vadAcceptWaveform: VADAcceptWaveformFn?,
        vadEmpty: VADEmptyFn?,
        vadDetected: VADDetectedFn?,
        vadFront: VADFrontFn?,
        vadPop: VADPopFn?,
        vadFlush: VADFlushFn?,
        vadReset: VADResetFn?,
        vadClear: VADClearFn?,
        destroySpeechSegment: DestroySpeechSegmentFn?
    ) {
        self.runtimeDir = runtimeDir
        self.handle = handle
        self.ortHandle = ortHandle
        self.versionString = versionString
        self.getVersionStr = getVersionStr
        self.createOfflineRecognizer = createOfflineRecognizer
        self.destroyOfflineRecognizer = destroyOfflineRecognizer
        self.createOfflineStream = createOfflineStream
        self.destroyOfflineStream = destroyOfflineStream
        self.acceptWaveformOffline = acceptWaveformOffline
        self.decodeOfflineStream = decodeOfflineStream
        self.getOfflineStreamResultAsJson = getOfflineStreamResultAsJson
        self.destroyOfflineStreamResultJson = destroyOfflineStreamResultJson
        self.createOnlineRecognizer = createOnlineRecognizer
        self.destroyOnlineRecognizer = destroyOnlineRecognizer
        self.createOnlineStream = createOnlineStream
        self.destroyOnlineStream = destroyOnlineStream
        self.onlineAcceptWaveform = onlineAcceptWaveform
        self.onlineInputFinished = onlineInputFinished
        self.isOnlineStreamReady = isOnlineStreamReady
        self.decodeOnlineStream = decodeOnlineStream
        self.getOnlineStreamResultAsJson = getOnlineStreamResultAsJson
        self.destroyOnlineStreamResultJson = destroyOnlineStreamResultJson
        self.createVAD = createVAD
        self.destroyVAD = destroyVAD
        self.vadAcceptWaveform = vadAcceptWaveform
        self.vadEmpty = vadEmpty
        self.vadDetected = vadDetected
        self.vadFront = vadFront
        self.vadPop = vadPop
        self.vadFlush = vadFlush
        self.vadReset = vadReset
        self.vadClear = vadClear
        self.destroySpeechSegment = destroySpeechSegment
    }
}

private final class IsolatedSherpaEngine {
    private var api: SherpaDynamicAPI?
    private var offlineRecognizer: OpaquePointer?
    private var onlineRecognizer: OpaquePointer?
    private var activeOnlineStream: OpaquePointer?
    private var activeOnlineSampleRate: Int32 = 16_000
    private var loadedModelKey: String?
    private var vadDetector: OpaquePointer?
    private var vadRuntimeDir: String?

    var loadedVersion: String? { api?.versionString }

    deinit {
        unload()
    }

    private func destroyActiveOnlineStream() {
        if let api, let stream = activeOnlineStream {
            api.destroyOnlineStream(stream)
        }
        activeOnlineStream = nil
    }

    private func destroyVAD() {
        if let api, let vad = vadDetector, let destroy = api.destroyVAD {
            destroy(vad)
        }
        vadDetector = nil
        vadRuntimeDir = nil
    }

    func unload() {
        destroyActiveOnlineStream()
        destroyVAD()
        if let api, let offline = offlineRecognizer {
            api.destroyOfflineRecognizer(offline)
        }
        offlineRecognizer = nil
        if let api, let online = onlineRecognizer {
            api.destroyOnlineRecognizer(online)
        }
        onlineRecognizer = nil
        loadedModelKey = nil
    }

    func warmup(request: VoiceWorkerRequest) -> VoiceWorkerResponse {
        guard let runtimeDir = request.runtimeDir,
              let architecture = request.architecture,
              let files = request.files else {
            return VoiceWorkerResponse(ok: false, error: "Missing required warmup arguments")
        }
        guard let activeAPI = ensureAPI(runtimeDir: runtimeDir) else {
            return VoiceWorkerResponse(ok: false, error: "Failed to load compatible sherpa-onnx runtime at \(runtimeDir)")
        }
        let lang = request.language ?? "auto"
        let threads = Int32(min(max(request.numThreads ?? 4, 1), 8))
        let modelKey = makeModelKey(runtimeDir: runtimeDir, architecture: architecture, files: files, language: lang)

        if architecture.isStreaming {
            guard ensureOnlineRecognizer(api: activeAPI, modelKey: modelKey, files: files, threads: threads) != nil else {
                return VoiceWorkerResponse(ok: false, error: "Failed to initialize streaming recognizer")
            }
        } else {
            guard ensureOfflineRecognizer(api: activeAPI, modelKey: modelKey, architecture: architecture, files: files, language: lang, threads: threads) != nil else {
                return VoiceWorkerResponse(ok: false, error: "Failed to initialize \(architecture.rawValue) recognizer")
            }
            _ = ensureVAD(api: activeAPI)
        }
        return VoiceWorkerResponse(ok: true, version: activeAPI.versionString)
    }

    func transcribePCM(request: VoiceWorkerRequest) -> VoiceWorkerResponse {
        guard let runtimeDir = request.runtimeDir,
              let architecture = request.architecture,
              let files = request.files,
              let base64 = request.pcmInt16Base64 else {
            return VoiceWorkerResponse(ok: false, error: "Missing required transcribe_pcm arguments")
        }
        guard let activeAPI = ensureAPI(runtimeDir: runtimeDir) else {
            return VoiceWorkerResponse(ok: false, error: "Failed to load compatible sherpa-onnx runtime at \(runtimeDir)")
        }
        let samples = VoicePCMCodec.decodePCMInt16Base64(base64)
        guard !samples.isEmpty else {
            return VoiceWorkerResponse(ok: true, text: "", version: activeAPI.versionString, hasSpeech: false, speechEnded: false, vadUsed: request.useVAD == true)
        }
        let sampleRate = request.sampleRate ?? 16_000
        let lang = request.language ?? "auto"
        let threads = Int32(min(max(request.numThreads ?? 4, 1), 8))
        let modelKey = makeModelKey(runtimeDir: runtimeDir, architecture: architecture, files: files, language: lang)

        if architecture.isStreaming {
            return transcribeOnline(api: activeAPI, modelKey: modelKey, files: files, audio: (sampleRate, samples), threads: threads)
        }

        if request.useVAD == true, sampleRate == 16_000,
           let vadResult = analyzeSpeechWithVAD(api: activeAPI, samples: samples) {
            if !vadResult.hasSpeech {
                return VoiceWorkerResponse(
                    ok: true,
                    text: "",
                    version: activeAPI.versionString,
                    hasSpeech: false,
                    speechEnded: false,
                    vadUsed: true
                )
            }
            var response = transcribeOffline(api: activeAPI, modelKey: modelKey, architecture: architecture, files: files, audio: (sampleRate, samples), language: lang, threads: threads)
            response.hasSpeech = true
            response.speechEnded = vadResult.speechEnded
            response.vadUsed = true
            return response
        }

        return transcribeOffline(api: activeAPI, modelKey: modelKey, architecture: architecture, files: files, audio: (sampleRate, samples), language: lang, threads: threads)
    }

    func streamStart(request: VoiceWorkerRequest) -> VoiceWorkerResponse {
        guard let runtimeDir = request.runtimeDir,
              let files = request.files else {
            return VoiceWorkerResponse(ok: false, error: "Missing required stream_start arguments")
        }
        guard let activeAPI = ensureAPI(runtimeDir: runtimeDir) else {
            return VoiceWorkerResponse(ok: false, error: "Failed to load compatible sherpa-onnx runtime at \(runtimeDir)")
        }
        let architecture = request.architecture ?? .zipformerStreaming
        let lang = request.language ?? "auto"
        let threads = Int32(min(max(request.numThreads ?? 4, 1), 8))
        let modelKey = makeModelKey(runtimeDir: runtimeDir, architecture: architecture, files: files, language: lang)
        guard let recognizer = ensureOnlineRecognizer(api: activeAPI, modelKey: modelKey, files: files, threads: threads) else {
            return VoiceWorkerResponse(ok: false, error: "Failed to initialize streaming recognizer")
        }
        destroyActiveOnlineStream()
        guard let stream = activeAPI.createOnlineStream(recognizer) else {
            return VoiceWorkerResponse(ok: false, error: "Failed to create online stream")
        }
        activeOnlineStream = stream
        activeOnlineSampleRate = request.sampleRate ?? 16_000
        return VoiceWorkerResponse(ok: true, text: "", version: activeAPI.versionString)
    }

    func streamChunk(request: VoiceWorkerRequest) -> VoiceWorkerResponse {
        guard let api, let recognizer = onlineRecognizer, let stream = activeOnlineStream else {
            return VoiceWorkerResponse(ok: false, error: "No active online stream")
        }
        let sampleRate = request.sampleRate ?? activeOnlineSampleRate
        if let base64 = request.pcmInt16Base64 {
            let samples = VoicePCMCodec.decodePCMInt16Base64(base64)
            if !samples.isEmpty {
                samples.withUnsafeBufferPointer { buf in
                    guard let base = buf.baseAddress else { return }
                    api.onlineAcceptWaveform(stream, sampleRate, base, Int32(buf.count))
                }
            }
        }
        while api.isOnlineStreamReady(recognizer, stream) != 0 {
            api.decodeOnlineStream(recognizer, stream)
        }
        var text = ""
        if let jsonPtr = api.getOnlineStreamResultAsJson(recognizer, stream) {
            let rawJson = String(cString: jsonPtr)
            api.destroyOnlineStreamResultJson(jsonPtr)
            text = Self.cleanRecognizedText(Self.extractTextFromJSON(rawJson))
        }
        return VoiceWorkerResponse(ok: true, text: text, version: api.versionString)
    }

    func streamFinish(request: VoiceWorkerRequest) -> VoiceWorkerResponse {
        guard let api, let recognizer = onlineRecognizer, let stream = activeOnlineStream else {
            return VoiceWorkerResponse(ok: false, error: "No active online stream")
        }
        defer { destroyActiveOnlineStream() }
        let sampleRate = request.sampleRate ?? activeOnlineSampleRate
        if let base64 = request.pcmInt16Base64 {
            let samples = VoicePCMCodec.decodePCMInt16Base64(base64)
            if !samples.isEmpty {
                samples.withUnsafeBufferPointer { buf in
                    guard let base = buf.baseAddress else { return }
                    api.onlineAcceptWaveform(stream, sampleRate, base, Int32(buf.count))
                }
            }
        }
        let tail = [Float](repeating: 0, count: Int(sampleRate / 2))
        tail.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            api.onlineAcceptWaveform(stream, sampleRate, base, Int32(buf.count))
        }
        api.onlineInputFinished(stream)
        while api.isOnlineStreamReady(recognizer, stream) != 0 {
            api.decodeOnlineStream(recognizer, stream)
        }
        var text = ""
        if let jsonPtr = api.getOnlineStreamResultAsJson(recognizer, stream) {
            let rawJson = String(cString: jsonPtr)
            api.destroyOnlineStreamResultJson(jsonPtr)
            text = Self.cleanRecognizedText(Self.extractTextFromJSON(rawJson))
        }
        return VoiceWorkerResponse(ok: true, text: text, version: api.versionString)
    }

    func streamCancel() -> VoiceWorkerResponse {
        destroyActiveOnlineStream()
        return VoiceWorkerResponse(ok: true, version: api?.versionString)
    }

    func transcribe(request: VoiceWorkerRequest) -> VoiceWorkerResponse {
        guard let runtimeDir = request.runtimeDir,
              let architecture = request.architecture,
              let files = request.files,
              let wavPath = request.wavPath else {
            return VoiceWorkerResponse(ok: false, error: "Missing required transcribe arguments")
        }

        guard let activeAPI = ensureAPI(runtimeDir: runtimeDir) else {
            return VoiceWorkerResponse(ok: false, error: "Failed to load compatible sherpa-onnx runtime at \(runtimeDir)")
        }

        let audio: (sampleRate: Int32, samples: [Float])
        do {
            audio = try VoiceWAVCodec.readMonoFloatSamples(from: URL(fileURLWithPath: wavPath))
        } catch {
            return VoiceWorkerResponse(ok: false, error: error.localizedDescription)
        }
        guard !audio.samples.isEmpty else {
            return VoiceWorkerResponse(ok: true, text: "", version: activeAPI.versionString)
        }

        let lang = request.language ?? "auto"
        let threads = Int32(min(max(request.numThreads ?? 4, 1), 8))
        let modelKey = makeModelKey(runtimeDir: runtimeDir, architecture: architecture, files: files, language: lang)

        if architecture.isStreaming {
            return transcribeOnline(api: activeAPI, modelKey: modelKey, files: files, audio: audio, threads: threads)
        }
        return transcribeOffline(api: activeAPI, modelKey: modelKey, architecture: architecture, files: files, audio: audio, language: lang, threads: threads)
    }

    private func makeModelKey(
        runtimeDir: String,
        architecture: VoiceONNXArchitecture,
        files: VoiceONNXModelFiles,
        language: String
    ) -> String {
        "\(runtimeDir)|\(architecture.rawValue)|\(files.model ?? "")|\(files.encoder ?? "")|\(files.decoder ?? "")|\(files.joiner ?? "")|\(files.tokens ?? "")|\(files.convFrontend ?? "")|\(files.tokenizer ?? "")|\(language)"
    }

    private func ensureOfflineRecognizer(
        api: SherpaDynamicAPI,
        modelKey: String,
        architecture: VoiceONNXArchitecture,
        files: VoiceONNXModelFiles,
        language: String,
        threads: Int32
    ) -> OpaquePointer? {
        if loadedModelKey != modelKey || offlineRecognizer == nil {
            unload()
            guard let created = createOfflineRecognizer(api: api, architecture: architecture, files: files, language: language, threads: threads) else {
                return nil
            }
            offlineRecognizer = created
            loadedModelKey = modelKey
        }
        return offlineRecognizer
    }

    private func ensureOnlineRecognizer(
        api: SherpaDynamicAPI,
        modelKey: String,
        files: VoiceONNXModelFiles,
        threads: Int32
    ) -> OpaquePointer? {
        if loadedModelKey != modelKey || onlineRecognizer == nil {
            unload()
            guard let created = createOnlineRecognizer(api: api, files: files, threads: threads) else {
                return nil
            }
            onlineRecognizer = created
            loadedModelKey = modelKey
        }
        return onlineRecognizer
    }

    private func ensureAPI(runtimeDir: String) -> SherpaDynamicAPI? {
        if let api, api.runtimeDir.path == runtimeDir {
            return api
        }
        unload()
        guard let loaded = try? SherpaDynamicAPI.load(from: URL(fileURLWithPath: runtimeDir, isDirectory: true)),
              VoiceWorkerCLI.supportedABIVersions.contains(loaded.versionString) else {
            return nil
        }
        self.api = loaded
        return loaded
    }

    private func transcribeOffline(
        api: SherpaDynamicAPI,
        modelKey: String,
        architecture: VoiceONNXArchitecture,
        files: VoiceONNXModelFiles,
        audio: (sampleRate: Int32, samples: [Float]),
        language: String,
        threads: Int32
    ) -> VoiceWorkerResponse {
        guard let recognizer = ensureOfflineRecognizer(
            api: api,
            modelKey: modelKey,
            architecture: architecture,
            files: files,
            language: language,
            threads: threads
        ) else {
            return VoiceWorkerResponse(ok: false, error: "Failed to initialize \(architecture.rawValue) recognizer")
        }

        let segments: [[Float]]
        let durationSec = Double(audio.samples.count) / Double(max(1, audio.sampleRate))
        if durationSec > 25.0, audio.sampleRate == 16_000, let vadSegments = segmentWithVADIfAvailable(api: api, samples: audio.samples), !vadSegments.isEmpty {
            segments = vadSegments
        } else {
            segments = [audio.samples]
        }

        var parts: [String] = []
        for segment in segments where !segment.isEmpty {
            guard let stream = api.createOfflineStream(recognizer) else { continue }
            defer { api.destroyOfflineStream(stream) }
            segment.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                api.acceptWaveformOffline(stream, audio.sampleRate, base, Int32(buf.count))
            }
            api.decodeOfflineStream(recognizer, stream)
            if let jsonPtr = api.getOfflineStreamResultAsJson(stream) {
                let rawJson = String(cString: jsonPtr)
                api.destroyOfflineStreamResultJson(jsonPtr)
                let cleaned = Self.cleanRecognizedText(Self.extractTextFromJSON(rawJson))
                if !cleaned.isEmpty {
                    parts.append(cleaned)
                }
            }
        }
        return VoiceWorkerResponse(ok: true, text: parts.joined(separator: " "), version: api.versionString)
    }

    private func transcribeOnline(
        api: SherpaDynamicAPI,
        modelKey: String,
        files: VoiceONNXModelFiles,
        audio: (sampleRate: Int32, samples: [Float]),
        threads: Int32
    ) -> VoiceWorkerResponse {
        guard let recognizer = ensureOnlineRecognizer(api: api, modelKey: modelKey, files: files, threads: threads) else {
            return VoiceWorkerResponse(ok: false, error: "Failed to initialize streaming recognizer")
        }
        guard let stream = api.createOnlineStream(recognizer) else {
            return VoiceWorkerResponse(ok: false, error: "Failed to create online stream")
        }
        defer { api.destroyOnlineStream(stream) }

        audio.samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            api.onlineAcceptWaveform(stream, audio.sampleRate, base, Int32(buf.count))
        }
        let tail = [Float](repeating: 0, count: Int(audio.sampleRate / 2))
        tail.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            api.onlineAcceptWaveform(stream, audio.sampleRate, base, Int32(buf.count))
        }
        api.onlineInputFinished(stream)
        while api.isOnlineStreamReady(recognizer, stream) != 0 {
            api.decodeOnlineStream(recognizer, stream)
        }
        var text = ""
        if let jsonPtr = api.getOnlineStreamResultAsJson(recognizer, stream) {
            let rawJson = String(cString: jsonPtr)
            api.destroyOnlineStreamResultJson(jsonPtr)
            text = Self.cleanRecognizedText(Self.extractTextFromJSON(rawJson))
        }
        return VoiceWorkerResponse(ok: true, text: text, version: api.versionString)
    }

    private func createOfflineRecognizer(
        api: SherpaDynamicAPI,
        architecture: VoiceONNXArchitecture,
        files: VoiceONNXModelFiles,
        language: String,
        threads: Int32
    ) -> OpaquePointer? {
        let arena = CStringArena()
        let isV204 = api.versionString == "2.0.4"
        let normalizedLang = normalizeLanguage(language)

        var modelV203 = PrismSherpaOfflineModelConfigV203()
        modelV203.tokens = arena.dup(files.tokens)
        modelV203.num_threads = threads
        modelV203.debug = 0
        modelV203.provider = arena.dup("cpu")
        if let hint = files.modelTypeHint {
            modelV203.model_type = arena.dup(hint)
        }

        switch architecture {
        case .senseVoice:
            modelV203.sense_voice.model = arena.dup(files.model)
            modelV203.sense_voice.language = arena.dup(normalizedLang)
            modelV203.sense_voice.use_itn = 1
        case .qwen3ASR:
            modelV203.qwen3_asr.conv_frontend = arena.dup(files.convFrontend)
            modelV203.qwen3_asr.encoder = arena.dup(files.encoder)
            modelV203.qwen3_asr.decoder = arena.dup(files.decoder)
            modelV203.qwen3_asr.tokenizer = arena.dup(files.tokenizer)
            modelV203.qwen3_asr.max_total_len = 512
            modelV203.qwen3_asr.max_new_tokens = 128
            modelV203.qwen3_asr.temperature = 0
            modelV203.qwen3_asr.top_p = 1
            modelV203.qwen3_asr.seed = 42
        case .fireRedAsrCtc:
            modelV203.fire_red_asr_ctc.model = arena.dup(files.model)
        case .fireRedAsrEncDec:
            modelV203.fire_red_asr.encoder = arena.dup(files.encoder)
            modelV203.fire_red_asr.decoder = arena.dup(files.decoder)
        case .whisper:
            modelV203.whisper.encoder = arena.dup(files.encoder)
            modelV203.whisper.decoder = arena.dup(files.decoder)
            modelV203.whisper.language = arena.dup(normalizedLang == "auto" ? "" : normalizedLang)
            modelV203.whisper.task = arena.dup("transcribe")
            modelV203.whisper.tail_paddings = -1
        case .nemoTransducer:
            modelV203.transducer.encoder = arena.dup(files.encoder)
            modelV203.transducer.decoder = arena.dup(files.decoder)
            modelV203.transducer.joiner = arena.dup(files.joiner)
            modelV203.model_type = arena.dup(files.modelTypeHint ?? "nemo_transducer")
        case .paraformer:
            modelV203.paraformer.model = arena.dup(files.model)
        case .zipformerStreaming, .unsupportedFormat:
            return nil
        }

        if isV204 {
            var config = PrismSherpaOfflineRecognizerConfigV204()
            config.feat_config.sample_rate = 16_000
            config.feat_config.feature_dim = 80
            config.model_config = copyModelConfigToV204(modelV203)
            config.decoding_method = arena.dup("greedy_search")
            config.max_active_paths = 4
            return withUnsafePointer(to: &config) { ptr in
                api.createOfflineRecognizer(UnsafeRawPointer(ptr))
            }
        } else {
            var config = PrismSherpaOfflineRecognizerConfigV203()
            config.feat_config.sample_rate = 16_000
            config.feat_config.feature_dim = 80
            config.model_config = modelV203
            config.decoding_method = arena.dup("greedy_search")
            config.max_active_paths = 4
            return withUnsafePointer(to: &config) { ptr in
                api.createOfflineRecognizer(UnsafeRawPointer(ptr))
            }
        }
    }

    private func createOnlineRecognizer(
        api: SherpaDynamicAPI,
        files: VoiceONNXModelFiles,
        threads: Int32
    ) -> OpaquePointer? {
        let arena = CStringArena()
        let isV204 = api.versionString == "2.0.4"

        var modelV203 = PrismSherpaOnlineModelConfigV203()
        modelV203.transducer.encoder = arena.dup(files.encoder)
        modelV203.transducer.decoder = arena.dup(files.decoder)
        modelV203.transducer.joiner = arena.dup(files.joiner)
        modelV203.tokens = arena.dup(files.tokens)
        modelV203.num_threads = threads
        modelV203.provider = arena.dup("cpu")
        modelV203.debug = 0

        if isV204 {
            var config = PrismSherpaOnlineRecognizerConfigV204()
            config.feat_config.sample_rate = 16_000
            config.feat_config.feature_dim = 80
            config.model_config.transducer = modelV203.transducer
            config.model_config.tokens = modelV203.tokens
            config.model_config.num_threads = modelV203.num_threads
            config.model_config.provider = modelV203.provider
            config.model_config.debug = modelV203.debug
            config.decoding_method = arena.dup("greedy_search")
            config.max_active_paths = 4
            return withUnsafePointer(to: &config) { ptr in
                api.createOnlineRecognizer(UnsafeRawPointer(ptr))
            }
        } else {
            var config = PrismSherpaOnlineRecognizerConfigV203()
            config.feat_config.sample_rate = 16_000
            config.feat_config.feature_dim = 80
            config.model_config = modelV203
            config.decoding_method = arena.dup("greedy_search")
            config.max_active_paths = 4
            return withUnsafePointer(to: &config) { ptr in
                api.createOnlineRecognizer(UnsafeRawPointer(ptr))
            }
        }
    }

    private func copyModelConfigToV204(_ src: PrismSherpaOfflineModelConfigV203) -> PrismSherpaOfflineModelConfigV204 {
        var dst = PrismSherpaOfflineModelConfigV204()
        dst.transducer = src.transducer
        dst.paraformer = src.paraformer
        dst.nemo_ctc = src.nemo_ctc
        dst.whisper = src.whisper
        dst.tdnn = src.tdnn
        dst.tokens = src.tokens
        dst.num_threads = src.num_threads
        dst.debug = src.debug
        dst.provider = src.provider
        dst.model_type = src.model_type
        dst.modeling_unit = src.modeling_unit
        dst.bpe_vocab = src.bpe_vocab
        dst.telespeech_ctc = src.telespeech_ctc
        dst.sense_voice = src.sense_voice
        dst.moonshine = src.moonshine
        dst.fire_red_asr = src.fire_red_asr
        dst.dolphin = src.dolphin
        dst.zipformer_ctc = src.zipformer_ctc
        dst.canary = src.canary
        dst.wenet_ctc = src.wenet_ctc
        dst.omnilingual = src.omnilingual
        dst.medasr = src.medasr
        dst.funasr_nano = src.funasr_nano
        dst.fire_red_asr_ctc = src.fire_red_asr_ctc
        dst.qwen3_asr = src.qwen3_asr
        dst.cohere_transcribe = src.cohere_transcribe
        return dst
    }

    private func ensureVAD(api: SherpaDynamicAPI) -> OpaquePointer? {
        if let vadDetector, vadRuntimeDir == api.runtimeDir.path {
            return vadDetector
        }
        destroyVAD()
        guard let createVAD = api.createVAD,
              api.destroyVAD != nil,
              api.vadAcceptWaveform != nil,
              api.vadEmpty != nil,
              api.vadFlush != nil else {
            return nil
        }
        let candidates = [
            api.runtimeDir.appendingPathComponent("silero_vad_v5.onnx").path,
            api.runtimeDir.appendingPathComponent("silero_vad.onnx").path,
        ]
        guard let vadPath = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            return nil
        }

        let arena = CStringArena()
        var config = PrismSherpaVadModelConfig()
        config.silero_vad.model = arena.dup(vadPath)
        config.silero_vad.threshold = 0.35
        config.silero_vad.min_silence_duration = 0.45
        config.silero_vad.min_speech_duration = 0.15
        config.silero_vad.window_size = 512
        config.silero_vad.max_speech_duration = 15.0
        config.sample_rate = 16_000
        config.num_threads = 1
        config.provider = arena.dup("cpu")

        guard let created = withUnsafePointer(to: &config, { createVAD(UnsafeRawPointer($0), 60.0) }) else {
            return nil
        }
        vadDetector = created
        vadRuntimeDir = api.runtimeDir.path
        return created
    }

    private func analyzeSpeechWithVAD(api: SherpaDynamicAPI, samples: [Float]) -> (hasSpeech: Bool, speechEnded: Bool)? {
        guard let vad = ensureVAD(api: api),
              let accept = api.vadAcceptWaveform,
              let empty = api.vadEmpty,
              let flush = api.vadFlush else {
            return nil
        }
        api.vadReset?(vad)
        api.vadClear?(vad)

        let windowSize = 512
        var sawSpeechFrame = false
        var offset = 0
        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            while offset + windowSize <= buf.count {
                accept(vad, base.advanced(by: offset), Int32(windowSize))
                if let detected = api.vadDetected, detected(vad) != 0 {
                    sawSpeechFrame = true
                }
                offset += windowSize
            }
        }
        if offset < samples.count {
            var padded = [Float](repeating: 0, count: windowSize)
            let rem = samples.count - offset
            for i in 0 ..< rem {
                padded[i] = samples[offset + i]
            }
            padded.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                accept(vad, base, Int32(windowSize))
            }
            if let detected = api.vadDetected, detected(vad) != 0 {
                sawSpeechFrame = true
            }
        }

        let tailSpeaking = api.vadDetected.map { $0(vad) != 0 } ?? false
        let segmentCompletedBeforeFlush = empty(vad) == 0
        flush(vad)
        let hasSpeech = sawSpeechFrame || segmentCompletedBeforeFlush || (empty(vad) == 0)

        api.vadClear?(vad)
        api.vadReset?(vad)
        return (hasSpeech: hasSpeech, speechEnded: segmentCompletedBeforeFlush && !tailSpeaking)
    }

    private func segmentWithVADIfAvailable(api: SherpaDynamicAPI, samples: [Float]) -> [[Float]]? {
        guard let createVAD = api.createVAD,
              let destroyVAD = api.destroyVAD,
              let accept = api.vadAcceptWaveform,
              let empty = api.vadEmpty,
              let front = api.vadFront,
              let pop = api.vadPop,
              let flush = api.vadFlush,
              let destroySeg = api.destroySpeechSegment else {
            return nil
        }

        let candidates = [
            api.runtimeDir.appendingPathComponent("silero_vad_v5.onnx").path,
            api.runtimeDir.appendingPathComponent("silero_vad.onnx").path,
        ]
        guard let vadPath = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            return nil
        }

        let arena = CStringArena()
        var config = PrismSherpaVadModelConfig()
        config.silero_vad.model = arena.dup(vadPath)
        config.silero_vad.threshold = 0.4
        config.silero_vad.min_silence_duration = 0.45
        config.silero_vad.min_speech_duration = 0.2
        config.silero_vad.window_size = 512
        config.silero_vad.max_speech_duration = 20.0
        config.sample_rate = 16_000
        config.num_threads = 1
        config.provider = arena.dup("cpu")

        guard let vad = withUnsafePointer(to: &config, { createVAD(UnsafeRawPointer($0), 60.0) }) else {
            return nil
        }
        defer { destroyVAD(vad) }

        let windowSize = 512
        var offset = 0
        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            while offset + windowSize <= buf.count {
                accept(vad, base.advanced(by: offset), Int32(windowSize))
                offset += windowSize
            }
        }
        flush(vad)

        var output: [[Float]] = []
        while empty(vad) == 0 {
            guard let segPtr = front(vad) else { break }
            let seg = segPtr.pointee
            if let segSamples = seg.samples, seg.n > 0 {
                output.append(Array(UnsafeBufferPointer(start: segSamples, count: Int(seg.n))))
            }
            destroySeg(segPtr)
            pop(vad)
        }
        return output
    }

    private func normalizeLanguage(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty || lower == "auto" { return "auto" }
        if lower.hasPrefix("zh") { return "zh" }
        if lower.hasPrefix("en") { return "en" }
        if lower.hasPrefix("ja") { return "ja" }
        if lower.hasPrefix("ko") { return "ko" }
        if lower.hasPrefix("yue") { return "yue" }
        return lower
    }

    static func extractTextFromJSON(_ json: String) -> String {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = obj["text"] as? String else {
            return ""
        }
        return text
    }

    static func cleanRecognizedText(_ raw: String) -> String {
        let stripped = raw.replacingOccurrences(of: "<\\|[^|]+\\|>", with: "", options: .regularExpression)
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - 主进程侧桥接（严禁 dlopen，全部委托给 --voice-worker 子进程）

final class SherpaOnnxRuntimeBridge: @unchecked Sendable {
    static let shared = SherpaOnnxRuntimeBridge()

    static let pinnedVersion = "v2.0.4"
    static let arm64AssetURL = URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-v2.0.4-osx-arm64-shared-no-tts-lib.tar.bz2")!
    static let arm64AssetSHA256 = "2862e2cbd00c5a94e1a939b48f56b9d15f3a7361535e63deb92937d1928539b5"
    static let x64AssetURL = URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-v2.0.4-osx-x64-shared-no-tts-lib.tar.bz2")!
    static let x64AssetSHA256 = "103ce1db60b4e30a4b2c52a9c852f8fb3c3376ebe808eff69f6063cd2bc377a4"

    private struct RuntimeProbeCacheKey: Hashable {
        let dirPath: String
        let dylibMTime: TimeInterval
        let dylibSize: Int64
        let hasVAD: Bool
    }

    private let lock = NSLock()
    private let probeCacheLock = NSLock()
    private var probeCache: [RuntimeProbeCacheKey: VoiceRuntimeProbeResult] = [:]
    private var workerProcess: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var readBuffer = Data()
    private var activeIdleTimeout = 300

    func invalidateRuntimeProbeCache() {
        probeCacheLock.withLock {
            probeCache.removeAll()
        }
    }

    static func workerExecutableURL() -> URL? {
        if let override = ProcessInfo.processInfo.environment["PRISMKIT_WORKER_BIN"],
           !override.isEmpty,
           FileManager.default.isExecutableFile(atPath: override) {
            return URL(fileURLWithPath: override)
        }
        if Bundle.main.bundleIdentifier == "io.github.lingcore.winshun",
           let exec = Bundle.main.executableURL,
           FileManager.default.isExecutableFile(atPath: exec.path) {
            return exec
        }
        // swift test 环境下尝试查找同目录构建产物 PrismKit
        let bundleDir = Bundle.main.bundleURL.deletingLastPathComponent()
        let sibling = bundleDir.appendingPathComponent("PrismKit")
        if FileManager.default.isExecutableFile(atPath: sibling.path) {
            return sibling
        }
        let arg0 = CommandLine.arguments.first.map { URL(fileURLWithPath: $0).deletingLastPathComponent().appendingPathComponent("PrismKit") }
        if let arg0, FileManager.default.isExecutableFile(atPath: arg0.path) {
            return arg0
        }
        let fallbackDebug = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/debug/PrismKit")
        if FileManager.default.isExecutableFile(atPath: fallbackDebug.path) {
            return fallbackDebug
        }
        let fallbackProducts = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/Products/Debug/PrismKit")
        if FileManager.default.isExecutableFile(atPath: fallbackProducts.path) {
            return fallbackProducts
        }
        return nil
    }

    static func probeRuntimeDirectory(_ dirURL: URL, executable: URL? = workerExecutableURL()) -> VoiceRuntimeProbeResult {
        guard let executable else {
            return VoiceRuntimeProbeResult(ok: false, runtimeDir: dirURL.path, error: "Worker executable not found")
        }
        guard FileManager.default.fileExists(atPath: dirURL.appendingPathComponent("libsherpa-onnx-c-api.dylib").path) else {
            return VoiceRuntimeProbeResult(ok: false, runtimeDir: dirURL.path, error: "Missing libsherpa-onnx-c-api.dylib")
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = [VoiceWorkerCLI.workerArgument, VoiceWorkerCLI.probeArgument, dirURL.path]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return VoiceRuntimeProbeResult(ok: false, runtimeDir: dirURL.path, error: error.localizedDescription)
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let result = try? JSONDecoder().decode(VoiceRuntimeProbeResult.self, from: data) else {
            return VoiceRuntimeProbeResult(ok: false, runtimeDir: dirURL.path, error: "Probe returned invalid output (exit \(process.terminationStatus))")
        }
        return result
    }

    func resolveBestRuntime(preferManaged: Bool, bypassCache: Bool = false) -> VoiceRuntimeProbeResult? {
        let managedDir = VoicePaths.managedRuntimeDirectory()
        let openBotDir = VoicePaths.openBotRuntimeDirectory
        let candidates: [(URL, Bool)] = preferManaged
            ? [(managedDir, true), (openBotDir, false)]
            : [(openBotDir, false), (managedDir, true)]

        let fm = FileManager.default
        for (dir, isManaged) in candidates {
            let dylibURL = dir.appendingPathComponent("libsherpa-onnx-c-api.dylib")
            guard let attrs = try? fm.attributesOfItem(atPath: dylibURL.path) else {
                continue
            }
            let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let hasVAD = fm.fileExists(atPath: dir.appendingPathComponent("silero_vad_v5.onnx").path)
                || fm.fileExists(atPath: dir.appendingPathComponent("silero_vad.onnx").path)
            let cacheKey = RuntimeProbeCacheKey(dirPath: dir.path, dylibMTime: mtime, dylibSize: size, hasVAD: hasVAD)

            if !bypassCache, let cached = probeCacheLock.withLock({ probeCache[cacheKey] }) {
                var result = cached
                result.isManaged = isManaged
                if result.ok { return result }
                continue
            }

            var probed = Self.probeRuntimeDirectory(dir)
            probed.isManaged = isManaged
            probeCacheLock.withLock {
                probeCache[cacheKey] = probed
            }
            if probed.ok {
                return probed
            }
        }
        return nil
    }

    func installManagedRuntime(
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> VoiceRuntimeProbeResult {
        #if arch(arm64)
        let url = Self.arm64AssetURL
        let expectedSHA = Self.arm64AssetSHA256
        #else
        let url = Self.x64AssetURL
        let expectedSHA = Self.x64AssetSHA256
        #endif

        guard url.scheme?.lowercased() == "https" else {
            throw VoiceASRError.engineUnavailable("Invalid runtime download scheme")
        }

        progress(0.05)
        var req = URLRequest(url: url)
        req.timeoutInterval = 180
        req.setValue("PrismKit", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw VoiceASRError.engineUnavailable("HTTP \(http.statusCode)")
        }
        guard !data.isEmpty else {
            throw VoiceASRError.engineUnavailable(L("下载文件为空"))
        }

        progress(0.55)
        let actualSHA = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actualSHA == expectedSHA else {
            throw VoiceASRError.engineUnavailable(L("运行时安装包 SHA-256 校验失败"))
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKit-sherpa-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let archiveURL = tempDir.appendingPathComponent("runtime.tar.bz2")
        try data.write(to: archiveURL)

        let extract = Process()
        extract.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        extract.arguments = ["-xjf", archiveURL.path, "-C", tempDir.path]
        extract.standardOutput = FileHandle.nullDevice
        extract.standardError = FileHandle.nullDevice
        try extract.run()
        extract.waitUntilExit()
        guard extract.terminationStatus == 0 else {
            throw VoiceASRError.engineUnavailable(L("解压运行时包失败"))
        }

        progress(0.8)
        let fm = FileManager.default
        let targetDir = VoicePaths.managedRuntimeDirectory()
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)

        guard let enumerator = fm.enumerator(at: tempDir, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw VoiceASRError.engineUnavailable(L("解包目录为空"))
        }
        var copiedAny = false
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "dylib" else { continue }
            let dest = targetDir.appendingPathComponent(fileURL.lastPathComponent)
            let staged = targetDir.appendingPathComponent(".\(fileURL.lastPathComponent).tmp-\(UUID().uuidString)")
            try fm.copyItem(at: fileURL, to: staged)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.moveItem(at: staged, to: dest)
            let xattr = Process()
            xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
            xattr.arguments = ["-d", "com.apple.quarantine", dest.path]
            xattr.standardOutput = FileHandle.nullDevice
            xattr.standardError = FileHandle.nullDevice
            try? xattr.run()
            xattr.waitUntilExit()
            copiedAny = true
        }
        guard copiedAny else {
            throw VoiceASRError.engineUnavailable(L("未在运行时包中找到动态库"))
        }

        progress(0.95)
        invalidateRuntimeProbeCache()
        var probed = Self.probeRuntimeDirectory(targetDir)
        probed.isManaged = true
        guard probed.ok else {
            throw VoiceASRError.engineUnavailable(probed.error ?? "Runtime probe failed")
        }
        progress(1.0)
        return probed
    }

    var isWorkerRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return workerProcess?.isRunning == true
    }

    func warmup(
        runtimeDir: String,
        model: VoiceDiscoveredASRModel,
        language: String,
        idleTimeoutSeconds: Int,
        timeout: TimeInterval = 30
    ) throws {
        let request = VoiceWorkerRequest(
            op: "warmup",
            runtimeDir: runtimeDir,
            architecture: model.architecture,
            files: model.files,
            language: language,
            numThreads: 4
        )
        let response = try sendWithPipeRetry(request, idleTimeoutSeconds: idleTimeoutSeconds, timeout: timeout)
        guard response.ok else {
            throw VoiceASRError.workerFailed(response.error ?? "Worker warmup failed")
        }
    }

    func transcribePCM(
        runtimeDir: String,
        model: VoiceDiscoveredASRModel,
        samples: [Float],
        sampleRate: Int32 = 16_000,
        language: String,
        idleTimeoutSeconds: Int,
        timeout: TimeInterval = 60
    ) throws -> String {
        try transcribePCMWithVAD(
            runtimeDir: runtimeDir,
            model: model,
            samples: samples,
            sampleRate: sampleRate,
            language: language,
            useVAD: false,
            idleTimeoutSeconds: idleTimeoutSeconds,
            timeout: timeout
        ).text
    }

    func transcribePCMWithVAD(
        runtimeDir: String,
        model: VoiceDiscoveredASRModel,
        samples: [Float],
        sampleRate: Int32 = 16_000,
        language: String,
        useVAD: Bool,
        idleTimeoutSeconds: Int,
        timeout: TimeInterval = 60
    ) throws -> VoicePCMTranscribeResult {
        guard !samples.isEmpty else {
            return VoicePCMTranscribeResult(text: "", hasSpeech: false, speechEnded: false, vadUsed: useVAD)
        }
        let request = VoiceWorkerRequest(
            op: "transcribe_pcm",
            runtimeDir: runtimeDir,
            architecture: model.architecture,
            files: model.files,
            pcmInt16Base64: VoicePCMCodec.encodePCMInt16Base64(samples),
            sampleRate: sampleRate,
            language: language,
            numThreads: 4,
            useVAD: useVAD
        )
        let response = try sendWithPipeRetry(request, idleTimeoutSeconds: idleTimeoutSeconds, timeout: timeout)
        guard response.ok else {
            throw VoiceASRError.workerFailed(response.error ?? "Unknown worker error")
        }
        return VoicePCMTranscribeResult(
            text: response.text ?? "",
            hasSpeech: response.hasSpeech,
            speechEnded: response.speechEnded,
            vadUsed: response.vadUsed ?? false
        )
    }

    func streamStart(
        runtimeDir: String,
        model: VoiceDiscoveredASRModel,
        sampleRate: Int32 = 16_000,
        language: String,
        idleTimeoutSeconds: Int,
        timeout: TimeInterval = 30
    ) throws {
        let request = VoiceWorkerRequest(
            op: "stream_start",
            runtimeDir: runtimeDir,
            architecture: model.architecture,
            files: model.files,
            sampleRate: sampleRate,
            language: language,
            numThreads: 4
        )
        let response = try sendWithPipeRetry(request, idleTimeoutSeconds: idleTimeoutSeconds, timeout: timeout)
        guard response.ok else {
            throw VoiceASRError.workerFailed(response.error ?? "Failed to start online stream")
        }
    }

    func streamChunk(
        samples: [Float],
        sampleRate: Int32 = 16_000,
        idleTimeoutSeconds: Int,
        timeout: TimeInterval = 15
    ) throws -> String {
        let request = VoiceWorkerRequest(
            op: "stream_chunk",
            pcmInt16Base64: VoicePCMCodec.encodePCMInt16Base64(samples),
            sampleRate: sampleRate
        )
        let response = try send(request, idleTimeoutSeconds: idleTimeoutSeconds, timeout: timeout)
        guard response.ok else {
            throw VoiceASRError.workerFailed(response.error ?? "Online stream chunk failed")
        }
        return response.text ?? ""
    }

    func streamFinish(
        trailingSamples: [Float],
        sampleRate: Int32 = 16_000,
        idleTimeoutSeconds: Int,
        timeout: TimeInterval = 30
    ) throws -> String {
        let request = VoiceWorkerRequest(
            op: "stream_finish",
            pcmInt16Base64: trailingSamples.isEmpty ? nil : VoicePCMCodec.encodePCMInt16Base64(trailingSamples),
            sampleRate: sampleRate
        )
        let response = try send(request, idleTimeoutSeconds: idleTimeoutSeconds, timeout: timeout)
        guard response.ok else {
            throw VoiceASRError.workerFailed(response.error ?? "Online stream finish failed")
        }
        return response.text ?? ""
    }

    func streamCancel(idleTimeoutSeconds: Int) {
        guard isWorkerRunning else { return }
        _ = try? send(VoiceWorkerRequest(op: "stream_cancel"), idleTimeoutSeconds: idleTimeoutSeconds, timeout: 3)
    }

    func transcribeWAV(
        runtimeDir: String,
        model: VoiceDiscoveredASRModel,
        wavURL: URL,
        language: String,
        idleTimeoutSeconds: Int,
        timeout: TimeInterval = 60
    ) throws -> String {
        let op = model.architecture.isStreaming ? "transcribe_streaming_wav" : "transcribe_wav"
        let request = VoiceWorkerRequest(
            op: op,
            runtimeDir: runtimeDir,
            architecture: model.architecture,
            files: model.files,
            wavPath: wavURL.path,
            language: language,
            numThreads: 4
        )
        let response = try sendWithPipeRetry(request, idleTimeoutSeconds: idleTimeoutSeconds, timeout: timeout)
        guard response.ok else {
            throw VoiceASRError.workerFailed(response.error ?? "Unknown worker error")
        }
        return response.text ?? ""
    }

    private func sendWithPipeRetry(
        _ request: VoiceWorkerRequest,
        idleTimeoutSeconds: Int,
        timeout: TimeInterval
    ) throws -> VoiceWorkerResponse {
        for attempt in 0 ..< 2 {
            do {
                return try send(request, idleTimeoutSeconds: idleTimeoutSeconds, timeout: timeout)
            } catch VoiceASRError.workerFailed(let msg) where attempt == 0 && msg.contains("pipe") {
                shutdownWorker()
                continue
            }
        }
        throw VoiceASRError.workerFailed("Worker failed after retry")
    }

    func shutdownWorker() {
        lock.lock()
        let process = workerProcess
        let stdin = stdinHandle
        let stdout = stdoutHandle
        workerProcess = nil
        stdinHandle = nil
        stdoutHandle = nil
        readBuffer.removeAll(keepingCapacity: false)
        lock.unlock()

        try? stdin?.close()
        try? stdout?.close()
        if let process, process.isRunning {
            process.terminate()
            let deadline = ProcessInfo.processInfo.systemUptime + 1.0
            while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                usleep(20_000)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
    }

    private func send(_ request: VoiceWorkerRequest, idleTimeoutSeconds: Int, timeout: TimeInterval) throws -> VoiceWorkerResponse {
        lock.lock()
        defer { lock.unlock() }

        if workerProcess?.isRunning != true || activeIdleTimeout != idleTimeoutSeconds {
            startWorkerLocked(idleTimeoutSeconds: idleTimeoutSeconds)
        }
        guard let stdin = stdinHandle, let stdout = stdoutHandle else {
            throw VoiceASRError.workerFailed("Worker pipe unavailable")
        }

        let encoded = try JSONEncoder().encode(request)
        var line = encoded
        line.append(0x0A)
        let wrote = line.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var written = 0
            while written < line.count {
                let n = Darwin.write(stdin.fileDescriptor, base.advanced(by: written), line.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        guard wrote else {
            throw VoiceASRError.workerFailed("Worker pipe broken on write")
        }

        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            if let nl = readBuffer.firstIndex(of: 0x0A) {
                let responseData = Data(readBuffer[readBuffer.startIndex ..< nl])
                readBuffer.removeSubrange(readBuffer.startIndex ... nl)
                guard let response = try? JSONDecoder().decode(VoiceWorkerResponse.self, from: responseData) else {
                    throw VoiceASRError.workerFailed("Invalid JSON response from worker")
                }
                return response
            }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                throw VoiceASRError.workerFailed("Worker timed out")
            }
            var pfd = pollfd(fd: stdout.fileDescriptor, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0)
            let ready = poll(&pfd, 1, 200)
            if ready < 0 {
                if errno == EINTR { continue }
                throw VoiceASRError.workerFailed("Worker pipe poll error")
            }
            if ready == 0 { continue }
            let count = Darwin.read(stdout.fileDescriptor, &chunk, chunk.count)
            if count > 0 {
                readBuffer.append(contentsOf: chunk[0 ..< count])
            } else if count == 0 {
                throw VoiceASRError.workerFailed("Worker pipe EOF")
            } else if errno != EINTR {
                throw VoiceASRError.workerFailed("Worker pipe read error")
            }
        }
    }

    private func startWorkerLocked(idleTimeoutSeconds: Int) {
        workerProcess?.terminate()
        workerProcess = nil
        stdinHandle = nil
        stdoutHandle = nil
        readBuffer.removeAll(keepingCapacity: false)

        guard let exec = Self.workerExecutableURL() else { return }
        let process = Process()
        process.executableURL = exec
        process.arguments = [VoiceWorkerCLI.workerArgument, VoiceWorkerCLI.idleTimeoutArgument, String(idleTimeoutSeconds)]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        workerProcess = process
        stdinHandle = input.fileHandleForWriting
        stdoutHandle = output.fileHandleForReading
        activeIdleTimeout = idleTimeoutSeconds
        _ = fcntl(stdinHandle!.fileDescriptor, F_SETNOSIGPIPE, 1)
    }
}

final class SherpaOnnxASRSession: VoiceASRSession, @unchecked Sendable {
    let engineLabel: String
    let supportsPartialResults = true

    private let model: VoiceDiscoveredASRModel
    private let language: String
    private let preferManagedRuntime: Bool
    private let idleTimeoutSeconds: Int
    private let bridge: SherpaOnnxRuntimeBridge
    private let lock = NSLock()
    private let bridgeQueue = DispatchQueue(label: "io.github.prismkit.voice.sherpa-session", qos: .userInitiated)

    private var samples: [Float] = []
    private var cancelled = false
    private var isFinishing = false
    private var resolvedRuntimeDir: String?
    private var hasActiveOnlineStream = false
    private var streamingTask: Task<Void, Never>?
    private var onPartialCallback: (@Sendable (String) -> Void)?
    private var onDraftUpdateCallback: (@Sendable (VoiceLiveDraft) -> Void)?

    // 流式增量状态（由 lock 保护）
    private var streamCursor = 0
    private var windowStart = 0
    private var lastDecodedEnd = 0
    private var lastDecodedWindowStart = 0
    private var lastDecodedExactEnd = 0
    private var lastDecodedActiveText = ""
    private var committedText = ""
    private var lastEmittedPartial = ""
    private var lastEmittedDraft: VoiceLiveDraft = .empty

    func setOnDraftUpdate(_ handler: (@Sendable (VoiceLiveDraft) -> Void)?) {
        lock.withLock {
            onDraftUpdateCallback = handler
        }
    }

    init(
        model: VoiceDiscoveredASRModel,
        language: String,
        preferManagedRuntime: Bool,
        idleTimeoutSeconds: Int,
        bridge: SherpaOnnxRuntimeBridge = .shared
    ) {
        self.model = model
        self.language = language
        self.preferManagedRuntime = preferManagedRuntime
        self.idleTimeoutSeconds = idleTimeoutSeconds
        self.bridge = bridge
        self.engineLabel = model.displayName
    }

    static func rms(of samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples {
            sum += s * s
        }
        return (sum / Float(samples.count)).squareRoot()
    }

    static func maxFrameRMS(_ samples: [Float], frameSize: Int = 512) -> Float {
        guard !samples.isEmpty else { return 0 }
        let stride = max(1, frameSize)
        var maxValue: Float = 0
        var offset = 0
        while offset < samples.count {
            let end = min(samples.count, offset + stride)
            let value = rms(of: samples[offset ..< end])
            if value > maxValue {
                maxValue = value
            }
            offset = end
        }
        return maxValue
    }

    static func findLowestEnergySplitIndex(
        in samples: [Float],
        minIndex: Int,
        maxIndex: Int,
        windowSize: Int = 1_920,
        step: Int = 480
    ) -> Int {
        let clampedMin = max(0, min(minIndex, samples.count))
        let clampedMax = max(clampedMin, min(maxIndex, samples.count))
        guard clampedMax > clampedMin, windowSize > 0, step > 0 else { return clampedMax }
        var bestIdx = clampedMax
        var bestRMS = Float.greatestFiniteMagnitude
        var idx = clampedMin
        while idx + windowSize <= clampedMax {
            let energy = rms(of: samples[idx ..< idx + windowSize])
            if energy < bestRMS {
                bestRMS = energy
                bestIdx = idx + windowSize / 2
            }
            idx += step
        }
        return bestIdx
    }

    static func adaptiveIncrementSamples(architecture: VoiceONNXArchitecture, activeWindowSamples: Int) -> Int {
        switch architecture {
        case .senseVoice, .fireRedAsrCtc, .paraformer, .nemoTransducer:
            if activeWindowSamples < 64_000 { return 6_400 }   // < 4s: 0.40s
            if activeWindowSamples < 128_000 { return 8_800 }  // < 8s: 0.55s
            return 11_200                                      // >= 8s: 0.70s
        default:
            if activeWindowSamples < 80_000 { return 14_400 }  // < 5s: 0.90s
            return 20_800                                      // >= 5s: 1.30s
        }
    }

    func start(onPartial: @escaping @Sendable (String) -> Void) async throws {
        // 不清空 samples：录音器在 start() 完成前已开始推送开头音频。
        lock.withLock {
            self.onPartialCallback = onPartial
            self.cancelled = false
            self.isFinishing = false
            self.streamCursor = 0
            self.windowStart = 0
            self.lastDecodedEnd = 0
            self.lastDecodedWindowStart = 0
            self.lastDecodedExactEnd = 0
            self.lastDecodedActiveText = ""
            self.committedText = ""
            self.lastEmittedPartial = ""
            self.lastEmittedDraft = .empty
        }

        let runtime = await runOnBridgeQueue { [bridge, preferManagedRuntime] in
            bridge.resolveBestRuntime(preferManaged: preferManagedRuntime)
        }
        guard let runtime else {
            throw VoiceASRError.engineUnavailable(L("未找到兼容的 sherpa-onnx 运行时"))
        }
        if isCancelledOrFinishing() {
            if isCancelled() { throw VoiceASRError.cancelled }
            lock.withLock { self.resolvedRuntimeDir = runtime.runtimeDir }
            return
        }

        lock.withLock { self.resolvedRuntimeDir = runtime.runtimeDir }

        if model.architecture.isStreaming {
            try await runOnBridgeQueueThrowing { [bridge, model, language, idleTimeoutSeconds] in
                try bridge.streamStart(
                    runtimeDir: runtime.runtimeDir,
                    model: model,
                    sampleRate: 16_000,
                    language: language,
                    idleTimeoutSeconds: idleTimeoutSeconds
                )
            }
            if isCancelled() {
                let idle = idleTimeoutSeconds
                bridgeQueue.async { [bridge] in
                    bridge.streamCancel(idleTimeoutSeconds: idle)
                }
                throw VoiceASRError.cancelled
            }
            lock.withLock { self.hasActiveOnlineStream = true }
            let task = Task<Void, Never> { [weak self] in
                guard let self else { return }
                await self.runOnlineStreamingLoop()
            }
            lock.withLock { self.streamingTask = task }
        } else {
            try await runOnBridgeQueueThrowing { [bridge, model, language, idleTimeoutSeconds] in
                try bridge.warmup(
                    runtimeDir: runtime.runtimeDir,
                    model: model,
                    language: language,
                    idleTimeoutSeconds: idleTimeoutSeconds
                )
            }
            if isCancelled() {
                throw VoiceASRError.cancelled
            }
            let task = Task<Void, Never> { [weak self] in
                guard let self else { return }
                await self.runOfflineIncrementalLoop(runtimeDir: runtime.runtimeDir)
            }
            lock.withLock { self.streamingTask = task }
        }
    }

    func appendPCM16k(_ chunk: [Float]) {
        lock.withLock {
            guard !cancelled && !isFinishing else { return }
            let remaining = VoiceAudioCapture.maxBufferedSamples - samples.count
            if remaining > 0 {
                samples.append(contentsOf: chunk.prefix(remaining))
            }
        }
    }

    func finish() async throws -> String {
        let taskToAwait = lock.withLock { () -> Task<Void, Never>? in
            isFinishing = true
            let task = streamingTask
            streamingTask = nil
            return task
        }
        if let taskToAwait {
            await taskToAwait.value
        }

        if isCancelled() {
            throw VoiceASRError.cancelled
        }

        if model.architecture.isStreaming {
            let state = lock.withLock { () -> ([Float], Int, Bool) in
                let copy = samples
                let cursor = streamCursor
                let active = hasActiveOnlineStream
                samples.removeAll(keepingCapacity: false)
                hasActiveOnlineStream = false
                return (copy, cursor, active)
            }
            if state.0.count < 2_400 || Self.maxFrameRMS(state.0, frameSize: 512) < 0.004 {
                if state.2 {
                    let idle = idleTimeoutSeconds
                    await runOnBridgeQueue { [bridge] in
                        bridge.streamCancel(idleTimeoutSeconds: idle)
                    }
                }
                return ""
            }
            guard state.2 else { return "" }
            let trailing = state.1 < state.0.count ? Array(state.0[state.1...]) : []
            let raw = try await runOnBridgeQueueThrowing { [bridge, idleTimeoutSeconds] in
                try bridge.streamFinish(
                    trailingSamples: trailing,
                    sampleRate: 16_000,
                    idleTimeoutSeconds: idleTimeoutSeconds
                )
            }
            return VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(raw)
        }

        let snapshot = lock.withLock { () -> ([Float], Int, String, String?, Int, Int, String) in
            let copy = samples
            let start = windowStart
            let committed = committedText
            let rt = resolvedRuntimeDir
            let cachedStart = lastDecodedWindowStart
            let cachedEnd = lastDecodedExactEnd
            let cachedText = lastDecodedActiveText
            samples.removeAll(keepingCapacity: false)
            return (copy, start, committed, rt, cachedStart, cachedEnd, cachedText)
        }

        let allSamples = snapshot.0
        guard allSamples.count >= 2_400, Self.maxFrameRMS(allSamples, frameSize: 512) >= 0.004 else {
            return ""
        }

        let start = snapshot.1
        let tail = start < allSamples.count ? Array(allSamples[start...]) : []
        var tailText = ""
        if tail.count >= 1_600 && Self.maxFrameRMS(tail, frameSize: 512) >= 0.004 {
            if start == snapshot.4 && allSamples.count == snapshot.5 && !snapshot.6.isEmpty {
                tailText = snapshot.6
            } else {
                let runtimeDir: String
                if let cached = snapshot.3 {
                    runtimeDir = cached
                } else if let resolved = await runOnBridgeQueue({ [bridge, preferManagedRuntime] in
                    bridge.resolveBestRuntime(preferManaged: preferManagedRuntime)
                }) {
                    runtimeDir = resolved.runtimeDir
                } else {
                    throw VoiceASRError.engineUnavailable(L("未找到兼容的 sherpa-onnx 运行时"))
                }
                let raw = try await runOnBridgeQueueThrowing { [bridge, model, language, idleTimeoutSeconds] in
                    try bridge.transcribePCMWithVAD(
                        runtimeDir: runtimeDir,
                        model: model,
                        samples: tail,
                        sampleRate: 16_000,
                        language: language,
                        useVAD: true,
                        idleTimeoutSeconds: idleTimeoutSeconds
                    )
                }
                if raw.vadUsed && raw.hasSpeech == false {
                    tailText = ""
                } else {
                    tailText = VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(raw.text)
                }
            }
        }
        return VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(
            AppleSpeechEngine.joinSegments(snapshot.2, tailText)
        )
    }

    func cancel() {
        let state = lock.withLock { () -> (Task<Void, Never>?, Bool) in
            cancelled = true
            isFinishing = true
            let task = streamingTask
            streamingTask = nil
            let hadStream = hasActiveOnlineStream
            hasActiveOnlineStream = false
            samples.removeAll(keepingCapacity: false)
            return (task, hadStream)
        }
        state.0?.cancel()
        if state.1 {
            let idle = idleTimeoutSeconds
            bridgeQueue.async { [bridge] in
                bridge.streamCancel(idleTimeoutSeconds: idle)
            }
        }
    }

    // MARK: - 流式后台循环

    private func runOnlineStreamingLoop() async {
        while !Task.isCancelled && !isCancelledOrFinishing() {
            let chunk: [Float]? = lock.withLock {
                guard !cancelled && !isFinishing else { return nil }
                let available = samples.count - streamCursor
                guard available >= 2_400 else { return nil }
                let slice = Array(samples[streamCursor ..< samples.count])
                streamCursor = samples.count
                return slice
            }

            guard let chunk else {
                try? await Task.sleep(nanoseconds: 150_000_000)
                continue
            }

            let rawText: String
            do {
                rawText = try await runOnBridgeQueueThrowing { [bridge, idleTimeoutSeconds] in
                    try bridge.streamChunk(
                        samples: chunk,
                        sampleRate: 16_000,
                        idleTimeoutSeconds: idleTimeoutSeconds
                    )
                }
            } catch {
                Log.voice.error("Online stream chunk failed: \(error.localizedDescription, privacy: .public)")
                try? await Task.sleep(nanoseconds: 150_000_000)
                continue
            }

            let cleaned = VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(
                VoiceTextProcessor.collapseRedundantSpaces(rawText)
            )
            emitDraftIfChanged(VoiceLiveDraft(committed: "", volatile: cleaned))
            emitPartialIfChanged(cleaned)
        }
    }

    private func runOfflineIncrementalLoop(runtimeDir: String) async {
        while !Task.isCancelled && !isCancelledOrFinishing() {
            let job: (windowStart: Int, currentEnd: Int, activeWindow: [Float])? = lock.withLock {
                guard !cancelled && !isFinishing else { return nil }
                let currentEnd = samples.count
                let activeLen = max(0, currentEnd - windowStart)
                let threshold = Self.adaptiveIncrementSamples(architecture: model.architecture, activeWindowSamples: activeLen)
                guard currentEnd - lastDecodedEnd >= threshold, currentEnd > windowStart else { return nil }
                let slice = Array(samples[windowStart ..< currentEnd])
                lastDecodedEnd = currentEnd
                return (windowStart, currentEnd, slice)
            }

            guard let job else {
                try? await Task.sleep(nanoseconds: 120_000_000)
                continue
            }

            // 粗级静音门限：活跃窗口几乎无能量时跳过跨进程调用。
            if Self.maxFrameRMS(job.activeWindow, frameSize: 512) < 0.004 {
                try? await Task.sleep(nanoseconds: 120_000_000)
                continue
            }

            do {
                var activeText = ""
                var updatedWindowStart = job.windowStart
                var newlyCommitted: String?
                var vadResult: VoicePCMTranscribeResult?

                if job.activeWindow.count >= 16_000 * 12 {
                    let splitIdx = Self.findLowestEnergySplitIndex(
                        in: job.activeWindow,
                        minIndex: 16_000 * 7,
                        maxIndex: 16_000 * 11,
                        windowSize: 1_920,
                        step: 480
                    )
                    let head = Array(job.activeWindow[0 ..< splitIdx])
                    let rawHead = try await runOnBridgeQueueThrowing { [bridge, model, language, idleTimeoutSeconds] in
                        try bridge.transcribePCM(
                            runtimeDir: runtimeDir,
                            model: model,
                            samples: head,
                            sampleRate: 16_000,
                            language: language,
                            idleTimeoutSeconds: idleTimeoutSeconds
                        )
                    }
                    let headText = VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(rawHead)
                    if !headText.isEmpty {
                        newlyCommitted = headText
                    }
                    updatedWindowStart = job.windowStart + splitIdx

                    let remainder = Array(job.activeWindow[splitIdx...])
                    if remainder.count >= 1_600 && Self.maxFrameRMS(remainder, frameSize: 512) >= 0.004 {
                        let rawRem = try await runOnBridgeQueueThrowing { [bridge, model, language, idleTimeoutSeconds] in
                            try bridge.transcribePCMWithVAD(
                                runtimeDir: runtimeDir,
                                model: model,
                                samples: remainder,
                                sampleRate: 16_000,
                                language: language,
                                useVAD: true,
                                idleTimeoutSeconds: idleTimeoutSeconds
                            )
                        }
                        if !(rawRem.vadUsed && rawRem.hasSpeech == false) {
                            activeText = VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(rawRem.text)
                        }
                        vadResult = rawRem
                    }
                } else {
                    let raw = try await runOnBridgeQueueThrowing { [bridge, model, language, idleTimeoutSeconds] in
                        try bridge.transcribePCMWithVAD(
                            runtimeDir: runtimeDir,
                            model: model,
                            samples: job.activeWindow,
                            sampleRate: 16_000,
                            language: language,
                            useVAD: true,
                            idleTimeoutSeconds: idleTimeoutSeconds
                        )
                    }
                    vadResult = raw
                    if !(raw.vadUsed && raw.hasSpeech == false) {
                        activeText = VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(raw.text)
                    }
                }

                guard !isCancelled() else { return }

                let emitted: (draft: VoiceLiveDraft, combined: String) = lock.withLock {
                    if let newlyCommitted {
                        committedText = AppleSpeechEngine.joinSegments(committedText, newlyCommitted)
                        windowStart = updatedWindowStart
                    }
                    lastDecodedWindowStart = windowStart
                    lastDecodedExactEnd = job.currentEnd
                    lastDecodedActiveText = activeText

                    if job.activeWindow.count < 16_000 * 12 {
                        let shouldCommitByVAD = vadResult?.vadUsed == true
                            && vadResult?.speechEnded == true
                            && !activeText.isEmpty
                            && job.activeWindow.count >= 16_000
                        let shouldCommitByRMS = vadResult?.vadUsed != true
                            && job.activeWindow.count >= 16_000 * 2
                            && !activeText.isEmpty
                            && Self.rms(of: job.activeWindow[(job.activeWindow.count - 8_800)...]) < 0.008

                        if shouldCommitByVAD || shouldCommitByRMS {
                            committedText = AppleSpeechEngine.joinSegments(committedText, activeText)
                            windowStart = job.currentEnd
                            activeText = ""
                            lastDecodedActiveText = ""
                            lastDecodedWindowStart = windowStart
                        } else if vadResult?.vadUsed == true
                            && vadResult?.hasSpeech == false
                            && job.activeWindow.count >= 16_000 * 2
                            && activeText.isEmpty {
                            // 长时间纯非人声背景音时滚动前进窗口，避免后续说话背负大量噪音前缀。
                            windowStart = job.currentEnd
                            lastDecodedWindowStart = windowStart
                        }
                    }

                    let cleanCommitted = VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(
                        AppleSpeechEngine.cleanLivePreview(committedText)
                    )
                    let cleanVolatile = VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(
                        AppleSpeechEngine.cleanLivePreview(activeText)
                    )
                    let draft = VoiceLiveDraft(committed: cleanCommitted, volatile: cleanVolatile)
                    let combined = VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(
                        AppleSpeechEngine.cleanLivePreview(draft.combinedText)
                    )
                    return (draft, combined)
                }

                if !isCancelledOrFinishing() && !emitted.combined.isEmpty {
                    emitDraftIfChanged(emitted.draft)
                    emitPartialIfChanged(emitted.combined)
                }
            } catch {
                Log.voice.error("Offline incremental transcribe failed: \(error.localizedDescription, privacy: .public)")
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
    }

    private func emitDraftIfChanged(_ draft: VoiceLiveDraft) {
        guard !draft.isEmpty else { return }
        let callback: (@Sendable (VoiceLiveDraft) -> Void)? = lock.withLock {
            guard !cancelled && !isFinishing, draft != lastEmittedDraft else { return nil }
            lastEmittedDraft = draft
            return onDraftUpdateCallback
        }
        callback?(draft)
    }

    private func emitPartialIfChanged(_ text: String) {
        guard !text.isEmpty else { return }
        let callback: (@Sendable (String) -> Void)? = lock.withLock {
            guard !cancelled && !isFinishing, text != lastEmittedPartial else { return nil }
            lastEmittedPartial = text
            return onPartialCallback
        }
        callback?(text)
    }

    private func isCancelled() -> Bool {
        lock.withLock { cancelled }
    }

    private func isCancelledOrFinishing() -> Bool {
        lock.withLock { cancelled || isFinishing }
    }

    private func runOnBridgeQueue<T>(_ block: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            bridgeQueue.async {
                continuation.resume(returning: block())
            }
        }
    }

    private func runOnBridgeQueueThrowing<T>(_ block: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            bridgeQueue.async {
                do {
                    continuation.resume(returning: try block())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
