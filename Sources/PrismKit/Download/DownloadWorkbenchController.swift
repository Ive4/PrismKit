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

@MainActor
final class DownloadWorkbenchController: ObservableObject {
    private(set) static var isInstantiated = false
    static let shared: DownloadWorkbenchController = {
        isInstantiated = true
        return DownloadWorkbenchController()
    }()

    @Published var engineState: DownloadEngineState = .idleStandby(version: nil)
    @Published var tasks: [DownloadTaskRecord] = []
    @Published var globalSpeedBytesPerSec: Int64 = 0
    @Published var activeConnections: Int = 0
    @Published var lastError: String?
    @Published var toast: DownloadToastItem?
    @Published private(set) var diagnosticLogs: [String] = []

    let engine: DownloadEngineService
    private let persistenceURL: URL
    private var activeManualTasks: [UUID: Task<Void, Never>] = [:]
    private var rawManualURLs: [UUID: URL] = [:]
    private var toastClearTask: Task<Void, Never>?
    private var lastProgressPushAt: TimeInterval = 0

    private static let maxDiagnosticLogs = 200
    private static let logTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var onAttachAria2ToCore: (@Sendable (Aria2RPCEndpoint) async -> Void)?
    var onDetachAria2FromCore: (@Sendable () async -> Void)?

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

    init(
        engine: DownloadEngineService = .shared,
        persistenceURL: URL? = nil
    ) {
        self.engine = engine
        if let persistenceURL {
            self.persistenceURL = persistenceURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.persistenceURL = appSupport.appendingPathComponent("PrismKit/data/downloads-tasks.json", isDirectory: false)
        }
        loadPersistedTasks()
        wireEngineCallbacks()
        engineState = engine.currentEngineState()
    }

    private func wireEngineCallbacks() {
        engine.sidecar.onEndpointStarted = { [weak self] ep in
            Task { @MainActor in
                self?.engineState = .aria2Running(version: ep.version)
                self?.appendDiagnosticLog("aria2c ready v\(ep.version) pid=\(ep.pid) port=\(ep.port)")
            }
            Task {
                await self?.onAttachAria2ToCore?(ep)
            }
        }
        engine.sidecar.onBeforeShutdown = { [weak self] in
            let sem = DispatchSemaphore(value: 0)
            Task {
                await self?.onDetachAria2FromCore?()
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 1.5)
        }
        engine.sidecar.onEndpointStopped = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.engineState = self.engine.currentEngineState()
                self.globalSpeedBytesPerSec = 0
                self.activeConnections = 0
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
                self.globalSpeedBytesPerSec = stat.downloadSpeedBytes
                self.activeConnections = active.reduce(0) { $0 + $1.connections }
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
                    }
                }
            }
        }
    }

    // MARK: - Persistence (D1: Keep Paused on Restart, Zero Secrets / Signed URLs)

    static func reconcileOnLoad(_ records: [DownloadTaskRecord], policy: DownloadRestartPolicy) -> [DownloadTaskRecord] {
        records.map { original in
            var copy = original
            copy.sanitizedURL = DownloadRedactor.sanitizeURLString(copy.sanitizedURL)
            if copy.status.isActive {
                copy.status = policy == .keepPaused ? .paused : .queued
                copy.bytesPerSec = 0
                copy.etaSeconds = nil
                copy.connections = 0
                copy.statusText = policy == .keepPaused ? L("已暂停（断点已保留）") : L("排队中")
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
            copy.sanitizedURL = DownloadRedactor.sanitizeURLString(copy.sanitizedURL)
            if let err = copy.errorMessage {
                copy.errorMessage = DownloadRedactor.redact(err)
            }
            return copy
        }
        guard let data = try? JSONEncoder().encode(sanitised) else { return }
        try? Aria2SidecarManager.writeOwnerOnlyFile(at: persistenceURL, contents: data)
    }

    // MARK: - D2: On-Demand Clipboard URL Prefill

    static func extractClipboardHTTPURL(from text: String?, mode: DownloadClipboardMode) -> String? {
        guard mode == .onNewDownloadSheet || mode == .onAppActivate else { return nil }
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
        return raw
    }

    func prefillURLFromClipboardIfAllowed() -> String? {
        let mode = engine.currentConfig().clipboardDetectionMode
        guard mode == .onNewDownloadSheet else { return nil }
        return Self.extractClipboardHTTPURL(from: NSPasteboard.general.string(forType: .string), mode: mode)
    }

    // MARK: - Config Sync & Engine Actions

    func applyConfig(_ config: DownloadConfig) {
        engineState = engine.currentEngineState(config: config)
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
        if !task.destinationPath.isEmpty {
            lines.append("Path: \(task.destinationPath)")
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
        engine.setWindowVisible(visible)
    }

    func toggleSpeedLimit() {
        var cfg = ConfigStore.shared.config
        cfg.downloads.speedLimitEnabled.toggle()
        ConfigStore.shared.config = cfg
        applyConfig(cfg.downloads)
    }

    // MARK: - Manual HTTP(S) Single & Batch Downloads

    static func parseValidHTTPURLs(from rawText: String) -> [URL] {
        rawText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .compactMap { line -> URL? in
                guard let url = URL(string: line),
                      let scheme = url.scheme?.lowercased(),
                      scheme == "http" || scheme == "https",
                      url.host != nil else {
                    return nil
                }
                return url
            }
    }

    @discardableResult
    func addManualDownloads(
        urls: [URL],
        destinationDirectory: URL? = nil,
        customFilename: String? = nil,
        maxConnectionsOverride: Int? = nil
    ) -> [DownloadTaskRecord] {
        let cfg = engine.currentConfig()
        let dir = destinationDirectory ?? cfg.resolvedDirectoryURL
        var created: [DownloadTaskRecord] = []

        for url in urls {
            let taskID = UUID()
            let fileName: String
            if urls.count == 1, let custom = customFilename?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                fileName = custom.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "..", with: "")
            } else {
                let leaf = url.lastPathComponent
                fileName = leaf.isEmpty || leaf == "/" ? "download-\(taskID.uuidString.prefix(8))" : leaf
            }
            let destURL = Self.uniqueDestinationURL(in: dir, preferredName: fileName, allowExisting: customFilename != nil)
            let finalName = destURL.lastPathComponent
            let now = Date()
            let record = DownloadTaskRecord(
                taskID: taskID,
                aria2GID: nil,
                originKind: .userManual,
                taskKind: Self.inferTaskKind(for: finalName),
                title: finalName,
                sourceLabel: L("直链"),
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
            rawManualURLs[taskID] = url
            tasks.insert(record, at: 0)
            created.append(record)
            appendDiagnosticLog("queued \(finalName) from \(DownloadRedactor.sanitizeURLString(url.absoluteString))")
            startManualTask(taskID: taskID, url: url, destURL: destURL, maxConnections: maxConnectionsOverride ?? cfg.maxConnectionsPerServer)
        }
        savePersistedTasks()
        return created
    }

    private func startManualTask(taskID: UUID, url: URL, destURL: URL, maxConnections: Int) {
        let isSigned = DownloadRedactor.hasSignedQuery(url)
        let req = EngineDownloadRequest(
            taskID: taskID,
            uris: [url],
            destinationURL: destURL,
            originKind: .userManual,
            expectedSize: 0,
            expectedSHA256: nil,
            maxConnections: maxConnections,
            minSplitSize: "10M",
            allowResume: true,
            allowSessionSave: !isSigned
        )
        activeManualTasks[taskID]?.cancel()
        activeManualTasks[taskID] = Task { @MainActor [weak self] in
            guard let self else { return }
            self.updateTask(taskID) {
                $0.status = .active
                $0.statusText = L("正在下载…")
            }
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
                self.updateTask(taskID) {
                    $0.status = .completed
                    $0.engineKind = result.engineKind
                    $0.completedBytes = result.bytesWritten
                    if $0.totalBytes == 0 || result.bytesWritten > $0.totalBytes {
                        $0.totalBytes = result.bytesWritten
                    }
                    $0.bytesPerSec = 0
                    $0.etaSeconds = 0
                    $0.connections = 0
                    $0.completedFileCount = 1
                    $0.statusText = L("已完成")
                }
                self.appendDiagnosticLog("completed \(destURL.lastPathComponent) (\(result.bytesWritten) B) via \(result.engineKind.rawValue)")
                self.savePersistedTasks()
                DownloadCompletionNotifier.notifyCompletion(
                    title: L("下载完成"),
                    body: destURL.lastPathComponent,
                    taskID: taskID,
                    config: self.engine.currentConfig()
                )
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
                self.savePersistedTasks()
            } catch {
                self.activeManualTasks[taskID] = nil
                let msg = DownloadRedactor.redact(error.localizedDescription)
                self.lastError = msg
                let isDiskFull: Bool = {
                    if case DownloadEngineError.insufficientDisk = error { return true }
                    return false
                }()
                self.updateTask(taskID) {
                    $0.status = .failed
                    $0.bytesPerSec = 0
                    $0.etaSeconds = nil
                    $0.connections = 0
                    $0.errorCode = isDiskFull ? "insufficient_disk" : $0.errorCode
                    $0.errorMessage = msg
                    $0.statusText = L("下载失败")
                }
                self.appendDiagnosticLog("failed \(destURL.lastPathComponent): \(msg)")
                self.savePersistedTasks()
            }
        }
    }

    // MARK: - Task Controls

    func pauseTask(_ taskID: UUID) async {
        guard tasks.contains(where: { $0.taskID == taskID }) else { return }
        activeManualTasks[taskID]?.cancel()
        activeManualTasks[taskID] = nil
        updateTask(taskID) {
            $0.status = .paused
            $0.bytesPerSec = 0
            $0.etaSeconds = nil
            $0.connections = 0
            $0.statusText = L("已暂停（断点已保留）")
        }
        savePersistedTasks()
    }

    func resumeTask(_ taskID: UUID) async {
        guard let task = tasks.first(where: { $0.taskID == taskID }) else { return }
        guard let url = rawManualURLs[taskID] ?? URL(string: task.sanitizedURL) else {
            lastError = L("该任务链接包含已脱敏的签名参数，请重新添加下载。")
            return
        }
        startManualTask(
            taskID: taskID,
            url: url,
            destURL: URL(fileURLWithPath: task.destinationPath),
            maxConnections: engine.currentConfig().maxConnectionsPerServer
        )
    }

    func deleteTask(_ taskID: UUID, mode: DownloadDeletionMode) async {
        guard let task = tasks.first(where: { $0.taskID == taskID }) else { return }
        if let active = activeManualTasks[taskID] {
            updateTask(taskID) { $0.status = .cancelled }
            active.cancel()
            activeManualTasks[taskID] = nil
        }
        if let gid = task.aria2GID, let ep = engine.sidecar.currentEndpoint {
            try? await engine.sidecar.forceRemove(endpoint: ep, gid: gid)
            try? await engine.sidecar.removeDownloadResult(endpoint: ep, gid: gid)
        }
        if mode == .moveToTrash {
            try? DownloadEngineService.deleteTaskFiles(at: task.destinationPath, mode: .moveToTrash)
        }
        rawManualURLs.removeValue(forKey: taskID)
        tasks.removeAll { $0.taskID == taskID }
        savePersistedTasks()
    }

    func pauseAll() async {
        for task in tasks where task.status.isActive {
            await pauseTask(task.taskID)
        }
    }

    func resumeAll() async {
        for task in tasks where task.status == .paused {
            await resumeTask(task.taskID)
        }
    }

    func clearCompleted() {
        tasks.removeAll { $0.status.isTerminal }
        savePersistedTasks()
    }

    func shutdownSync() {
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
