// SPDX-License-Identifier: MIT

import Darwin
import Foundation

/// 按应用或独立进程聚合后的瞬时网络流量速率。
struct AppNetworkTrafficUsage: Equatable, Identifiable {
    let id: String
    let name: String
    let bundleIdentifier: String?
    let bundlePath: String?
    let executablePath: String?
    let primaryPID: pid_t
    let pids: [pid_t]
    let processCount: Int
    let downloadBytesPerSecond: Double
    let uploadBytesPerSecond: Double

    var totalBytesPerSecond: Double { downloadBytesPerSecond + uploadBytesPerSecond }
}

/// 将单进程瞬时流量样本按最外层 `.app` 包聚合、过滤底噪并按总速率降序裁剪。
enum AppNetworkTrafficAggregator {
    static let defaultLimit = 8
    static let minimumVisibleBytesPerSecond: Double = 1.0

    struct RawProcessTrafficSample: Equatable {
        let pid: pid_t
        let fallbackName: String
        let executablePath: String?
        let downloadBytesPerSecond: Double
        let uploadBytesPerSecond: Double
    }

    static func executablePath(forPID pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let len = pathBuffer.withUnsafeMutableBytes { buf in
            proc_pidpath(pid, buf.baseAddress, UInt32(buf.count))
        }
        guard len > 0 else { return nil }
        let path = String(cString: pathBuffer)
        return path.isEmpty ? nil : path
    }

    static func aggregate(
        samples: [RawProcessTrafficSample],
        runningApps: [pid_t: RunningAppMeta],
        limit: Int = defaultLimit
    ) -> [AppNetworkTrafficUsage] {
        guard !samples.isEmpty, limit > 0 else { return [] }

        var bundlePathToApp: [String: RunningAppMeta] = [:]
        bundlePathToApp.reserveCapacity(runningApps.count)
        for app in runningApps.values {
            if let path = app.bundlePath {
                if let existing = bundlePathToApp[path] {
                    if !existing.isRegularOrAccessory && app.isRegularOrAccessory {
                        bundlePathToApp[path] = app
                    }
                } else {
                    bundlePathToApp[path] = app
                }
            }
        }

        struct Bucket {
            let id: String
            var name: String
            var bundleIdentifier: String?
            var bundlePath: String?
            var executablePath: String?
            var primaryPID: pid_t
            var primaryFromRunningApp: Bool
            var pids: [pid_t]
            var seenPIDs: Set<pid_t>
            var downloadBytesPerSecond: Double
            var uploadBytesPerSecond: Double
        }

        var buckets: [String: Bucket] = [:]
        buckets.reserveCapacity(samples.count)

        for sample in samples {
            guard sample.downloadBytesPerSecond.isFinite,
                  sample.uploadBytesPerSecond.isFinite,
                  sample.downloadBytesPerSecond >= 0,
                  sample.uploadBytesPerSecond >= 0 else {
                continue
            }

            let directApp = runningApps[sample.pid]
            let outermostAppPath = sample.executablePath.flatMap(ProcessAggregator.outermostAppBundlePath(forExecutablePath:))
            let matchedApp = directApp ?? outermostAppPath.flatMap { bundlePathToApp[$0] }

            let key: String
            let displayName: String
            let bundlePath = matchedApp?.bundlePath ?? outermostAppPath
            let bundleID = matchedApp?.bundleIdentifier
            let trimmedFallback = sample.fallbackName.trimmingCharacters(in: .whitespacesAndNewlines)

            if let bundlePath {
                key = "app:\(bundlePath)"
                if let appName = matchedApp?.localizedName, !appName.isEmpty {
                    displayName = appName
                } else {
                    let rawName = URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
                    if !rawName.isEmpty {
                        displayName = rawName
                    } else if !trimmedFallback.isEmpty {
                        displayName = trimmedFallback
                    } else {
                        displayName = "PID \(sample.pid)"
                    }
                }
            } else if let bundleID, !bundleID.isEmpty {
                key = "bid:\(bundleID)"
                if let appName = matchedApp?.localizedName, !appName.isEmpty {
                    displayName = appName
                } else {
                    displayName = bundleID
                }
            } else if let exe = sample.executablePath, !exe.isEmpty {
                let exeName = URL(fileURLWithPath: exe).lastPathComponent
                let resolvedName = exeName.isEmpty ? (trimmedFallback.isEmpty ? "PID \(sample.pid)" : trimmedFallback) : exeName
                key = "exe:\(resolvedName)"
                displayName = resolvedName
            } else if !trimmedFallback.isEmpty {
                key = "proc:\(trimmedFallback)"
                displayName = trimmedFallback
            } else {
                key = "pid:\(sample.pid)"
                displayName = "PID \(sample.pid)"
            }

            let isDirectMatch = directApp != nil
            if var existing = buckets[key] {
                existing.downloadBytesPerSecond += sample.downloadBytesPerSecond
                existing.uploadBytesPerSecond += sample.uploadBytesPerSecond
                if existing.seenPIDs.insert(sample.pid).inserted {
                    existing.pids.append(sample.pid)
                }
                if isDirectMatch && !existing.primaryFromRunningApp {
                    existing.primaryPID = sample.pid
                    existing.primaryFromRunningApp = true
                }
                if existing.executablePath == nil, let exe = sample.executablePath, !exe.isEmpty {
                    existing.executablePath = exe
                }
                if existing.bundleIdentifier == nil, let bundleID, !bundleID.isEmpty {
                    existing.bundleIdentifier = bundleID
                }
                buckets[key] = existing
            } else {
                buckets[key] = Bucket(
                    id: key,
                    name: displayName,
                    bundleIdentifier: bundleID,
                    bundlePath: bundlePath,
                    executablePath: sample.executablePath,
                    primaryPID: sample.pid,
                    primaryFromRunningApp: isDirectMatch,
                    pids: [sample.pid],
                    seenPIDs: [sample.pid],
                    downloadBytesPerSecond: sample.downloadBytesPerSecond,
                    uploadBytesPerSecond: sample.uploadBytesPerSecond
                )
            }
        }

        return Array(
            buckets.values
                .lazy
                .filter { ($0.downloadBytesPerSecond + $0.uploadBytesPerSecond) >= minimumVisibleBytesPerSecond }
                .map { bucket in
                    AppNetworkTrafficUsage(
                        id: bucket.id,
                        name: bucket.name,
                        bundleIdentifier: bucket.bundleIdentifier,
                        bundlePath: bucket.bundlePath,
                        executablePath: bucket.executablePath,
                        primaryPID: bucket.primaryPID,
                        pids: bucket.pids,
                        processCount: bucket.pids.count,
                        downloadBytesPerSecond: bucket.downloadBytesPerSecond,
                        uploadBytesPerSecond: bucket.uploadBytesPerSecond
                    )
                }
                .sorted { lhs, rhs in
                    if lhs.totalBytesPerSecond != rhs.totalBytesPerSecond {
                        return lhs.totalBytesPerSecond > rhs.totalBytesPerSecond
                    }
                    if lhs.downloadBytesPerSecond != rhs.downloadBytesPerSecond {
                        return lhs.downloadBytesPerSecond > rhs.downloadBytesPerSecond
                    }
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
                .prefix(limit)
        )
    }
}

/// 解析 `/usr/bin/nettop -P -d -L ... -J bytes_in,bytes_out -x -n` 的流式 CSV 输出。
/// 第 1 帧为进程自启动以来的累计基准，跳过不发射；第 2 帧起均为增量字节数并按帧间耗时折算为速率。
struct AppNetworkTrafficStreamParser {
    struct NettopRow: Equatable {
        let pid: pid_t
        let fallbackName: String
        let bytesIn: UInt64
        let bytesOut: UInt64
    }

    struct CompletedSample: Equatable {
        let rows: [NettopRow]
        let elapsed: TimeInterval
    }

    let nominalInterval: TimeInterval

    private var lineBuffer = ""
    private var sampleIndex = 0
    private var emittedSampleIndex = 0
    private var previousHeaderUptime: TimeInterval?
    private var currentHeaderUptime: TimeInterval?
    private var currentRows: [NettopRow] = []

    init(nominalInterval: TimeInterval = 1.0) {
        self.nominalInterval = max(0.25, nominalInterval)
    }

    var hasPendingUnflushedSample: Bool {
        sampleIndex >= 2 && emittedSampleIndex < sampleIndex && currentHeaderUptime != nil
    }

    static func isHeaderLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix(",") && trimmed.contains("bytes_in")
    }

    static func parseNettopLine(_ line: String) -> NettopRow? {
        var trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isHeaderLine(trimmed) else { return nil }

        if trimmed.hasSuffix(",") {
            trimmed.removeLast()
        }

        guard let outComma = trimmed.lastIndex(of: ",") else { return nil }
        let bytesOutStr = trimmed[trimmed.index(after: outComma)...].trimmingCharacters(in: .whitespaces)
        guard let bytesOut = UInt64(bytesOutStr) else { return nil }

        let beforeOut = trimmed[..<outComma]
        guard let inComma = beforeOut.lastIndex(of: ",") else { return nil }
        let bytesInStr = beforeOut[beforeOut.index(after: inComma)...].trimmingCharacters(in: .whitespaces)
        guard let bytesIn = UInt64(bytesInStr) else { return nil }

        guard bytesIn > 0 || bytesOut > 0 else { return nil }

        let procField = beforeOut[..<inComma]
        guard let dotIndex = procField.lastIndex(of: ".") else { return nil }
        let pidStr = procField[procField.index(after: dotIndex)...].trimmingCharacters(in: .whitespaces)
        guard let pid = pid_t(pidStr), pid > 0 else { return nil }

        let fallbackName = String(procField[..<dotIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
        return NettopRow(pid: pid, fallbackName: fallbackName, bytesIn: bytesIn, bytesOut: bytesOut)
    }

    mutating func append(chunk: String, at uptime: TimeInterval) -> [CompletedSample] {
        guard !chunk.isEmpty else { return [] }
        lineBuffer.append(chunk)

        var completed: [CompletedSample] = []
        while let newlineIndex = lineBuffer.firstIndex(where: { $0 == "\n" || $0 == "\r\n" }) {
            let rawLine = String(lineBuffer[..<newlineIndex])
            lineBuffer.removeSubrange(...newlineIndex)

            if Self.isHeaderLine(rawLine) {
                if let flushed = flushCurrentSample() {
                    completed.append(flushed)
                }
                previousHeaderUptime = currentHeaderUptime
                currentHeaderUptime = uptime
                sampleIndex += 1
                currentRows.removeAll(keepingCapacity: true)
            } else if sampleIndex >= 2, let row = Self.parseNettopLine(rawLine) {
                currentRows.append(row)
            }
        }
        return completed
    }

    mutating func flushCurrentSample() -> CompletedSample? {
        guard hasPendingUnflushedSample else { return nil }
        let elapsed: TimeInterval
        if let prev = previousHeaderUptime,
           let cur = currentHeaderUptime,
           (cur - prev).isFinite,
           (cur - prev) >= 0.25 {
            elapsed = cur - prev
        } else {
            elapsed = nominalInterval
        }
        emittedSampleIndex = sampleIndex
        let rows = currentRows
        currentRows.removeAll(keepingCapacity: true)
        return CompletedSample(rows: rows, elapsed: elapsed)
    }

    mutating func reset() {
        lineBuffer.removeAll(keepingCapacity: false)
        sampleIndex = 0
        emittedSampleIndex = 0
        previousHeaderUptime = nil
        currentHeaderUptime = nil
        currentRows.removeAll(keepingCapacity: false)
    }
}

/// 按全局刷新周期聚合多帧 1s 流量增量，避免在 5s / 10s 周期设置下 UI 高频重绘。
struct AppNetworkTrafficWindowAccumulator {
    struct AccumulatedRow: Equatable {
        let pid: pid_t
        let fallbackName: String
        let bytesIn: UInt64
        let bytesOut: UInt64
    }

    struct Window: Equatable {
        let rows: [AccumulatedRow]
        let elapsed: TimeInterval
    }

    private var rowsByPID: [pid_t: (fallbackName: String, bytesIn: UInt64, bytesOut: UInt64)] = [:]
    private var totalElapsed: TimeInterval = 0
    private var sampleCount = 0

    var hasSamples: Bool {
        sampleCount > 0 && totalElapsed > 0
    }

    mutating func add(_ sample: AppNetworkTrafficStreamParser.CompletedSample) {
        guard sample.elapsed.isFinite, sample.elapsed > 0 else { return }
        totalElapsed += sample.elapsed
        sampleCount += 1
        for row in sample.rows {
            if var existing = rowsByPID[row.pid] {
                if existing.fallbackName.isEmpty && !row.fallbackName.isEmpty {
                    existing.fallbackName = row.fallbackName
                }
                existing.bytesIn &+= row.bytesIn
                existing.bytesOut &+= row.bytesOut
                rowsByPID[row.pid] = existing
            } else {
                rowsByPID[row.pid] = (row.fallbackName, row.bytesIn, row.bytesOut)
            }
        }
    }

    mutating func consume() -> Window? {
        guard hasSamples else { return nil }
        let rows = rowsByPID.map { pid, entry in
            AccumulatedRow(
                pid: pid,
                fallbackName: entry.fallbackName,
                bytesIn: entry.bytesIn,
                bytesOut: entry.bytesOut
            )
        }
        let elapsed = totalElapsed
        rowsByPID.removeAll(keepingCapacity: true)
        totalElapsed = 0
        sampleCount = 0
        return Window(rows: rows, elapsed: elapsed)
    }

    mutating func reset() {
        rowsByPID.removeAll(keepingCapacity: false)
        totalElapsed = 0
        sampleCount = 0
    }
}

/// 仅在用户查看「网络」分页或「总览 › 资源占用排行 › 流量」期间按需启动 `/usr/bin/nettop`（PTY 实时行缓冲流）；
/// 切到其他视角、锁屏/睡眠或收起浮窗时立即终止子进程并释放全部句柄。
final class AppNetworkTrafficStream {
    private static let nettopPath = "/usr/bin/nettop"
    private static let maxSampleCountPerSession = 300
    private static let maxAutomaticRestarts = 12
    private static let flushDelay: DispatchTimeInterval = .milliseconds(45)

    private let queue: DispatchQueue
    private let intervalSeconds: Int
    private let pidTracker: Locked<pid_t>
    private let onSample: (AppNetworkTrafficStreamParser.CompletedSample) -> Void
    private let onFailure: () -> Void

    private var parser: AppNetworkTrafficStreamParser
    private var process: Process?
    private var readSource: DispatchSourceRead?
    private var masterFD: Int32 = -1
    private var flushWorkItem: DispatchWorkItem?
    private var pendingBytes = Data()
    private var stopped = false
    private var restartCount = 0

    init(
        queue: DispatchQueue,
        intervalSeconds: Int = 1,
        pidTracker: Locked<pid_t>,
        onSample: @escaping (AppNetworkTrafficStreamParser.CompletedSample) -> Void,
        onFailure: @escaping () -> Void
    ) {
        self.queue = queue
        self.intervalSeconds = max(1, intervalSeconds)
        self.pidTracker = pidTracker
        self.onSample = onSample
        self.onFailure = onFailure
        self.parser = AppNetworkTrafficStreamParser(nominalInterval: TimeInterval(max(1, intervalSeconds)))
    }

    deinit {
        flushWorkItem?.cancel()
        readSource?.cancel()
        Self.terminateTrackedProcess(pidTracker)
    }

    static func terminateTrackedProcess(_ tracker: Locked<pid_t>) {
        let pid = tracker.update { current -> pid_t in
            let existing = current
            current = 0
            return existing
        }
        if pid > 0 {
            _ = Darwin.kill(pid, SIGTERM)
        }
    }

    func start() {
        stopped = false
        restartCount = 0
        launchSession()
    }

    func stop() {
        stopped = true
        flushWorkItem?.cancel()
        flushWorkItem = nil

        let activeProc = process
        process = nil

        // 先终止 nettop 再关闭 PTY 主端，避免 nettop 在退出前读取 stdin EOF 导致短暂自旋。
        if let activeProc {
            let pid = activeProc.processIdentifier
            pidTracker.update { current in
                if current == pid {
                    current = 0
                }
            }
            if activeProc.isRunning {
                activeProc.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                    if activeProc.isRunning {
                        _ = Darwin.kill(pid, SIGKILL)
                    }
                }
            }
        }

        readSource?.cancel()
        readSource = nil
        pendingBytes.removeAll(keepingCapacity: false)
        parser.reset()
    }

    private func launchSession() {
        guard !stopped else { return }
        guard FileManager.default.isExecutableFile(atPath: Self.nettopPath) else {
            onFailure()
            return
        }

        var master: Int32 = -1
        var slave: Int32 = -1
        guard openpty(&master, &slave, nil, nil, nil) == 0 else {
            onFailure()
            return
        }

        let flags = fcntl(master, F_GETFL)
        if flags >= 0 {
            _ = fcntl(master, F_SETFL, flags | O_NONBLOCK)
        }
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)

        var term = termios()
        if tcgetattr(slave, &term) == 0 {
            term.c_oflag &= ~tcflag_t(ONLCR)
            term.c_lflag &= ~tcflag_t(ECHO)
            _ = tcsetattr(slave, TCSANOW, &term)
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: Self.nettopPath)
        proc.arguments = [
            "-P", "-d",
            "-L", "\(Self.maxSampleCountPerSession)",
            "-s", "\(intervalSeconds)",
            "-t", "external", "-t", "undefined",
            "-J", "bytes_in,bytes_out",
            "-x", "-n",
        ]
        // nettop 在打开 PTY 作为 stdin 时保持休眠（~0% CPU）；若传 /dev/null 会在 stdin EOF 上忙等。
        let slaveHandle = FileHandle(fileDescriptor: slave, closeOnDealloc: false)
        proc.standardInput = slaveHandle
        proc.standardOutput = slaveHandle
        proc.standardError = FileHandle.nullDevice

        proc.terminationHandler = { [weak self] finishedProc in
            guard let self else { return }
            self.queue.async { [weak self] in
                self?.handleTermination(of: finishedProc)
            }
        }

        do {
            try proc.run()
        } catch {
            _ = Darwin.close(slave)
            _ = Darwin.close(master)
            onFailure()
            return
        }

        _ = Darwin.close(slave)
        process = proc
        pidTracker.set(proc.processIdentifier)
        masterFD = master

        let source = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        source.setEventHandler { [weak self] in
            self?.drainPTY()
        }
        source.setCancelHandler { [weak self] in
            _ = Darwin.close(master)
            if let self, self.masterFD == master {
                self.masterFD = -1
            }
        }
        readSource = source
        source.resume()
    }

    private func drainPTY() {
        guard !stopped, masterFD >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var receivedNewData = false

        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(masterFD, raw.baseAddress, raw.count)
            }
            if count > 0 {
                pendingBytes.append(buffer, count: count)
                receivedNewData = true
            } else if count == 0 {
                flushCompleteLines(at: ProcessInfo.processInfo.systemUptime)
                readSource?.cancel()
                readSource = nil
                return
            } else {
                let err = errno
                if err == EINTR {
                    continue
                }
                if err == EAGAIN || err == EWOULDBLOCK {
                    break
                }
                flushCompleteLines(at: ProcessInfo.processInfo.systemUptime)
                readSource?.cancel()
                readSource = nil
                return
            }
        }

        if receivedNewData {
            flushCompleteLines(at: ProcessInfo.processInfo.systemUptime)
        }
    }

    private func flushCompleteLines(at uptime: TimeInterval) {
        guard let lastNewline = pendingBytes.lastIndex(of: 0x0A) else { return }
        let lineEnd = pendingBytes.index(after: lastNewline)
        let lineData = pendingBytes.subdata(in: pendingBytes.startIndex..<lineEnd)
        pendingBytes.removeSubrange(pendingBytes.startIndex..<lineEnd)

        let chunk = String(decoding: lineData, as: UTF8.self)
        let completed = parser.append(chunk: chunk, at: uptime)
        for sample in completed {
            onSample(sample)
        }

        if parser.hasPendingUnflushedSample {
            scheduleTailFlush()
        } else {
            flushWorkItem?.cancel()
            flushWorkItem = nil
        }
    }

    private func scheduleTailFlush() {
        flushWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.stopped else { return }
            self.flushWorkItem = nil
            if let sample = self.parser.flushCurrentSample() {
                self.onSample(sample)
            }
        }
        flushWorkItem = work
        queue.asyncAfter(deadline: .now() + Self.flushDelay, execute: work)
    }

    private func handleTermination(of finishedProc: Process) {
        let finishedPID = finishedProc.processIdentifier
        pidTracker.update { current in
            if current == finishedPID {
                current = 0
            }
        }

        guard !stopped, process === finishedProc else { return }

        flushWorkItem?.cancel()
        flushWorkItem = nil
        if masterFD >= 0 {
            drainRemainingNonBlockingBytes()
        }
        if !pendingBytes.isEmpty {
            let chunk = String(decoding: pendingBytes, as: UTF8.self) + "\n"
            pendingBytes.removeAll(keepingCapacity: false)
            let completed = parser.append(chunk: chunk, at: ProcessInfo.processInfo.systemUptime)
            for sample in completed {
                onSample(sample)
            }
        }
        if let tail = parser.flushCurrentSample() {
            onSample(tail)
        }

        readSource?.cancel()
        readSource = nil
        process = nil
        pendingBytes.removeAll(keepingCapacity: false)
        parser.reset()

        if finishedProc.terminationStatus == 0 && restartCount < Self.maxAutomaticRestarts {
            restartCount += 1
            launchSession()
        } else {
            onFailure()
        }
    }

    private func drainRemainingNonBlockingBytes() {
        guard masterFD >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(masterFD, raw.baseAddress, raw.count)
            }
            if count > 0 {
                pendingBytes.append(buffer, count: count)
            } else if count < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
    }
}
