// SPDX-License-Identifier: MIT

import AVFoundation
import Foundation
import Speech

enum AppleSpeechEngine {
    static let curatedLocaleIDs: [String] = [
        "zh-CN",
        "en-US",
        "ja-JP",
        "zh-HK",
        "zh-TW",
        "ko-KR",
    ]

    static func resolveLocale(preferredLanguage: String) -> Locale {
        let trimmed = preferredLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "auto" {
            let current = Locale.current.identifier
            if current.hasPrefix("zh") {
                return current.contains("Hant") || current.contains("TW") ? Locale(identifier: "zh-TW")
                    : (current.contains("HK") ? Locale(identifier: "zh-HK") : Locale(identifier: "zh-CN"))
            }
            if current.hasPrefix("ja") { return Locale(identifier: "ja-JP") }
            if current.hasPrefix("ko") { return Locale(identifier: "ko-KR") }
            if current.hasPrefix("en") { return Locale(identifier: "en-US") }
            return Locale.current
        }
        return Locale(identifier: trimmed)
    }

    static func inspectAvailableLanguages() async -> [VoiceAppleLanguageStatus] {
        var result: [VoiceAppleLanguageStatus] = []
        if #available(macOS 26.0, *), SpeechTranscriber.isAvailable {
            let installed = await SpeechTranscriber.installedLocales
            let installedIDs = Set(installed.map { normalizeLocaleID($0.identifier) })
            for id in curatedLocaleIDs {
                let locale = Locale(identifier: id)
                let matched = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
                let normalized = matched.map { normalizeLocaleID($0.identifier) } ?? normalizeLocaleID(id)
                let legacyOnDevice = SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition ?? false
                let name = Locale.current.localizedString(forIdentifier: id) ?? id
                // macOS 26+ 优先走 SpeechAnalyzer + SpeechTranscriber，仅在现代模块不支持该语种时参考旧 API。
                let ready = matched != nil ? installedIDs.contains(normalized) : legacyOnDevice
                result.append(VoiceAppleLanguageStatus(
                    id: id,
                    displayName: name,
                    isSupported: matched != nil || SFSpeechRecognizer(locale: locale) != nil,
                    isOnDeviceInstalled: ready,
                    supportsModernAnalyzer: matched != nil
                ))
            }
            return result
        }

        for id in curatedLocaleIDs {
            let locale = Locale(identifier: id)
            let recognizer = SFSpeechRecognizer(locale: locale)
            let name = Locale.current.localizedString(forIdentifier: id) ?? id
            result.append(VoiceAppleLanguageStatus(
                id: id,
                displayName: name,
                isSupported: recognizer != nil,
                isOnDeviceInstalled: recognizer?.supportsOnDeviceRecognition ?? false,
                supportsModernAnalyzer: false
            ))
        }
        return result
    }

    static func downloadLanguageAsset(localeID: String) async throws {
        guard #available(macOS 26.0, *) else {
            throw VoiceASRError.onDeviceModelNotReady(localeID)
        }
        guard SpeechTranscriber.isAvailable else {
            throw VoiceASRError.engineUnavailable("SpeechTranscriber")
        }
        let targetLocale = Locale(identifier: localeID)
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: targetLocale) else {
            throw VoiceASRError.onDeviceModelNotReady(localeID)
        }
        let module = SpeechTranscriber(locale: supported, preset: .progressiveTranscription)
        let status = await AssetInventory.status(forModules: [module])
        if status == .installed { return }
        try await reserveLocaleIfNeeded(supported)
        if await AssetInventory.status(forModules: [module]) == .installed { return }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
    }

    static func makeSession(preferredLanguage: String) -> any VoiceASRSession {
        let locale = resolveLocale(preferredLanguage: preferredLanguage)
        if #available(macOS 26.0, *), SpeechTranscriber.isAvailable {
            return ModernAppleSpeechSession(locale: locale)
        }
        return LegacyAppleSpeechSession(locale: locale)
    }

    static func normalizeLocaleID(_ raw: String) -> String {
        raw.replacingOccurrences(of: "_", with: "-").lowercased()
    }

    @available(macOS 26.0, *)
    @discardableResult
    static func reserveLocaleIfNeeded(_ locale: Locale) async throws -> Bool {
        let reserved = await AssetInventory.reservedLocales
        let targetNorm = normalizeLocaleID(locale.identifier)
        if reserved.contains(where: { normalizeLocaleID($0.identifier) == targetNorm }) {
            return false
        }
        let maxReserved = AssetInventory.maximumReservedLocales
        if maxReserved > 0, reserved.count >= maxReserved, let oldest = reserved.first {
            _ = await AssetInventory.release(reservedLocale: oldest)
        }
        return try await AssetInventory.reserve(locale: locale)
    }

    static func joinSegments(_ base: String, _ next: String) -> String {
        let a = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = next.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        if let last = a.unicodeScalars.last, let first = b.unicodeScalars.first {
            let needsSpace = last.isASCII && first.isASCII && !CharacterSet.whitespaces.contains(last)
            if needsSpace {
                return a + " " + b
            }
        }
        return a + b
    }

    static func cleanLivePreview(_ raw: String) -> String {
        VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(
            VoiceTextProcessor.collapseRedundantSpaces(raw)
        )
    }
}

private enum VoicePCMBufferBuilder {
    static let sourceFormat16kFloat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!

    static func makeFloat32Buffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty else { return nil }
        let frameCount = AVAudioFrameCount(samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: sourceFormat16kFloat, frameCapacity: frameCount),
              let dst = buffer.floatChannelData?[0] else {
            return nil
        }
        buffer.frameLength = frameCount
        samples.withUnsafeBufferPointer { src in
            guard let base = src.baseAddress else { return }
            memcpy(dst, base, samples.count * MemoryLayout<Float>.size)
        }
        return buffer
    }

    static func makeInt16Buffer(_ samples: [Float], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty else { return nil }
        let frameCount = AVAudioFrameCount(samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let dst = buffer.int16ChannelData?[0] else {
            return nil
        }
        buffer.frameLength = frameCount
        for i in 0 ..< samples.count {
            let s = samples[i]
            let clamped = s.isFinite ? max(-1.0 as Float, min(1.0 as Float, s)) : 0
            dst[i] = Int16((clamped * Float(Int16.max)).rounded())
        }
        return buffer
    }
}

@available(macOS 26.0, *)
private final class ModernAppleSpeechSession: VoiceASRSession, @unchecked Sendable {
    let engineLabel = L("Apple 本地")
    let supportsPartialResults = true
    private static let maxPendingChunks = 2_000

    private let requestedLocale: Locale
    private let lock = NSLock()
    private let audioQueue = DispatchQueue(label: "io.github.prismkit.voice.apple-audio", qos: .userInitiated)

    // 以下状态由 lock 保护
    private var analyzer: SpeechAnalyzer?
    private var resultsTask: Task<Void, Never>?
    private var finalizedText = ""
    private var volatileText = ""
    private var onPartial: (@Sendable (String) -> Void)?
    private var onDraftUpdate: (@Sendable (VoiceLiveDraft) -> Void)?
    private var fallbackSession: LegacyAppleSpeechSession?
    private var cancelled = false
    private var startResolved = false
    private var startFailure: Error?
    private var startWaiters: [CheckedContinuation<Void, Error>] = []

    // 以下音频流状态仅在 audioQueue 上读写，彻底避免 AVAudioConverter 与队列竞争
    private var audioInputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var audioFallbackSession: LegacyAppleSpeechSession?
    private var audioTargetFormat: AVAudioFormat?
    private var audioConverter: AVAudioConverter?
    private var pendingPCM16k: [[Float]] = []
    private var audioClosed = false

    init(locale: Locale) {
        self.requestedLocale = locale
    }

    func setOnDraftUpdate(_ handler: (@Sendable (VoiceLiveDraft) -> Void)?) {
        lock.withLock {
            self.onDraftUpdate = handler
            self.fallbackSession?.setOnDraftUpdate(handler)
        }
    }

    func start(onPartial: @escaping @Sendable (String) -> Void) async throws {
        lock.withLock {
            self.onPartial = onPartial
            self.finalizedText = ""
            self.volatileText = ""
            self.cancelled = false
            self.startResolved = false
            self.startFailure = nil
        }

        do {
            guard let matched = await SpeechTranscriber.supportedLocale(equivalentTo: requestedLocale) else {
                try checkNotCancelled()
                let legacy = LegacyAppleSpeechSession(locale: requestedLocale)
                legacy.setOnDraftUpdate(lock.withLock { onDraftUpdate })
                try await legacy.start(onPartial: onPartial)
                try checkNotCancelled()
                lock.withLock { fallbackSession = legacy }
                await attachAudioPipeline(continuation: nil, targetFormat: nil, fallback: legacy)
                resolveStart(error: nil)
                return
            }

            let transcriber = SpeechTranscriber(
                locale: matched,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: []
            )
            var status = await AssetInventory.status(forModules: [transcriber])
            if status == .supported {
                // macOS 26+ 中系统已预装的语言包在未 reserve 前会报告为 .supported，
                // 先执行 reserve 再查一次即可立即切到 .installed（无需下载）。
                let newlyReserved = (try? await AppleSpeechEngine.reserveLocaleIfNeeded(matched)) ?? false
                status = await AssetInventory.status(forModules: [transcriber])
                if status != .installed && newlyReserved {
                    _ = await AssetInventory.release(reservedLocale: matched)
                }
            }

            guard status == .installed else {
                Log.voice.warning("Apple SpeechTranscriber asset not installed for \(matched.identifier, privacy: .public), status=\(String(describing: status), privacy: .public)")
                throw VoiceASRError.onDeviceModelNotReady(matched.identifier)
            }

            try checkNotCancelled()

            let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
            let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)
            let analyzer = SpeechAnalyzer(modules: [transcriber], options: options)
            try await analyzer.prepareToAnalyze(in: bestFormat)

            if isCancelled() {
                await analyzer.cancelAndFinishNow()
                throw VoiceASRError.cancelled
            }

            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()

            let consumer = Task { [weak self] in
                guard let self else { return }
                do {
                    for try await result in transcriber.results {
                        let chunk = String(result.text.characters)
                        let payload: (String, VoiceLiveDraft, (@Sendable (String) -> Void)?, (@Sendable (VoiceLiveDraft) -> Void)?)? = self.lock.withLock {
                            guard !self.cancelled else { return nil }
                            if result.isFinal {
                                self.finalizedText = AppleSpeechEngine.joinSegments(self.finalizedText, chunk)
                                self.volatileText = ""
                            } else {
                                self.volatileText = chunk
                            }
                            let cleanCommitted = AppleSpeechEngine.cleanLivePreview(self.finalizedText)
                            let cleanVolatile = AppleSpeechEngine.cleanLivePreview(self.volatileText)
                            let draft = VoiceLiveDraft(committed: cleanCommitted, volatile: cleanVolatile)
                            let combined = AppleSpeechEngine.cleanLivePreview(
                                AppleSpeechEngine.joinSegments(self.finalizedText, self.volatileText)
                            )
                            return combined.isEmpty ? nil : (combined, draft, self.onPartial, self.onDraftUpdate)
                        }
                        if let payload {
                            payload.3?(payload.1)
                            payload.2?(payload.0)
                        }
                    }
                } catch {
                    if !self.isCancelled() {
                        Log.voice.error("SpeechTranscriber results ended with error: \(error.localizedDescription, privacy: .public)")
                    }
                }
            }

            do {
                try await analyzer.start(inputSequence: stream)
            } catch {
                continuation.finish()
                consumer.cancel()
                await analyzer.cancelAndFinishNow()
                throw error
            }

            if isCancelled() {
                continuation.finish()
                consumer.cancel()
                await analyzer.cancelAndFinishNow()
                throw VoiceASRError.cancelled
            }

            lock.withLock {
                self.analyzer = analyzer
                self.resultsTask = consumer
            }

            await attachAudioPipeline(continuation: continuation, targetFormat: bestFormat, fallback: nil)
            Log.voice.notice("Apple SpeechAnalyzer ready for locale \(matched.identifier, privacy: .public)")
            resolveStart(error: nil)
        } catch {
            resolveStart(error: error)
            throw error
        }
    }

    func appendPCM16k(_ samples: [Float]) {
        guard !samples.isEmpty, !isCancelled() else { return }
        audioQueue.async { [weak self] in
            self?.handlePCM16kOnAudioQueue(samples)
        }
    }

    func finish() async throws -> String {
        try await waitUntilStarted()

        let fallback = lock.withLock { fallbackSession }
        if let fallback {
            await closeAudioPipeline()
            return try await fallback.finish()
        }

        // 先排空 audioQueue 上所有已采集缓冲并结束输入流，再通知 SpeechAnalyzer 定稿。
        await closeAudioPipeline()

        let state = lock.withLock { () -> (SpeechAnalyzer?, Task<Void, Never>?) in
            let activeAnalyzer = analyzer
            let consumer = resultsTask
            analyzer = nil
            resultsTask = nil
            return (activeAnalyzer, consumer)
        }

        if let activeAnalyzer = state.0 {
            try? await activeAnalyzer.finalizeAndFinishThroughEndOfInput()
        }
        if let consumer = state.1 {
            await consumer.value
        }

        let output = lock.withLock {
            AppleSpeechEngine.joinSegments(finalizedText, volatileText)
        }
        return VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(
            VoiceTextProcessor.collapseRedundantSpaces(output)
        )
    }

    func cancel() {
        let state = lock.withLock { () -> (LegacyAppleSpeechSession?, SpeechAnalyzer?, Task<Void, Never>?, [CheckedContinuation<Void, Error>]) in
            cancelled = true
            let fallback = fallbackSession
            let activeAnalyzer = analyzer
            let consumer = resultsTask
            let waiters = startWaiters
            startResolved = true
            startFailure = VoiceASRError.cancelled
            startWaiters.removeAll()
            analyzer = nil
            resultsTask = nil
            fallbackSession = nil
            return (fallback, activeAnalyzer, consumer, waiters)
        }

        for waiter in state.3 {
            waiter.resume(throwing: VoiceASRError.cancelled)
        }
        audioQueue.async { [weak self] in
            guard let self else { return }
            self.audioClosed = true
            self.audioInputContinuation?.finish()
            self.audioInputContinuation = nil
            self.audioFallbackSession = nil
            self.audioConverter = nil
            self.pendingPCM16k.removeAll(keepingCapacity: false)
        }

        state.0?.cancel()
        state.2?.cancel()
        if let activeAnalyzer = state.1 {
            Task { await activeAnalyzer.cancelAndFinishNow() }
        }
    }

    // MARK: - 启动同步与音频队列

    private func isCancelled() -> Bool {
        lock.withLock { cancelled }
    }

    private func checkNotCancelled() throws {
        if isCancelled() {
            throw VoiceASRError.cancelled
        }
    }

    private func resolveStart(error: Error?) {
        let waiters = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            guard !startResolved else { return [] }
            startResolved = true
            startFailure = error
            let copy = startWaiters
            startWaiters.removeAll()
            return copy
        }
        for waiter in waiters {
            if let error {
                waiter.resume(throwing: error)
            } else {
                waiter.resume(returning: ())
            }
        }
    }

    private func waitUntilStarted() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let immediate: Result<Void, Error>? = lock.withLock {
                if cancelled { return .failure(VoiceASRError.cancelled) }
                if startResolved {
                    if let startFailure { return .failure(startFailure) }
                    return .success(())
                }
                startWaiters.append(continuation)
                return nil
            }
            if let immediate {
                continuation.resume(with: immediate)
            }
        }
    }

    private func attachAudioPipeline(
        continuation: AsyncStream<AnalyzerInput>.Continuation?,
        targetFormat: AVAudioFormat?,
        fallback: LegacyAppleSpeechSession?
    ) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            audioQueue.async { [weak self] in
                defer { done.resume() }
                guard let self, !self.audioClosed else {
                    continuation?.finish()
                    return
                }
                self.audioInputContinuation = continuation
                self.audioTargetFormat = targetFormat
                self.audioFallbackSession = fallback
                let queued = self.pendingPCM16k
                self.pendingPCM16k.removeAll(keepingCapacity: false)
                for chunk in queued {
                    self.deliverPCM16kOnAudioQueue(chunk)
                }
            }
        }
    }

    private func closeAudioPipeline() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            audioQueue.async { [weak self] in
                defer { done.resume() }
                guard let self else { return }
                self.audioClosed = true
                self.audioInputContinuation?.finish()
                self.audioInputContinuation = nil
                self.audioFallbackSession = nil
                self.audioConverter = nil
                self.pendingPCM16k.removeAll(keepingCapacity: false)
            }
        }
    }

    private func handlePCM16kOnAudioQueue(_ samples: [Float]) {
        guard !audioClosed else { return }
        if audioInputContinuation != nil || audioFallbackSession != nil {
            deliverPCM16kOnAudioQueue(samples)
            return
        }
        if pendingPCM16k.count < Self.maxPendingChunks {
            pendingPCM16k.append(samples)
        }
    }

    private func deliverPCM16kOnAudioQueue(_ samples: [Float]) {
        if let fallback = audioFallbackSession {
            fallback.appendPCM16k(samples)
            return
        }
        guard let continuation = audioInputContinuation else { return }
        guard let desiredFormat = audioTargetFormat else {
            if let buffer = VoicePCMBufferBuilder.makeFloat32Buffer(samples) {
                continuation.yield(AnalyzerInput(buffer: buffer))
            }
            return
        }

        if desiredFormat.sampleRate == 16_000 && desiredFormat.channelCount == 1 {
            if desiredFormat.commonFormat == .pcmFormatFloat32,
               let buffer = VoicePCMBufferBuilder.makeFloat32Buffer(samples) {
                continuation.yield(AnalyzerInput(buffer: buffer))
                return
            }
            if desiredFormat.commonFormat == .pcmFormatInt16,
               let buffer = VoicePCMBufferBuilder.makeInt16Buffer(samples, format: desiredFormat) {
                continuation.yield(AnalyzerInput(buffer: buffer))
                return
            }
        }

        guard let sourceBuffer = VoicePCMBufferBuilder.makeFloat32Buffer(samples),
              let converted = convertOnAudioQueue(sourceBuffer, to: desiredFormat) else { return }
        continuation.yield(AnalyzerInput(buffer: converted))
    }

    private func convertOnAudioQueue(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format {
            return buffer
        }
        let activeConverter: AVAudioConverter?
        if let existing = audioConverter, existing.outputFormat == format {
            activeConverter = existing
        } else {
            let created = AVAudioConverter(from: VoicePCMBufferBuilder.sourceFormat16kFloat, to: format)
            audioConverter = created
            activeConverter = created
        }

        guard let activeConverter else { return nil }
        let ratio = format.sampleRate / max(1, buffer.format.sampleRate)
        let capacity = AVAudioFrameCount(max(1, ceil(Double(buffer.frameLength) * ratio) + 32))
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }

        var consumed = false
        var error: NSError?
        let status = activeConverter.convert(to: output, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, output.frameLength > 0 else { return nil }
        return output
    }
}

private final class LegacyAppleSpeechSession: VoiceASRSession, @unchecked Sendable {
    let engineLabel = L("Apple 本地")
    let supportsPartialResults = true
    private static let segmentDurationSeconds: TimeInterval = 53.0
    private static let maxPendingChunks = 2_000

    private let locale: Locale
    private let lock = NSLock()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var committedText = ""
    private var currentSegmentText = ""
    private var segmentStartedAt: TimeInterval = 0
    private var onPartial: (@Sendable (String) -> Void)?
    private var onDraftUpdate: (@Sendable (VoiceLiveDraft) -> Void)?
    private var finishContinuation: CheckedContinuation<String, Error>?
    private var segmentRotationWork: DispatchWorkItem?
    private var pendingPCM16k: [[Float]] = []
    private var isStarted = false
    private var isCancelled = false
    private var isFinishing = false
    private var startResolved = false
    private var startFailure: Error?
    private var startWaiters: [CheckedContinuation<Void, Error>] = []

    init(locale: Locale) {
        self.locale = locale
    }

    func setOnDraftUpdate(_ handler: (@Sendable (VoiceLiveDraft) -> Void)?) {
        lock.withLock {
            self.onDraftUpdate = handler
        }
    }

    func start(onPartial: @escaping @Sendable (String) -> Void) async throws {
        lock.withLock {
            self.startResolved = false
            self.startFailure = nil
        }

        do {
            guard let recognizer = SFSpeechRecognizer(locale: locale) else {
                throw VoiceASRError.onDeviceModelNotReady(locale.identifier)
            }
            guard recognizer.supportsOnDeviceRecognition else {
                // 严禁在用户未明确同意的情况下静默回退到云端识别。
                throw VoiceASRError.onDeviceModelNotReady(locale.identifier)
            }
            guard recognizer.isAvailable else {
                throw VoiceASRError.engineUnavailable(L("Apple 语音识别当前不可用"))
            }

            let cancelledNow = lock.withLock { () -> Bool in
                if self.isCancelled { return true }
                self.recognizer = recognizer
                self.onPartial = onPartial
                self.committedText = ""
                self.currentSegmentText = ""
                self.isFinishing = false
                self.isStarted = true
                return false
            }
            if cancelledNow {
                throw VoiceASRError.cancelled
            }

            startSegmentLocked(recognizer: recognizer)

            let queued = lock.withLock { () -> [[Float]] in
                let copy = pendingPCM16k
                pendingPCM16k.removeAll(keepingCapacity: false)
                return copy
            }
            for chunk in queued {
                appendPCM16k(chunk)
            }
            resolveStart(error: nil)
        } catch {
            resolveStart(error: error)
            throw error
        }
    }

    func appendPCM16k(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        let shouldRotate: Bool
        let activeRecognizer: SFSpeechRecognizer?
        lock.lock()
        if isCancelled || isFinishing {
            lock.unlock()
            return
        }
        if !isStarted {
            if pendingPCM16k.count < Self.maxPendingChunks {
                pendingPCM16k.append(samples)
            }
            lock.unlock()
            return
        }
        if let buffer = VoicePCMBufferBuilder.makeFloat32Buffer(samples) {
            request?.append(buffer)
        }
        shouldRotate = (ProcessInfo.processInfo.systemUptime - segmentStartedAt) >= Self.segmentDurationSeconds
        activeRecognizer = recognizer
        lock.unlock()

        if shouldRotate, let activeRecognizer {
            rotateSegment(recognizer: activeRecognizer)
        }
    }

    func finish() async throws -> String {
        try await waitUntilStarted()

        return try await withCheckedThrowingContinuation { continuation in
            let state = lock.withLock { () -> (Bool, SFSpeechAudioBufferRecognitionRequest?, SFSpeechRecognitionTask?, String) in
                if isCancelled {
                    return (true, nil, nil, "")
                }
                isFinishing = true
                finishContinuation = continuation
                let snapshot = AppleSpeechEngine.joinSegments(committedText, currentSegmentText)
                return (false, request, task, snapshot)
            }
            if state.0 {
                continuation.resume(throwing: VoiceASRError.cancelled)
                return
            }

            segmentRotationWork?.cancel()
            state.1?.endAudio()
            if state.2 == nil {
                completeFinish(with: state.3)
                return
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self else { return }
                let fallback = self.lock.withLock { AppleSpeechEngine.joinSegments(self.committedText, self.currentSegmentText) }
                self.completeFinish(with: fallback)
            }
        }
    }

    func cancel() {
        let state = lock.withLock { () -> (SFSpeechAudioBufferRecognitionRequest?, SFSpeechRecognitionTask?, CheckedContinuation<String, Error>?, [CheckedContinuation<Void, Error>]) in
            isCancelled = true
            let activeRequest = request
            let activeTask = task
            let continuation = finishContinuation
            let waiters = startWaiters
            startResolved = true
            startFailure = VoiceASRError.cancelled
            startWaiters.removeAll()
            request = nil
            task = nil
            finishContinuation = nil
            pendingPCM16k.removeAll(keepingCapacity: false)
            return (activeRequest, activeTask, continuation, waiters)
        }

        for waiter in state.3 {
            waiter.resume(throwing: VoiceASRError.cancelled)
        }
        segmentRotationWork?.cancel()
        state.0?.endAudio()
        state.1?.cancel()
        state.2?.resume(throwing: VoiceASRError.cancelled)
    }

    private func resolveStart(error: Error?) {
        let waiters = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            guard !startResolved else { return [] }
            startResolved = true
            startFailure = error
            let copy = startWaiters
            startWaiters.removeAll()
            return copy
        }
        for waiter in waiters {
            if let error {
                waiter.resume(throwing: error)
            } else {
                waiter.resume(returning: ())
            }
        }
    }

    private func waitUntilStarted() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let immediate: Result<Void, Error>? = lock.withLock {
                if isCancelled { return .failure(VoiceASRError.cancelled) }
                if startResolved {
                    if let startFailure { return .failure(startFailure) }
                    return .success(())
                }
                startWaiters.append(continuation)
                return nil
            }
            if let immediate {
                continuation.resume(with: immediate)
            }
        }
    }

    private func startSegmentLocked(recognizer: SFSpeechRecognizer) {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true

        lock.lock()
        self.request = request
        self.currentSegmentText = ""
        self.segmentStartedAt = ProcessInfo.processInfo.systemUptime
        lock.unlock()

        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let error {
                Log.voice.error("Legacy SFSpeechRecognizer callback error: \(error.localizedDescription, privacy: .public)")
            }
            self.lock.lock()
            if self.isCancelled {
                self.lock.unlock()
                return
            }
            var combined: String?
            var draft: VoiceLiveDraft?
            var callback: (@Sendable (String) -> Void)?
            var draftCallback: (@Sendable (VoiceLiveDraft) -> Void)?
            var finishText: String?

            if let result {
                self.currentSegmentText = result.bestTranscription.formattedString
                let cleanCommitted = AppleSpeechEngine.cleanLivePreview(self.committedText)
                let cleanVolatile = AppleSpeechEngine.cleanLivePreview(self.currentSegmentText)
                draft = VoiceLiveDraft(committed: cleanCommitted, volatile: cleanVolatile)
                combined = AppleSpeechEngine.cleanLivePreview(
                    AppleSpeechEngine.joinSegments(self.committedText, self.currentSegmentText)
                )
                callback = self.onPartial
                draftCallback = self.onDraftUpdate
                if result.isFinal && self.isFinishing {
                    finishText = combined
                }
            } else if error != nil && self.isFinishing {
                finishText = AppleSpeechEngine.joinSegments(self.committedText, self.currentSegmentText)
            }
            self.lock.unlock()

            if let draft, !draft.isEmpty {
                draftCallback?(draft)
            }
            if let combined, !combined.isEmpty {
                callback?(combined)
            }
            if let finishText {
                self.completeFinish(with: finishText)
            }
        }

        lock.lock()
        self.task = task
        lock.unlock()
    }

    private func rotateSegment(recognizer: SFSpeechRecognizer) {
        lock.lock()
        let oldRequest = request
        let oldTask = task
        committedText = AppleSpeechEngine.joinSegments(committedText, currentSegmentText)
        currentSegmentText = ""
        request = nil
        task = nil
        lock.unlock()

        oldRequest?.endAudio()
        oldTask?.finish()
        startSegmentLocked(recognizer: recognizer)
    }

    private func completeFinish(with text: String) {
        lock.lock()
        guard let continuation = finishContinuation else {
            lock.unlock()
            return
        }
        finishContinuation = nil
        let activeTask = task
        task = nil
        request = nil
        lock.unlock()

        activeTask?.cancel()
        let cleaned = VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(
            VoiceTextProcessor.collapseRedundantSpaces(text)
        )
        continuation.resume(returning: cleaned)
    }
}
