// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import SwiftUI

struct DownloadToastItem: Equatable, Identifiable {
    let id = UUID()
    let message: String
    let symbol: String
    let tint: Color
    let actionTitle: String?
    let action: (() -> Void)?
    let isError: Bool

    static func == (lhs: DownloadToastItem, rhs: DownloadToastItem) -> Bool {
        lhs.id == rhs.id && lhs.message == rhs.message && lhs.isError == rhs.isError
    }
}

private struct ManualTaskLaunchParams {
    let url: URL?
    let torrentData: Data?
    let destURL: URL
    let maxConnections: Int?
    let headers: [String: String]
    let expectedSHA256: String?
    let existingAria2GID: String?
    let prefersRemoteFilename: Bool
}

@MainActor
final class DownloadWorkbenchController: ObservableObject {
    private(set) static var isInstantiated = false
    static let shared: DownloadWorkbenchController = {
        isInstantiated = true
        return DownloadWorkbenchController()
    }()

    static let maxTorrentFileBytes = 32 * 1024 * 1024

    @Published var engineState: DownloadEngineState = .idleStandby(version: nil)
    @Published var tasks: [DownloadTaskRecord] = []
    @Published var globalSpeedBytesPerSec: Int64 = 0
    @Published var activeConnections: Int = 0
    @Published var lastError: String?
    @Published var toast: DownloadToastItem?
    @Published private(set) var diagnosticLogs: [String] = []
    @Published private(set) var speedHistory: [Double] = Array(repeating: 0, count: 20)

    let engine: DownloadEngineService
    private let persistenceURL: URL
    private var activeManualTasks: [UUID: Task<Void, Never>] = [:]
    private var launchParamsByID: [UUID: ManualTaskLaunchParams] = [:]
    private var pendingQueue: [UUID] = []
    private var rawManualURLs: [UUID: URL] = [:]
    private var rawTorrentDataByID: [UUID: Data] = [:]
    private var rawHeadersByID: [UUID: [String: String]] = [:]
    private var lastCheckedPasteboardChangeCount = -1
    private var toastClearTask: Task<Void, Never>?
    private var sparklineTask: Task<Void, Never>?
    private var isWindowVisible = false
    private var lastProgressPushAt: TimeInterval = 0

    private static let maxDiagnosticLogs = 200
    private static let logTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var activeCount: Int {
        tasks.filter { $0.status.isActive }.count
    }

    var failedCount: Int {
        tasks.filter { $0.status == .failed }.count
    }

    var pausedCount: Int {
        tasks.filter { $0.status == .paused }.count
    }

    var effectiveSpeedBytesPerSec: Double {
        let taskSum = tasks.filter { $0.status == .active }.reduce(0.0) { $0 + $1.bytesPerSec }
        return max(Double(globalSpeedBytesPerSec), taskSum)
    }

    var effectiveActiveConnections: Int {
        let taskSum = tasks.filter { $0.status == .active }.reduce(0) { $0 + $1.connections }
        return max(activeConnections, taskSum)
    }

    var detectedBinary: Aria2DetectedBinary? {
        engine.detectBinary()
    }

    var currentProxy: DownloadDetectedProxy {
        DownloadProxyDetector.detect(config: engine.currentConfig())
    }

    static func defaultPersistenceURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("PrismKit/data/downloads-tasks.json", isDirectory: false)
    }

    static func hasAutoResumableTasksOnDisk(persistenceURL: URL? = nil) -> Bool {
        let url = persistenceURL ?? defaultPersistenceURL()
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([DownloadTaskRecord].self, from: data) else {
            return false
        }
        return decoded.contains { $0.status.isActive && canAutoResume($0) }
    }

    init(
        engine: DownloadEngineService = .shared,
        persistenceURL: URL? = nil
    ) {
        self.engine = engine
        self.persistenceURL = persistenceURL ?? Self.defaultPersistenceURL()
        loadPersistedTasks()
        wireEngineCallbacks()
        engineState = engine.currentEngineState()

        if engine.currentConfig().restartResumePolicy == .autoResume {
            let resumable = tasks.filter { $0.status == .queued && Self.canAutoResume($0) }
            if !resumable.isEmpty {
                for record in resumable.reversed() {
                    if let url = URL(string: record.sanitizedURL) {
                        rawManualURLs[record.taskID] = url
                        enqueueTask(
                            record.taskID,
                            params: ManualTaskLaunchParams(
                                url: url,
                                torrentData: nil,
                                destURL: URL(fileURLWithPath: record.destinationPath),
                                maxConnections: nil,
                                headers: [:],
                                expectedSHA256: record.expectedSHA256,
                                existingAria2GID: record.aria2GID,
                                prefersRemoteFilename: record.prefersRemoteFilename
                            ),
                            autoPump: false
                        )
                    }
                }
                Task { @MainActor [weak self] in
                    self?.pumpQueue()
                }
            }
        }
    }

    private func wireEngineCallbacks() {
        engine.sidecar.onEndpointStarted = { [weak self] ep in
            Task { @MainActor in
                self?.engineState = .aria2Running(version: ep.version)
                self?.appendDiagnosticLog("aria2c ready v\(ep.version) pid=\(ep.pid) port=\(ep.port)")
            }
        }
        engine.sidecar.onEndpointStopped = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.engineState = self.engine.currentEngineState()
                self.globalSpeedBytesPerSec = 0
                self.activeConnections = 0
                self.recordSpeedSample()
            }
        }
        engine.onEngineStateChanged = { [weak self] state in
            Task { @MainActor in
                self?.engineState = state
                self?.appendDiagnosticLog("engine state -> \(self?.engineStateLogLabel(state) ?? "")")
            }
        }
        engine.onGlobalStatsUpdated = { [weak self] stat, active in
            Task { @MainActor in
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let minInterval = 1.0 / PrismMotion.progressThrottleHz
                if now - self.lastProgressPushAt < minInterval && !active.isEmpty {
                    return
                }
                self.lastProgressPushAt = now
                self.globalSpeedBytesPerSec = active.isEmpty ? 0 : stat.downloadSpeedBytes
                self.activeConnections = active.reduce(0) { $0 + $1.connections }
                self.recordSpeedSample()
                self.syncSparklineTimer()
                for snap in active {
                    if let idx = self.tasks.firstIndex(where: { $0.aria2GID == snap.gid }) {
                        self.tasks[idx].completedBytes = snap.completedLength
                        if snap.totalLength > 0 {
                            self.tasks[idx].totalBytes = max(snap.totalLength, snap.completedLength)
                        }
                        self.tasks[idx].bytesPerSec = Double(snap.downloadSpeed)
                        self.tasks[idx].connections = snap.connections
                        self.tasks[idx].bitfield = snap.bitfield
                        self.tasks[idx].numPieces = snap.numPieces
                        if !snap.filePaths.isEmpty {
                            self.tasks[idx].childFileCount = max(1, snap.filePaths.count)
                            self.tasks[idx].completedFileCount = snap.completedFileCount
                            if self.tasks[idx].prefersRemoteFilename,
                               let firstPath = snap.filePaths.first,
                               !firstPath.isEmpty,
                               (snap.completedLength > 0 || snap.totalLength > 0) {
                                let leaf = URL(fileURLWithPath: firstPath).lastPathComponent
                                if !leaf.isEmpty {
                                    self.tasks[idx].title = leaf
                                    if !self.tasks[idx].isBitTorrentLike {
                                        self.tasks[idx].taskKind = Self.inferTaskKind(for: leaf)
                                    }
                                }
                                self.tasks[idx].destinationPath = firstPath
                                self.tasks[idx].prefersRemoteFilename = false
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Persistence (Zero Secrets / Signed URLs + Auto-Resume Policy)

    static func canAutoResume(_ record: DownloadTaskRecord) -> Bool {
        guard record.originKind == .userManual else { return false }
        guard record.resumable else { return false }
        guard record.sourceLabel != "Torrent" else { return false }
        guard !record.sanitizedURL.contains("[REDACTED]") else { return false }
        guard let url = URL(string: record.sanitizedURL),
              let scheme = url.scheme?.lowercased() else {
            return false
        }
        if DownloadRedactor.hasSignedQuery(url) {
            return false
        }
        if scheme == "http" || scheme == "https" {
            return url.host != nil
        }
        if scheme == "magnet" {
            return DownloadRedactor.isMagnetURI(record.sanitizedURL)
        }
        return false
    }

    static func reconcileOnLoad(_ records: [DownloadTaskRecord], policy: DownloadRestartPolicy) -> [DownloadTaskRecord] {
        records.map { original in
            let resumableBeforeSanitize = canAutoResume(original)
            var copy = original
            copy.sanitizedURL = DownloadRedactor.sanitizeURLString(copy.sanitizedURL)
            if copy.status.isActive {
                copy.bytesPerSec = 0
                copy.etaSeconds = nil
                copy.connections = 0
                if policy == .autoResume && resumableBeforeSanitize {
                    copy.status = .queued
                    copy.statusText = L("排队中")
                } else {
                    copy.status = .paused
                    copy.statusText = policy == .autoResume
                        ? L("已暂停（需重新确认链接）")
                        : L("已暂停（断点已保留）")
                }
            }
            return copy
        }
    }

    private func loadPersistedTasks() {
        guard let data = try? Data(contentsOf: persistenceURL),
              let decoded = try? JSONDecoder().decode([DownloadTaskRecord].self, from: data) else {
            return
        }
        let policy = engine.currentConfig().restartResumePolicy
        tasks = Self.reconcileOnLoad(decoded, policy: policy)
    }

    private func savePersistedTasks() {
        let sanitised = tasks.map { item -> DownloadTaskRecord in
            var copy = item
            if let rawURL = rawManualURLs[item.taskID], DownloadRedactor.hasSignedQuery(rawURL) {
                copy.resumable = false
            }
            if let headers = rawHeadersByID[item.taskID], !headers.isEmpty {
                copy.resumable = false
            }
            copy.sanitizedURL = DownloadRedactor.sanitizeURLString(copy.sanitizedURL)
            if let err = copy.errorMessage {
                copy.errorMessage = DownloadRedactor.redact(err)
            }
            return copy
        }
        guard let data = try? JSONEncoder().encode(sanitised) else { return }
        try? Aria2SidecarManager.writeOwnerOnlyFile(at: persistenceURL, contents: data)
    }

    // MARK: - Input & Header Parsing

    static func parseValidHTTPURLs(from rawText: String) -> [URL] {
        parseSupportedInputs(from: rawText, allowMagnet: false).httpURLs
    }

    static func parseSupportedInputs(from rawText: String, allowMagnet: Bool) -> (httpURLs: [URL], magnetURLs: [URL]) {
        var httpURLs: [URL] = []
        var magnetURLs: [URL] = []
        for rawLine in rawText.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if DownloadRedactor.isMagnetURI(line) {
                if allowMagnet, let url = URL(string: line) {
                    magnetURLs.append(url)
                }
                continue
            }
            if let url = URL(string: line),
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https",
               url.host != nil {
                httpURLs.append(url)
            }
        }
        return (httpURLs, magnetURLs)
    }

    static func parseCustomHeaders(from rawText: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in rawText.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !value.isEmpty else { continue }
            let isValidName = name.allSatisfy { ch in
                ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_")
            }
            if isValidName {
                result[name] = value
            }
        }
        return result
    }

    static func magnetDisplayTitle(from magnetURL: URL) -> String {
        if let components = URLComponents(url: magnetURL, resolvingAgainstBaseURL: false) {
            if let dn = components.queryItems?.first(where: { $0.name.lowercased() == "dn" })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !dn.isEmpty {
                return dn
            }
            if let xt = components.queryItems?.first(where: { $0.name.lowercased() == "xt" })?.value,
               let range = xt.lowercased().range(of: "urn:btih:") {
                let hash = String(xt[range.upperBound...])
                if hash.count >= 8 {
                    return "Magnet-\(hash.prefix(12))"
                }
            }
        }
        return L("磁力链接任务")
    }

    // MARK: - On-Demand Clipboard URL Prefill & App Activate Toast

    static func extractClipboardHTTPURL(from text: String?, mode: DownloadClipboardMode) -> String? {
        extractClipboardDownloadURL(from: text, mode: mode, allowMagnet: false)
    }

    static func extractClipboardDownloadURL(
        from text: String?,
        mode: DownloadClipboardMode,
        allowMagnet: Bool
    ) -> String? {
        guard mode == .onNewDownloadSheet || mode == .onAppActivate else { return nil }
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if allowMagnet && DownloadRedactor.isMagnetURI(raw) {
            return raw
        }
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
        return raw
    }

    func prefillURLFromClipboardIfAllowed() -> String? {
        let cfg = engine.currentConfig()
        let mode = cfg.clipboardDetectionMode
        guard mode == .onNewDownloadSheet || mode == .onAppActivate else { return nil }
        return Self.extractClipboardDownloadURL(
            from: NSPasteboard.general.string(forType: .string),
            mode: mode,
            allowMagnet: cfg.enableMagnetBT
        )
    }

    @discardableResult
    func checkClipboardOnAppActivate(
        pasteboardText: String? = nil,
        changeCount: Int? = nil
    ) -> String? {
        let cfg = engine.currentConfig()
        guard cfg.enabled, cfg.clipboardDetectionMode == .onAppActivate else { return nil }
        let currentChange = changeCount ?? NSPasteboard.general.changeCount
        guard currentChange != lastCheckedPasteboardChangeCount else { return nil }
        lastCheckedPasteboardChangeCount = currentChange

        let text = pasteboardText ?? NSPasteboard.general.string(forType: .string)
        guard let detected = Self.extractClipboardDownloadURL(
            from: text,
            mode: cfg.clipboardDetectionMode,
            allowMagnet: cfg.enableMagnetBT
        ) else {
            return nil
        }
        let sanitized = DownloadRedactor.sanitizeURLString(detected)
        if tasks.contains(where: { $0.sanitizedURL == sanitized }) {
            return nil
        }
        guard let url = URL(string: detected) else { return nil }
        showToast(
            L("检测到剪贴板下载链接"),
            symbol: "doc.on.clipboard",
            tint: .cyan,
            actionTitle: L("下载"),
            action: { [weak self] in
                self?.addManualDownloads(urls: [url])
            }
        )
        return detected
    }

    // MARK: - Config Sync & Engine Actions

    func applyConfig(_ config: DownloadConfig) {
        engineState = engine.currentEngineState(config: config)
        pumpQueue()
        Task {
            await engine.applyGlobalOptions(config: config)
        }
    }

    func showToast(
        _ message: String,
        symbol: String = "info.circle.fill",
        tint: Color = .cyan,
        isError: Bool = false,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        toastClearTask?.cancel()
        let item = DownloadToastItem(
            message: DownloadRedactor.redact(message),
            symbol: symbol,
            tint: tint,
            actionTitle: actionTitle,
            action: action,
            isError: isError
        )
        toast = item
        let ttl: UInt64 = isError ? 6_000_000_000 : (actionTitle != nil ? 6_500_000_000 : 3_200_000_000)
        toastClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: ttl)
            guard !Task.isCancelled else { return }
            if self?.toast?.id == item.id {
                self?.toast = nil
            }
        }
    }

    func appendDiagnosticLog(_ line: String) {
        let stamp = Self.logTimeFormatter.string(from: Date())
        let redacted = DownloadRedactor.redact(line)
        diagnosticLogs.append("[\(stamp)] \(redacted)")
        if diagnosticLogs.count > Self.maxDiagnosticLogs {
            diagnosticLogs.removeFirst(diagnosticLogs.count - Self.maxDiagnosticLogs)
        }
    }

    func clearDiagnosticLogs() {
        diagnosticLogs.removeAll()
    }

    func diagnosticSummary(for task: DownloadTaskRecord) -> String {
        var lines: [String] = [
            "Task: \(task.title)",
            "Kind: \(task.taskKind.rawValue) · Origin: \(task.originKind.rawValue)",
            "Engine: \(task.engineKind.rawValue) · Status: \(task.status.rawValue)",
            "Progress: \(task.completedBytes) / \(task.totalBytes) bytes · Connections: \(task.connections)",
            "Source: \(DownloadRedactor.sanitizeURLString(task.sanitizedURL))",
        ]
        if task.childFileCount > 1 {
            lines.append("Files: \(task.completedFileCount) / \(task.childFileCount)")
        }
        if !task.destinationPath.isEmpty {
            lines.append("Path: \(task.destinationPath)")
        }
        if let verified = task.verifiedSHA256 {
            lines.append("SHA256: \(verified)")
        }
        if let code = task.errorCode {
            lines.append("ErrorCode: \(code)")
        }
        if let err = task.errorMessage {
            lines.append("Error: \(DownloadRedactor.redact(err))")
        }
        let recent = diagnosticLogs.suffix(8)
        if !recent.isEmpty {
            lines.append("--- Recent Logs ---")
            lines.append(contentsOf: recent)
        }
        return DownloadRedactor.redact(lines.joined(separator: "\n"))
    }

    func proxyDiagnosticDescription() -> String {
        switch currentProxy {
        case .direct:
            return L("直连")
        case .http(let url):
            return DownloadRedactor.sanitizeURLString(url)
        case .socks5Only(let socks):
            return L("SOCKS5（已跳过直连）：%@", DownloadRedactor.sanitizeURLString(socks))
        }
    }

    private func engineStateLogLabel(_ state: DownloadEngineState) -> String {
        switch state {
        case .aria2Running(let v): "aria2Running(\(v))"
        case .aria2Starting: "aria2Starting"
        case .nativeFallback(let r): "nativeFallback(\(DownloadRedactor.redact(r ?? "none")))"
        case .idleStandby(let v): "idleStandby(\(v ?? "none"))"
        case .engineError(let r): "engineError(\(DownloadRedactor.redact(r)))"
        }
    }

    func refreshEngineStatus() {
        let bin = engine.detectBinary(forceRefresh: true)
        engineState = engine.currentEngineState()
        appendDiagnosticLog("binary probe -> \(bin.map { "\($0.source.rawValue) v\($0.version) \($0.path)" } ?? "not found")")
    }

    func setWindowVisible(_ visible: Bool) {
        isWindowVisible = visible
        engine.setWindowVisible(visible)
        syncSparklineTimer()
    }

    func toggleSpeedLimit() {
        var cfg = ConfigStore.shared.config
        cfg.downloads.speedLimitEnabled.toggle()
        ConfigStore.shared.config = cfg
        applyConfig(cfg.downloads)
    }

    func setSpeedLimit(enabled: Bool, mbps: Int? = nil) {
        var cfg = ConfigStore.shared.config
        cfg.downloads.speedLimitEnabled = enabled
        if let mbps {
            cfg.downloads.speedLimitMBps = min(max(mbps, 1), 1000)
        }
        ConfigStore.shared.config = cfg
        applyConfig(cfg.downloads)
    }

    // MARK: - Manual HTTP(S) / Magnet / Torrent Downloads

    @discardableResult
    func addManualDownloads(
        urls: [URL],
        destinationDirectory: URL? = nil,
        customFilename: String? = nil,
        maxConnectionsOverride: Int? = nil,
        expectedSHA256: String? = nil,
        headers: [String: String] = [:]
    ) -> [DownloadTaskRecord] {
        let cfg = engine.currentConfig()
        if cfg.notifyOnComplete {
            DownloadCompletionNotifier.requestAuthorizationIfNeeded()
        }
        let dir = destinationDirectory ?? cfg.resolvedDirectoryURL
        let normalizedSHA = urls.count == 1 ? DownloadEngineService.normalizedSHA256(expectedSHA256) : nil
        var created: [DownloadTaskRecord] = []

        for url in urls {
            let isMagnet = DownloadRedactor.isMagnetURI(url.absoluteString)
            let taskID = UUID()
            let finalName: String
            let destURL: URL
            let prefersRemote: Bool
            if isMagnet {
                finalName = Self.magnetDisplayTitle(from: url)
                destURL = dir
                prefersRemote = false
            } else {
                let explicitCustom = (urls.count == 1)
                    ? customFilename?.trimmingCharacters(in: .whitespacesAndNewlines)
                    : nil
                let hasExplicitName = (explicitCustom?.isEmpty == false)
                let preferredName: String
                if hasExplicitName, let explicitCustom {
                    preferredName = DownloadRemoteFilename.sanitize(explicitCustom)
                    prefersRemote = false
                } else {
                    preferredName = DownloadRemoteFilename.placeholderTitle(for: url, taskID: taskID)
                    prefersRemote = true
                }
                destURL = Self.uniqueDestinationURL(in: dir, preferredName: preferredName, allowExisting: hasExplicitName)
                finalName = destURL.lastPathComponent
            }

            let now = Date()
            let record = DownloadTaskRecord(
                taskID: taskID,
                aria2GID: nil,
                originKind: .userManual,
                taskKind: isMagnet ? .genericFile : Self.inferTaskKind(for: finalName),
                title: finalName,
                sourceLabel: isMagnet ? "Magnet" : L("直链"),
                sanitizedURL: DownloadRedactor.sanitizeURLString(url.absoluteString),
                destinationPath: destURL.path,
                engineKind: engine.canUseAria2(config: cfg) ? .aria2 : .nativeURLSession,
                status: .queued,
                statusText: L("排队中"),
                completedBytes: 0,
                totalBytes: 0,
                bytesPerSec: 0,
                etaSeconds: nil,
                connections: 0,
                bitfield: nil,
                numPieces: 0,
                expectedSHA256: isMagnet ? nil : normalizedSHA,
                verifiedSHA256: nil,
                resumable: true,
                errorCode: nil,
                errorMessage: nil,
                createdAt: now,
                updatedAt: now,
                childFileCount: 1,
                completedFileCount: 0,
                prefersRemoteFilename: prefersRemote
            )
            rawManualURLs[taskID] = url
            if !headers.isEmpty && !isMagnet {
                rawHeadersByID[taskID] = headers
            }
            tasks.insert(record, at: 0)
            created.append(record)
            appendDiagnosticLog("queued \(finalName) from \(DownloadRedactor.sanitizeURLString(url.absoluteString))")
            enqueueTask(
                taskID,
                params: ManualTaskLaunchParams(
                    url: url,
                    torrentData: nil,
                    destURL: destURL,
                    maxConnections: maxConnectionsOverride,
                    headers: isMagnet ? [:] : headers,
                    expectedSHA256: isMagnet ? nil : normalizedSHA,
                    existingAria2GID: nil,
                    prefersRemoteFilename: prefersRemote
                ),
                autoPump: false
            )
        }
        savePersistedTasks()
        pumpQueue()
        return created
    }

    @discardableResult
    func addTorrentFiles(
        urls: [URL],
        destinationDirectory: URL? = nil,
        maxConnectionsOverride: Int? = nil
    ) -> [DownloadTaskRecord] {
        let cfg = engine.currentConfig()
        if cfg.notifyOnComplete {
            DownloadCompletionNotifier.requestAuthorizationIfNeeded()
        }
        let dir = destinationDirectory ?? cfg.resolvedDirectoryURL
        var created: [DownloadTaskRecord] = []

        for fileURL in urls {
            guard fileURL.pathExtension.lowercased() == "torrent" else { continue }
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size <= 0 || size > Self.maxTorrentFileBytes {
                let msg = L("种子文件无效或超出 32 MB 上限：%@", fileURL.lastPathComponent)
                lastError = msg
                showToast(msg, symbol: "exclamationmark.triangle.fill", tint: .orange, isError: true)
                continue
            }
            guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
                continue
            }
            let taskID = UUID()
            let title = fileURL.deletingPathExtension().lastPathComponent
            let now = Date()
            let record = DownloadTaskRecord(
                taskID: taskID,
                aria2GID: nil,
                originKind: .userManual,
                taskKind: .genericFile,
                title: title.isEmpty ? fileURL.lastPathComponent : title,
                sourceLabel: "Torrent",
                sanitizedURL: fileURL.lastPathComponent,
                destinationPath: dir.path,
                engineKind: .aria2,
                status: .queued,
                statusText: L("排队中"),
                completedBytes: 0,
                totalBytes: 0,
                bytesPerSec: 0,
                etaSeconds: nil,
                connections: 0,
                bitfield: nil,
                numPieces: 0,
                expectedSHA256: nil,
                verifiedSHA256: nil,
                resumable: true,
                errorCode: nil,
                errorMessage: nil,
                createdAt: now,
                updatedAt: now,
                childFileCount: 1,
                completedFileCount: 0
            )
            rawTorrentDataByID[taskID] = data
            tasks.insert(record, at: 0)
            created.append(record)
            appendDiagnosticLog("queued torrent \(fileURL.lastPathComponent)")
            enqueueTask(
                taskID,
                params: ManualTaskLaunchParams(
                    url: nil,
                    torrentData: data,
                    destURL: dir,
                    maxConnections: maxConnectionsOverride,
                    headers: [:],
                    expectedSHA256: nil,
                    existingAria2GID: nil,
                    prefersRemoteFilename: false
                ),
                autoPump: false
            )
        }
        savePersistedTasks()
        pumpQueue()
        return created
    }

    // MARK: - Concurrency Queue Scheduler

    private func enqueueTask(_ taskID: UUID, params: ManualTaskLaunchParams, autoPump: Bool = true) {
        launchParamsByID[taskID] = params
        pendingQueue.removeAll { $0 == taskID }
        pendingQueue.append(taskID)
        updateTask(taskID) {
            if $0.status != .active {
                $0.status = .queued
                $0.statusText = L("排队中")
                $0.errorCode = nil
                $0.errorMessage = nil
            }
        }
        if autoPump {
            pumpQueue()
        }
    }

    private func pumpQueue() {
        let limit = max(1, engine.currentConfig().maxConcurrentDownloads)
        while activeManualTasks.count < limit, !pendingQueue.isEmpty {
            let nextID = pendingQueue.removeFirst()
            guard tasks.contains(where: { $0.taskID == nextID && $0.status == .queued }),
                  let params = launchParamsByID[nextID] else {
                continue
            }
            launchManualTask(taskID: nextID, params: params)
        }
    }

    private func launchManualTask(taskID: UUID, params: ManualTaskLaunchParams) {
        let cfg = engine.currentConfig()
        let uris: [URL] = params.url.map { [$0] } ?? []
        let isSigned = uris.contains { DownloadRedactor.hasSignedQuery($0) }
            || !params.headers.isEmpty
            || DownloadRedactor.hasSensitiveHeaders(params.headers)
        let req = EngineDownloadRequest(
            taskID: taskID,
            uris: uris,
            destinationURL: params.destURL,
            originKind: .userManual,
            expectedSize: 0,
            expectedSHA256: params.expectedSHA256,
            maxConnections: params.maxConnections ?? cfg.maxConnectionsPerServer,
            minSplitSize: "10M",
            allowResume: true,
            allowSessionSave: !isSigned,
            headers: params.headers,
            torrentData: params.torrentData,
            existingAria2GID: params.existingAria2GID,
            prefersRemoteFilename: params.prefersRemoteFilename
        )
        activeManualTasks[taskID]?.cancel()
        activeManualTasks[taskID] = Task { @MainActor [weak self] in
            guard let self else { return }
            self.updateTask(taskID) {
                $0.status = .active
                $0.statusText = L("正在下载…")
            }
            self.syncSparklineTimer()
            do {
                let result = try await self.engine.downloadFile(
                    req,
                    onTaskRegistered: { kind, gid in
                        Task { @MainActor in
                            self.updateTask(taskID) {
                                $0.engineKind = kind
                                $0.aria2GID = gid
                            }
                        }
                    },
                    onStatusText: { statusText in
                        Task { @MainActor in
                            self.updateTask(taskID) {
                                $0.statusText = statusText
                            }
                        }
                    },
                    onPhase: { phase in
                        Task { @MainActor in
                            self.updateTask(taskID) {
                                if !$0.status.isTerminal && $0.status != .paused && $0.status != .verifying {
                                    $0.status = phase
                                }
                            }
                        }
                    },
                    onMetadata: { btName, resolvedPath, totalFiles, completedFiles in
                        Task { @MainActor in
                            self.updateTask(taskID) {
                                if let btName, !btName.isEmpty {
                                    $0.title = btName
                                    if !$0.isBitTorrentLike {
                                        $0.taskKind = Self.inferTaskKind(for: btName)
                                    }
                                }
                                if let resolvedPath, !resolvedPath.isEmpty {
                                    $0.destinationPath = resolvedPath
                                    if !$0.isBitTorrentLike && ($0.completedBytes > 0 || $0.totalBytes > 0 || FileManager.default.fileExists(atPath: resolvedPath)) {
                                        $0.prefersRemoteFilename = false
                                    }
                                }
                                $0.childFileCount = max(1, totalFiles)
                                $0.completedFileCount = completedFiles
                            }
                        }
                    },
                    onVerifying: {
                        Task { @MainActor in
                            self.updateTask(taskID) {
                                $0.status = .verifying
                                $0.statusText = L("正在校验 SHA-256…")
                            }
                        }
                    },
                    onProgress: { badge, done, total, bitfield, numPieces in
                        Task { @MainActor in
                            self.updateTask(taskID) {
                                $0.engineKind = badge.engineKind
                                $0.completedBytes = done
                                if total > 0 { $0.totalBytes = max(total, done) }
                                $0.bytesPerSec = badge.bytesPerSec
                                $0.connections = badge.connections
                                $0.bitfield = bitfield
                                $0.numPieces = numPieces
                                if total > done && badge.bytesPerSec > 1 {
                                    $0.etaSeconds = Int64((Double(total - done) / badge.bytesPerSec).rounded(.up))
                                } else {
                                    $0.etaSeconds = nil
                                }
                            }
                        }
                    }
                )
                self.activeManualTasks[taskID] = nil
                self.launchParamsByID.removeValue(forKey: taskID)
                let finalTitle = result.resolvedTitle ?? params.destURL.lastPathComponent
                let finalPath = result.resolvedDestinationURL?.path
                self.updateTask(taskID) {
                    $0.status = .completed
                    $0.engineKind = result.engineKind
                    if let resolvedTitle = result.resolvedTitle, !resolvedTitle.isEmpty {
                        $0.title = resolvedTitle
                        if !$0.isBitTorrentLike {
                            $0.taskKind = Self.inferTaskKind(for: resolvedTitle)
                        }
                    }
                    if let finalPath, !finalPath.isEmpty {
                        $0.destinationPath = finalPath
                    }
                    $0.prefersRemoteFilename = false
                    $0.completedBytes = result.bytesWritten
                    if $0.totalBytes == 0 || result.bytesWritten > $0.totalBytes {
                        $0.totalBytes = result.bytesWritten
                    }
                    if let verified = result.verifiedSHA256 {
                        $0.verifiedSHA256 = verified
                    }
                    $0.bytesPerSec = 0
                    $0.etaSeconds = 0
                    $0.connections = 0
                    $0.childFileCount = max(1, result.totalFileCount)
                    $0.completedFileCount = max(1, result.completedFileCount)
                    $0.statusText = L("已完成")
                }
                self.appendDiagnosticLog("completed \(finalTitle) (\(result.bytesWritten) B) via \(result.engineKind.rawValue)")
                self.resetSpeedIfIdle()
                self.savePersistedTasks()
                DownloadCompletionNotifier.notifyCompletion(
                    title: L("下载完成"),
                    body: finalTitle,
                    taskID: taskID,
                    config: self.engine.currentConfig()
                )
                self.pumpQueue()
            } catch is CancellationError {
                self.activeManualTasks[taskID] = nil
                self.updateTask(taskID) {
                    if $0.status != .cancelled {
                        $0.status = .paused
                        $0.statusText = L("已暂停（断点已保留）")
                    }
                    $0.bytesPerSec = 0
                    $0.etaSeconds = nil
                    $0.connections = 0
                }
                self.resetSpeedIfIdle()
                self.savePersistedTasks()
                self.pumpQueue()
            } catch {
                self.activeManualTasks[taskID] = nil
                let msg = DownloadRedactor.redact(error.localizedDescription)
                self.lastError = msg
                let errorCode: String? = {
                    if let engineErr = error as? DownloadEngineError {
                        switch engineErr {
                        case .insufficientDisk: return "insufficient_disk"
                        case .checksumMismatch: return "checksum_mismatch"
                        case .rateLimited: return "rate_limited"
                        case .magnetRequiresAria2: return "magnet_requires_aria2"
                        default: return nil
                        }
                    }
                    return nil
                }()
                self.updateTask(taskID) {
                    $0.status = .failed
                    $0.bytesPerSec = 0
                    $0.etaSeconds = nil
                    $0.connections = 0
                    $0.errorCode = errorCode ?? $0.errorCode
                    $0.errorMessage = msg
                    $0.statusText = L("下载失败")
                }
                self.appendDiagnosticLog("failed \(params.destURL.lastPathComponent): \(msg)")
                self.resetSpeedIfIdle()
                self.savePersistedTasks()
                self.pumpQueue()
            }
        }
    }

    // MARK: - Cross-Module External Task Tracking (Updater / Archive 7zz)

    func beginExternalTask(
        taskID: UUID,
        originKind: DownloadOriginKind,
        title: String,
        sourceLabel: String,
        url: URL,
        destinationPath: String,
        expectedSize: Int64,
        expectedSHA256: String?
    ) {
        let now = Date()
        let record = DownloadTaskRecord(
            taskID: taskID,
            aria2GID: nil,
            originKind: originKind,
            taskKind: .systemComponent,
            title: title,
            sourceLabel: sourceLabel,
            sanitizedURL: DownloadRedactor.sanitizeURLString(url.absoluteString),
            destinationPath: destinationPath,
            engineKind: engine.canUseAria2() ? .aria2 : .nativeURLSession,
            status: .active,
            statusText: L("正在下载…"),
            completedBytes: 0,
            totalBytes: max(0, expectedSize),
            bytesPerSec: 0,
            etaSeconds: nil,
            connections: 0,
            bitfield: nil,
            numPieces: 0,
            expectedSHA256: DownloadEngineService.normalizedSHA256(expectedSHA256),
            verifiedSHA256: nil,
            resumable: false,
            errorCode: nil,
            errorMessage: nil,
            createdAt: now,
            updatedAt: now,
            childFileCount: 1,
            completedFileCount: 0
        )
        if let idx = tasks.firstIndex(where: { $0.taskID == taskID }) {
            tasks[idx] = record
        } else {
            tasks.insert(record, at: 0)
        }
        appendDiagnosticLog("external task started [\(originKind.rawValue)] \(title)")
        syncSparklineTimer()
        savePersistedTasks()
    }

    func registerExternalTaskEngine(taskID: UUID, engineKind: DownloadEngineKind, aria2GID: String?) {
        updateTask(taskID) {
            $0.engineKind = engineKind
            $0.aria2GID = aria2GID
        }
    }

    func updateExternalTaskProgress(
        taskID: UUID,
        badge: SharedDownloadBadgeSnapshot,
        completed: Int64,
        total: Int64,
        bitfield: String?,
        numPieces: Int
    ) {
        updateTask(taskID) {
            $0.engineKind = badge.engineKind
            $0.completedBytes = completed
            if total > 0 { $0.totalBytes = max(total, completed) }
            $0.bytesPerSec = badge.bytesPerSec
            $0.connections = badge.connections
            $0.bitfield = bitfield
            $0.numPieces = numPieces
            if total > completed && badge.bytesPerSec > 1 {
                $0.etaSeconds = Int64((Double(total - completed) / badge.bytesPerSec).rounded(.up))
            } else {
                $0.etaSeconds = nil
            }
        }
    }

    func markExternalTaskVerifying(taskID: UUID) {
        updateTask(taskID) {
            $0.status = .verifying
            $0.statusText = L("正在校验 SHA-256…")
        }
    }

    func finishExternalTask(taskID: UUID, result: EngineDownloadResult) {
        updateTask(taskID) {
            $0.status = .completed
            $0.engineKind = result.engineKind
            $0.completedBytes = result.bytesWritten
            if $0.totalBytes == 0 || result.bytesWritten > $0.totalBytes {
                $0.totalBytes = result.bytesWritten
            }
            if let verified = result.verifiedSHA256 {
                $0.verifiedSHA256 = verified
            }
            $0.bytesPerSec = 0
            $0.etaSeconds = 0
            $0.connections = 0
            $0.completedFileCount = 1
            $0.statusText = L("已完成")
        }
        resetSpeedIfIdle()
        savePersistedTasks()
    }

    func failExternalTask(taskID: UUID, error: Error, cancelled: Bool) {
        let msg = DownloadRedactor.redact(error.localizedDescription)
        updateTask(taskID) {
            $0.status = cancelled ? .cancelled : .failed
            $0.bytesPerSec = 0
            $0.etaSeconds = nil
            $0.connections = 0
            if !cancelled {
                $0.errorMessage = msg
                $0.statusText = L("下载失败")
            } else {
                $0.statusText = L("已取消")
            }
        }
        if !cancelled {
            appendDiagnosticLog("external task failed: \(msg)")
        }
        resetSpeedIfIdle()
        savePersistedTasks()
    }

    // MARK: - Task Controls, SHA-256 On-Demand & Redownload

    func pauseTask(_ taskID: UUID) async {
        guard let task = tasks.first(where: { $0.taskID == taskID }) else { return }
        pendingQueue.removeAll { $0 == taskID }
        activeManualTasks[taskID]?.cancel()
        activeManualTasks[taskID] = nil
        if let gid = task.aria2GID, let ep = engine.sidecar.currentEndpoint {
            try? await engine.sidecar.pause(endpoint: ep, gid: gid)
            try? await engine.sidecar.saveSession(endpoint: ep)
        }
        updateTask(taskID) {
            $0.status = .paused
            $0.bytesPerSec = 0
            $0.etaSeconds = nil
            $0.connections = 0
            $0.statusText = L("已暂停（断点已保留）")
        }
        resetSpeedIfIdle()
        savePersistedTasks()
        pumpQueue()
    }

    func resumeTask(_ taskID: UUID) async {
        guard let task = tasks.first(where: { $0.taskID == taskID }) else { return }
        if task.sourceLabel == "Torrent" {
            guard let torrentData = rawTorrentDataByID[taskID] else {
                let msg = L("种子元数据已不在内存中，请重新拖入 .torrent 文件。")
                lastError = msg
                updateTask(taskID) {
                    $0.errorCode = "torrent_expired"
                    $0.errorMessage = msg
                    $0.statusText = L("需重新添加种子")
                }
                showToast(msg, symbol: "exclamationmark.triangle.fill", tint: .orange, isError: true)
                return
            }
            enqueueTask(
                taskID,
                params: ManualTaskLaunchParams(
                    url: nil,
                    torrentData: torrentData,
                    destURL: URL(fileURLWithPath: task.destinationPath),
                    maxConnections: nil,
                    headers: [:],
                    expectedSHA256: nil,
                    existingAria2GID: task.aria2GID,
                    prefersRemoteFilename: false
                )
            )
            return
        }

        let resolvedURL = rawManualURLs[taskID] ?? {
            guard !task.sanitizedURL.contains("[REDACTED]") else { return nil }
            return URL(string: task.sanitizedURL)
        }()
        guard let url = resolvedURL else {
            let msg = L("该任务链接包含已脱敏的签名参数，请重新添加下载。")
            lastError = msg
            updateTask(taskID) {
                $0.errorCode = "signed_url_expired"
                $0.errorMessage = msg
                $0.statusText = L("链接已脱敏")
            }
            showToast(msg, symbol: "exclamationmark.triangle.fill", tint: .orange, isError: true)
            return
        }
        rawManualURLs[taskID] = url
        enqueueTask(
            taskID,
            params: ManualTaskLaunchParams(
                url: url,
                torrentData: nil,
                destURL: URL(fileURLWithPath: task.destinationPath),
                maxConnections: engine.currentConfig().maxConnectionsPerServer,
                headers: rawHeadersByID[taskID] ?? [:],
                expectedSHA256: task.expectedSHA256,
                existingAria2GID: task.aria2GID,
                prefersRemoteFilename: task.prefersRemoteFilename
            )
        )
    }

    func redownloadTask(_ taskID: UUID) async {
        guard let task = tasks.first(where: { $0.taskID == taskID }) else { return }
        let savedURL = rawManualURLs[taskID] ?? {
            guard !task.sanitizedURL.contains("[REDACTED]") else { return nil }
            return URL(string: task.sanitizedURL)
        }()
        let savedTorrent = rawTorrentDataByID[taskID]
        let savedHeaders = rawHeadersByID[taskID] ?? [:]
        let destDir: URL = {
            if task.destinationPath.isEmpty {
                return engine.currentConfig().resolvedDirectoryURL
            }
            let url = URL(fileURLWithPath: task.destinationPath)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                return url
            }
            return url.deletingLastPathComponent()
        }()

        if let savedTorrent {
            await deleteTask(taskID, mode: .moveToTrash)
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("\(task.title).torrent")
            if (try? savedTorrent.write(to: tmp)) != nil {
                addTorrentFiles(urls: [tmp], destinationDirectory: destDir)
                try? FileManager.default.removeItem(at: tmp)
            }
            return
        }

        guard let url = savedURL else {
            NotificationCenter.default.post(
                name: DownloadWorkbenchWindowController.openNewDownloadNotification,
                object: [String]()
            )
            return
        }
        let expected = task.expectedSHA256
        let customName = (DownloadRedactor.isMagnetURI(url.absoluteString) || task.prefersRemoteFilename) ? nil : task.title
        await deleteTask(taskID, mode: .moveToTrash)
        addManualDownloads(
            urls: [url],
            destinationDirectory: destDir,
            customFilename: customName,
            expectedSHA256: expected,
            headers: savedHeaders
        )
    }

    @discardableResult
    func computeAndStoreSHA256(for taskID: UUID) async -> String? {
        guard let task = tasks.first(where: { $0.taskID == taskID }),
              !task.destinationPath.isEmpty else {
            return nil
        }
        let url = URL(fileURLWithPath: task.destinationPath)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        do {
            let digest = try await DownloadEngineService.computeSHA256(of: url)
            updateTask(taskID) {
                $0.verifiedSHA256 = digest
            }
            savePersistedTasks()
            showToast(L("SHA-256 计算完成"), symbol: "checkmark.shield.fill", tint: .green)
            return digest
        } catch {
            showToast(L("SHA-256 计算失败：%@", error.localizedDescription), symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return nil
        }
    }

    func deleteTask(_ taskID: UUID, mode: DownloadDeletionMode) async {
        guard let task = tasks.first(where: { $0.taskID == taskID }) else { return }
        pendingQueue.removeAll { $0 == taskID }
        launchParamsByID.removeValue(forKey: taskID)
        if let active = activeManualTasks[taskID] {
            updateTask(taskID) { $0.status = .cancelled }
            active.cancel()
            activeManualTasks[taskID] = nil
        }
        if let gid = task.aria2GID, let ep = engine.sidecar.currentEndpoint {
            try? await engine.sidecar.forceRemove(endpoint: ep, gid: gid)
            try? await engine.sidecar.removeDownloadResult(endpoint: ep, gid: gid)
        }
        if mode == .moveToTrash && !task.destinationPath.isEmpty {
            try? DownloadEngineService.deleteTaskFiles(at: task.destinationPath, mode: .moveToTrash)
        }
        rawManualURLs.removeValue(forKey: taskID)
        rawTorrentDataByID.removeValue(forKey: taskID)
        rawHeadersByID.removeValue(forKey: taskID)
        tasks.removeAll { $0.taskID == taskID }
        resetSpeedIfIdle()
        savePersistedTasks()
        pumpQueue()
    }

    func pauseAll() async {
        let ids = tasks.filter { $0.status.isActive }.map(\.taskID)
        for id in ids {
            await pauseTask(id)
        }
        globalSpeedBytesPerSec = 0
        activeConnections = 0
        recordSpeedSample()
        syncSparklineTimer()
    }

    func recordSpeedSample() {
        let mbps = max(0, effectiveSpeedBytesPerSec / 1_048_576.0)
        speedHistory.append(mbps)
        if speedHistory.count > 20 {
            speedHistory.removeFirst(speedHistory.count - 20)
        }
    }

    private func resetSpeedIfIdle() {
        guard activeCount == 0 else { return }
        globalSpeedBytesPerSec = 0
        activeConnections = 0
        recordSpeedSample()
        syncSparklineTimer()
    }

    private func syncSparklineTimer() {
        let shouldRun = isWindowVisible && (activeCount > 0 || speedHistory.contains { $0 > 0 })
        if !shouldRun {
            sparklineTask?.cancel()
            sparklineTask = nil
            return
        }
        guard sparklineTask == nil else { return }
        sparklineTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { break }
                if self.activeCount == 0 {
                    self.globalSpeedBytesPerSec = 0
                    self.activeConnections = 0
                }
                self.recordSpeedSample()
                if !self.isWindowVisible || (self.activeCount == 0 && self.speedHistory.allSatisfy { $0 == 0 }) {
                    break
                }
            }
            self?.sparklineTask = nil
        }
    }

    func resumeAll() async {
        let ids = tasks.filter { $0.status == .paused }.map(\.taskID)
        for id in ids {
            await resumeTask(id)
        }
    }

    func clearCompleted() {
        tasks.removeAll { $0.status.isTerminal }
        resetSpeedIfIdle()
        savePersistedTasks()
    }

    func shutdownSync() {
        sparklineTask?.cancel()
        sparklineTask = nil
        pendingQueue.removeAll()
        for task in activeManualTasks.values {
            task.cancel()
        }
        activeManualTasks.removeAll()
        savePersistedTasks()
        engine.shutdownSync()
    }

    private func updateTask(_ taskID: UUID, _ mutate: (inout DownloadTaskRecord) -> Void) {
        guard let idx = tasks.firstIndex(where: { $0.taskID == taskID }) else { return }
        mutate(&tasks[idx])
        tasks[idx].updatedAt = Date()
    }

    private static func uniqueDestinationURL(in dir: URL, preferredName: String, allowExisting: Bool) -> URL {
        let candidate = dir.appendingPathComponent(preferredName, isDirectory: false)
        if allowExisting { return candidate }
        let fm = FileManager.default
        guard fm.fileExists(atPath: candidate.path) || fm.fileExists(atPath: "\(candidate.path).aria2") else {
            return candidate
        }
        let ns = preferredName as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? preferredName : ns.deletingPathExtension
        for idx in 1...999 {
            let nextName = ext.isEmpty ? "\(stem) (\(idx))" : "\(stem) (\(idx)).\(ext)"
            let url = dir.appendingPathComponent(nextName, isDirectory: false)
            if !fm.fileExists(atPath: url.path) && !fm.fileExists(atPath: "\(url.path).aria2") {
                return url
            }
        }
        return candidate
    }

    private static func inferTaskKind(for filename: String) -> DownloadTaskKind {
        let lower = filename.lowercased()
        if lower.hasSuffix(".dmg") || lower.hasSuffix(".pkg") { return .systemComponent }
        return .genericFile
    }
}
