// SPDX-License-Identifier: MIT
// AppleSMC fan mode/target write sequence adapted from exelban/stats.
// Copyright (c) 2019 Serhiy Mytrovtsiy. See THIRD_PARTY_NOTICES.md.

import AppKit
import Darwin
import Foundation
import IOKit
import Security
import os

/// 监控浮窗「总览」中的 3 档手动风扇转速与自动（关闭）档位。
enum FanSpeedPreset: Int, Equatable, CaseIterable {
    case auto = 0
    case low = 1
    case medium = 2
    case high = 3

    var next: FanSpeedPreset {
        switch self {
        case .auto: .low
        case .low: .medium
        case .medium: .high
        case .high: .auto
        }
    }

    var speedFraction: Double? {
        switch self {
        case .auto: nil
        case .low: 0.35
        case .medium: 0.65
        case .high: 1.0
        }
    }

    static func targetRPM(for preset: FanSpeedPreset, minRPM: Double, maxRPM: Double) -> Int? {
        guard let fraction = preset.speedFraction,
              minRPM.isFinite, maxRPM.isFinite,
              minRPM >= 0, maxRPM > minRPM else {
            return nil
        }
        let raw = minRPM + (maxRPM - minRPM) * fraction
        let clamped = min(maxRPM, max(minRPM, raw))
        return Int(clamped.rounded())
    }
}

/// 本机 Unix 域套接字与 `--fan-daemon` 守护进程之间的固定白名单协议命令。
enum FanControlCommand: Equatable {
    case ping
    case status
    case setPreset(FanSpeedPreset)
    case quit

    var wireLine: String {
        switch self {
        case .ping: "PING\n"
        case .status: "STATUS\n"
        case .setPreset(.auto): "AUTO\n"
        case .setPreset(.low): "LEVEL 1\n"
        case .setPreset(.medium): "LEVEL 2\n"
        case .setPreset(.high): "LEVEL 3\n"
        case .quit: "QUIT\n"
        }
    }

    static func parse(_ line: String) -> FanControlCommand? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed {
        case "PING": return .ping
        case "STATUS": return .status
        case "AUTO", "LEVEL 0": return .setPreset(.auto)
        case "LEVEL 1": return .setPreset(.low)
        case "LEVEL 2": return .setPreset(.medium)
        case "LEVEL 3": return .setPreset(.high)
        case "QUIT": return .quit
        default: return nil
        }
    }
}

/// 基于 launchd Socket 按需激活的系统守护进程：仅在首次调速时安装一次，空闲或主程序退出时自动退出并恢复系统控制。
enum FanControlDaemon {
    static let argument = "--fan-daemon"
    static let label = "io.github.lingcore.winshun.fanhelper"
    static let plistPath = "/Library/LaunchDaemons/io.github.lingcore.winshun.fanhelper.plist"
    static let socketPath = "/var/run/io.github.lingcore.winshun.fanhelper.sock"
    static let socketKey = "Listeners"
    static let expectedBundleIdentifier = "io.github.lingcore.winshun"
    private static let autoIdleTimeoutSeconds: TimeInterval = 30
    private static let unlockTimeoutSeconds: TimeInterval = 25
    private static let unlockProbeIntervalSeconds: TimeInterval = 0.25

    private struct DaemonState {
        var manualEngaged = false
        var appliedPreset: FanSpeedPreset = .auto
        var pendingUnlock: (target: FanSpeedPreset, deadline: TimeInterval)? = nil
        var lastApplyFailed = false
        var chargingEngaged = false
        var chargingRestoreOnExit = true
        var shouldExit = false
        var watchedClientPID: pid_t = 0
        var verifiedClientPID: pid_t = 0
        var lastActivityUptime = ProcessInfo.processInfo.systemUptime
        var lastHardwareCheckUptime = ProcessInfo.processInfo.systemUptime
        var lastUnlockAttemptUptime: TimeInterval = 0
    }

    static func isDaemonInvocation(_ args: [String]) -> Bool {
        args.contains(argument)
    }

    static func canonicalExecutablePath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    static func renderLaunchdPlist(executablePath: String) -> String {
        let canonicalPath = xmlEscaped(canonicalExecutablePath(executablePath))
        let escapedLabel = xmlEscaped(label)
        let escapedArgument = xmlEscaped(argument)
        let escapedSocketKey = xmlEscaped(socketKey)
        let escapedSocketPath = xmlEscaped(socketPath)
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(escapedLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(canonicalPath)</string>
                <string>\(escapedArgument)</string>
            </array>
            <key>Sockets</key>
            <dict>
                <key>\(escapedSocketKey)</key>
                <dict>
                    <key>SockPathName</key>
                    <string>\(escapedSocketPath)</string>
                    <key>SockPathMode</key>
                    <integer>438</integer>
                </dict>
            </dict>
            <key>RunAtLoad</key>
            <false/>
            <key>KeepAlive</key>
            <false/>
            <key>ThrottleInterval</key>
            <integer>1</integer>
        </dict>
        </plist>
        """
    }

    static func isPlistDataMatching(_ data: Data, executablePath: String) -> Bool {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let plistLabel = plist["Label"] as? String, plistLabel == label,
              let programArgs = plist["ProgramArguments"] as? [String],
              programArgs == [canonicalExecutablePath(executablePath), argument],
              let sockets = plist["Sockets"] as? [String: Any],
              let listener = sockets[socketKey] as? [String: Any],
              let configuredSocketPath = listener["SockPathName"] as? String,
              configuredSocketPath == socketPath else {
            return false
        }
        return true
    }

    static func isInstalledPlistMatching(executablePath: String) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: plistPath)) else {
            return false
        }
        return isPlistDataMatching(data, executablePath: executablePath)
    }

    static func run() -> Never {
        guard geteuid() == 0 else {
            Log.performance.error("fan-daemon must run as root, got euid=\(geteuid(), privacy: .public)")
            Darwin.exit(1)
        }
        guard let serverFD = activateLaunchdSocket() else {
            Darwin.exit(1)
        }
        let flags = fcntl(serverFD, F_GETFL)
        if flags >= 0 {
            _ = fcntl(serverFD, F_SETFL, flags | O_NONBLOCK)
        }
        _ = fcntl(serverFD, F_SETFD, FD_CLOEXEC)

        guard let daemonExecutablePath = processExecutablePath(pid: getpid()) else {
            Log.performance.error("fan-daemon could not resolve own executable path")
            _ = Darwin.close(serverFD)
            Darwin.exit(1)
        }

        _ = Darwin.signal(SIGTERM, SIG_IGN)
        _ = Darwin.signal(SIGINT, SIG_IGN)
        _ = Darwin.signal(SIGPIPE, SIG_IGN)

        let kq = Darwin.kqueue()
        if kq >= 0 {
            var changes = [
                kevent(ident: UInt(serverFD), filter: Int16(EVFILT_READ), flags: UInt16(EV_ADD | EV_ENABLE), fflags: 0, data: 0, udata: nil),
                kevent(ident: UInt(SIGTERM), filter: Int16(EVFILT_SIGNAL), flags: UInt16(EV_ADD | EV_ENABLE), fflags: 0, data: 0, udata: nil),
                kevent(ident: UInt(SIGINT), filter: Int16(EVFILT_SIGNAL), flags: UInt16(EV_ADD | EV_ENABLE), fflags: 0, data: 0, udata: nil),
            ]
            _ = kevent(kq, &changes, Int32(changes.count), nil, 0, nil)
        }

        let smc = FanControlSMC()
        let chargingSMC = ChargingSMC()
        var state = DaemonState()
        var events = Array(repeating: kevent(ident: 0, filter: 0, flags: 0, fflags: 0, data: 0, udata: nil), count: 4)

        while !state.shouldExit {
            if kq >= 0 {
                var timeout = state.pendingUnlock != nil
                    ? timespec(tv_sec: 0, tv_nsec: 250_000_000)
                    : timespec(tv_sec: 2, tv_nsec: 0)
                let count = kevent(kq, nil, 0, &events, Int32(events.count), &timeout)
                if count < 0 {
                    if errno == EINTR { continue }
                    break
                }
                for index in 0..<Int(count) {
                    let ev = events[index]
                    if ev.filter == Int16(EVFILT_SIGNAL) {
                        state.shouldExit = true
                        break
                    }
                    if ev.filter == Int16(EVFILT_PROC) && ev.ident == UInt(state.watchedClientPID) {
                        state.shouldExit = true
                        break
                    }
                    if ev.filter == Int16(EVFILT_READ) && ev.ident == UInt(serverFD) {
                        drainConnections(
                            serverFD: serverFD,
                            kq: kq,
                            daemonExecutablePath: daemonExecutablePath,
                            smc: smc,
                            chargingSMC: chargingSMC,
                            state: &state
                        )
                    }
                }
            } else {
                drainConnections(
                    serverFD: serverFD,
                    kq: kq,
                    daemonExecutablePath: daemonExecutablePath,
                    smc: smc,
                    chargingSMC: chargingSMC,
                    state: &state
                )
                usleep(100_000)
            }

            if !state.shouldExit && state.watchedClientPID > 1 && Darwin.kill(state.watchedClientPID, 0) != 0 && errno == ESRCH {
                state.shouldExit = true
            }
            if !state.shouldExit,
               let pending = state.pendingUnlock,
               (ProcessInfo.processInfo.systemUptime - state.lastUnlockAttemptUptime) >= unlockProbeIntervalSeconds {
                advanceUnlock(pending: pending, smc: smc, state: &state)
            }
            if !state.shouldExit {
                let now = ProcessInfo.processInfo.systemUptime
                if state.manualEngaged && state.pendingUnlock == nil && (now - state.lastHardwareCheckUptime) >= 10 {
                    state.lastHardwareCheckUptime = now
                    if !smc.isAnyFanManual() {
                        state.manualEngaged = false
                        state.appliedPreset = .auto
                    }
                }
                if !state.manualEngaged && state.pendingUnlock == nil && !state.chargingEngaged && (now - state.lastActivityUptime) >= autoIdleTimeoutSeconds {
                    state.shouldExit = true
                }
            }
        }

        if state.manualEngaged || state.pendingUnlock != nil {
            _ = smc.resetAllFansToAuto()
        }
        if state.chargingEngaged && state.chargingRestoreOnExit {
            _ = chargingSMC.resetToSystemDefault()
        }
        if kq >= 0 {
            _ = Darwin.close(kq)
        }
        _ = Darwin.close(serverFD)
        // launchd 持有监听套接字；退出时切勿 unlink，否则会破坏按需再次激活。
        Darwin.exit(0)
    }

    private static func advanceUnlock(
        pending: (target: FanSpeedPreset, deadline: TimeInterval),
        smc: FanControlSMC,
        state: inout DaemonState
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        state.lastUnlockAttemptUptime = now
        switch smc.stepUnlockAndApply(pending.target) {
        case .applied:
            state.pendingUnlock = nil
            state.appliedPreset = pending.target
            state.manualEngaged = true
            state.lastApplyFailed = false
            state.lastActivityUptime = now
            state.lastHardwareCheckUptime = now
        case .waiting:
            if now >= pending.deadline {
                Log.performance.error("fan-daemon timed out waiting for thermalmonitord unlock at level \(pending.target.rawValue, privacy: .public)")
                _ = smc.resetAllFansToAuto()
                state.pendingUnlock = nil
                state.manualEngaged = false
                state.appliedPreset = .auto
                state.lastApplyFailed = true
            }
        case .failed:
            Log.performance.error("fan-daemon failed unlocking/applying level \(pending.target.rawValue, privacy: .public)")
            _ = smc.resetAllFansToAuto()
            state.pendingUnlock = nil
            state.manualEngaged = false
            state.appliedPreset = .auto
            state.lastApplyFailed = true
        }
    }

    private static func activateLaunchdSocket() -> Int32? {
        var rawFDs = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        let sentinel = rawFDs
        defer { sentinel.deallocate() }
        var fdCount = 0
        let activateErr = launch_activate_socket(socketKey, &rawFDs, &fdCount)
        defer {
            if rawFDs != sentinel {
                Darwin.free(rawFDs)
            }
        }
        guard activateErr == 0, fdCount > 0 else {
            Log.performance.error("fan-daemon launch_activate_socket failed: \(activateErr, privacy: .public)")
            return nil
        }
        let serverFD = rawFDs[0]
        for index in 1..<fdCount {
            _ = Darwin.close(rawFDs[index])
        }
        return serverFD
    }

    private static func drainConnections(
        serverFD: Int32,
        kq: Int32,
        daemonExecutablePath: String,
        smc: FanControlSMC,
        chargingSMC: ChargingSMC,
        state: inout DaemonState
    ) {
        while !state.shouldExit {
            let clientFD = Darwin.accept(serverFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            handleClient(
                clientFD: clientFD,
                kq: kq,
                daemonExecutablePath: daemonExecutablePath,
                smc: smc,
                chargingSMC: chargingSMC,
                state: &state
            )
            _ = Darwin.close(clientFD)
        }
    }

    private static func handleClient(
        clientFD: Int32,
        kq: Int32,
        daemonExecutablePath: String,
        smc: FanControlSMC,
        chargingSMC: ChargingSMC,
        state: inout DaemonState
    ) {
        var noSigPipe: Int32 = 1
        _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        guard let peerPID = authorizedPeerPID(clientFD: clientFD, daemonExecutablePath: daemonExecutablePath, state: &state) else {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        state.lastActivityUptime = now
        updateWatchedClient(pid: peerPID, kq: kq, state: &state)

        var tv = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var buffer = [UInt8](repeating: 0, count: 256)
        let capacity = buffer.count
        var received = 0
        while received < capacity {
            let n = buffer.withUnsafeMutableBytes { raw -> ssize_t in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(clientFD, base.advanced(by: received), capacity - received)
            }
            if n > 0 {
                received += n
                if buffer[0..<received].contains(0x0A) { break }
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        guard received > 0 else { return }

        let rawLine = String(decoding: buffer.prefix(received), as: UTF8.self)
        if let command = FanControlCommand.parse(rawLine) {
            switch command {
            case .ping:
                sendReply("OK\n", to: clientFD)
            case .status:
                if state.pendingUnlock != nil {
                    sendReply("UNLOCKING\n", to: clientFD)
                } else if state.lastApplyFailed {
                    sendReply("FAILED\n", to: clientFD)
                } else {
                    sendReply("APPLIED \(state.appliedPreset.rawValue)\n", to: clientFD)
                }
            case .setPreset(.auto):
                state.pendingUnlock = nil
                state.lastApplyFailed = false
                if smc.resetAllFansToAuto() {
                    state.manualEngaged = false
                    state.appliedPreset = .auto
                    sendReply("OK\n", to: clientFD)
                } else {
                    sendReply("ERR SMC_RESET\n", to: clientFD)
                }
            case .setPreset(let level):
                state.lastApplyFailed = false
                if state.pendingUnlock != nil {
                    state.pendingUnlock?.target = level
                    sendReply("PENDING\n", to: clientFD)
                } else {
                    switch smc.beginApplyPreset(level) {
                    case .applied:
                        state.manualEngaged = true
                        state.appliedPreset = level
                        sendReply("OK\n", to: clientFD)
                    case .pendingUnlock:
                        state.manualEngaged = true
                        state.pendingUnlock = (target: level, deadline: now + unlockTimeoutSeconds)
                        state.lastUnlockAttemptUptime = now
                        sendReply("PENDING\n", to: clientFD)
                    case .failed:
                        state.lastApplyFailed = true
                        sendReply("ERR SMC_WRITE\n", to: clientFD)
                    }
                }
            case .quit:
                state.pendingUnlock = nil
                if state.manualEngaged {
                    _ = smc.resetAllFansToAuto()
                    state.manualEngaged = false
                }
                if state.chargingEngaged && state.chargingRestoreOnExit {
                    _ = chargingSMC.resetToSystemDefault()
                    state.chargingEngaged = false
                }
                state.appliedPreset = .auto
                sendReply("OK\n", to: clientFD)
                state.shouldExit = true
            }
            return
        }

        if let chgCommand = ChargingControlCommand.parse(rawLine) {
            switch chgCommand {
            case .caps:
                sendReply(ChargingControlCommand.formatCapsReply(chargingSMC.probeCapabilities()) + "\n", to: clientFD)
            case .state:
                sendReply(ChargingControlCommand.formatStateReply(chargingSMC.readCurrentState()) + "\n", to: clientFD)
            case .setRestoreOnExit(let restore):
                state.chargingRestoreOnExit = restore
                sendReply("OK\n", to: clientFD)
            case .reset:
                if chargingSMC.resetToSystemDefault() {
                    state.chargingEngaged = false
                    sendReply("OK\n", to: clientFD)
                } else {
                    sendReply("ERR CHG_RESET\n", to: clientFD)
                }
            case .apply(let inhibit, let discharge, let bclmLimit, let chwa, let led):
                switch chargingSMC.apply(
                    inhibit: inhibit,
                    discharge: discharge,
                    bclmLimit: bclmLimit,
                    chwa: chwa,
                    led: led
                ) {
                case .applied:
                    state.chargingEngaged = inhibit || discharge || chwa || led != .system || (bclmLimit > 0 && bclmLimit < 100)
                    sendReply("OK\n", to: clientFD)
                case .missingInhibitKey:
                    sendReply("ERR NO_INHIBIT_KEY\n", to: clientFD)
                case .missingDischargeKey:
                    sendReply("ERR NO_DISCHARGE_KEY\n", to: clientFD)
                case .writeFailed:
                    sendReply("ERR CHG_WRITE\n", to: clientFD)
                }
            }
            return
        }

        sendReply("ERR INVALID\n", to: clientFD)
    }

    private static func authorizedPeerPID(
        clientFD: Int32,
        daemonExecutablePath: String,
        state: inout DaemonState
    ) -> pid_t? {
        var peerPID: pid_t = 0
        var pidSize = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(clientFD, SOL_LOCAL, LOCAL_PEERPID, &peerPID, &pidSize) == 0,
              peerPID > 1 else {
            Log.performance.warning("fan-daemon rejected peer without valid PID")
            return nil
        }
        guard let peerPath = processExecutablePath(pid: peerPID),
              peerPath == daemonExecutablePath else {
            Log.performance.warning("fan-daemon rejected peer PID \(peerPID, privacy: .public) due to path mismatch")
            return nil
        }
        if peerPID == state.verifiedClientPID && peerPID == state.watchedClientPID {
            return peerPID
        }
        var guest: SecCode?
        let attrs = [kSecGuestAttributePid as String: NSNumber(value: peerPID)] as CFDictionary
        let guestStatus = SecCodeCopyGuestWithAttributes(nil, attrs, [], &guest)
        guard guestStatus == errSecSuccess, let guest else {
            Log.performance.warning("fan-daemon SecCodeCopyGuestWithAttributes failed for PID \(peerPID, privacy: .public): \(guestStatus, privacy: .public)")
            return nil
        }
        let validStatus = SecCodeCheckValidity(guest, [], nil)
        guard validStatus == errSecSuccess else {
            Log.performance.warning("fan-daemon SecCodeCheckValidity failed for PID \(peerPID, privacy: .public): \(validStatus, privacy: .public)")
            return nil
        }
        var staticCode: SecStaticCode?
        let staticStatus = SecCodeCopyStaticCode(guest, [], &staticCode)
        guard staticStatus == errSecSuccess, let staticCode else {
            Log.performance.warning("fan-daemon SecCodeCopyStaticCode failed for PID \(peerPID, privacy: .public): \(staticStatus, privacy: .public)")
            return nil
        }
        var infoCF: CFDictionary?
        let infoStatus = SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF)
        guard infoStatus == errSecSuccess,
              let info = infoCF as? [String: Any],
              let identifier = info[kSecCodeInfoIdentifier as String] as? String,
              identifier == expectedBundleIdentifier else {
            Log.performance.warning("fan-daemon rejected peer PID \(peerPID, privacy: .public) due to signing identifier mismatch")
            return nil
        }
        state.verifiedClientPID = peerPID
        return peerPID
    }

    private static func updateWatchedClient(pid: pid_t, kq: Int32, state: inout DaemonState) {
        guard pid != state.watchedClientPID else { return }
        if kq >= 0 {
            if state.watchedClientPID > 1 {
                var remove = [kevent(ident: UInt(state.watchedClientPID), filter: Int16(EVFILT_PROC), flags: UInt16(EV_DELETE), fflags: 0, data: 0, udata: nil)]
                _ = kevent(kq, &remove, 1, nil, 0, nil)
            }
            var add = [kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT), fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)]
            _ = kevent(kq, &add, 1, nil, 0, nil)
        }
        state.watchedClientPID = pid
    }

    private static func processExecutablePath(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return canonicalExecutablePath(String(cString: buffer))
    }

    private static func xmlEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func sendReply(_ reply: String, to fd: Int32) {
        let bytes = Array(reply.utf8)
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { raw -> ssize_t in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
            }
            if written > 0 {
                offset += written
            } else if written < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
    }

    fileprivate static func bindUnixAddress(_ path: String, to addr: inout sockaddr_un) -> Bool {
        let utf8 = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard utf8.count < maxLen else { return false }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in utf8.enumerated() {
                raw[index] = byte
            }
        }
        return true
    }
}

/// 底层 AppleSMC 键值读写客户端，由风扇调速与充电管理共同复用。
final class SMCKeyClient {
    private var connection: io_connect_t = 0
    private var keyInfoCache: [String: SMCReadPacket.KeyInfo] = [:]
    private(set) var lastError: (kr: kern_return_t, smcResult: UInt8) = (KERN_SUCCESS, 0)

    init() {
        openConnection()
    }

    deinit {
        if connection != 0 {
            IOServiceClose(connection)
        }
    }

    var isConnected: Bool { connection != 0 }

    func ensureConnection() -> Bool {
        if connection == 0 {
            openConnection()
        }
        return connection != 0
    }

    func openConnection() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else {
            connection = 0
            return
        }
        defer { IOObjectRelease(service) }
        var conn: io_connect_t = 0
        if IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS {
            connection = conn
        } else {
            connection = 0
        }
    }

    func isWritableKey(_ key: String, minSize: UInt32) -> Bool {
        guard let info = readKeyInfo(key), info.size >= minSize else { return false }
        return (info.attributes & 0x40) != 0
    }

    func writeWithRetry(
        key: String,
        size: UInt32,
        bytes: [UInt8],
        maxAttempts: Int,
        delayMicros: UInt32
    ) -> Bool {
        for attempt in 0..<maxAttempts {
            if writeKeyBytes(key, size: size, bytes: bytes) {
                return true
            }
            if attempt + 1 < maxAttempts {
                usleep(delayMicros)
            }
        }
        Log.performance.error("SMC write failed for \(key, privacy: .public): kr=\(self.lastError.kr, privacy: .public) smcResult=\(self.lastError.smcResult, privacy: .public)")
        return false
    }

    func readKeyInfo(_ key: String) -> SMCReadPacket.KeyInfo? {
        if let cached = keyInfoCache[key] {
            return cached
        }
        var input = SMCReadPacket()
        input.key = ChipTemperatureReader.code(key)
        input.command = 9 // readKeyInfo
        guard let output = call(&input), output.info.size > 0, output.info.size <= 32 else {
            return nil
        }
        keyInfoCache[key] = output.info
        return output.info
    }

    func readKeyBytes(_ key: String) -> [UInt8]? {
        guard let info = readKeyInfo(key) else { return nil }
        var input = SMCReadPacket()
        input.key = ChipTemperatureReader.code(key)
        input.command = 5 // readBytes
        input.info.size = info.size
        guard var output = call(&input) else { return nil }
        return withUnsafeBytes(of: &output.bytes) { raw in
            Array(raw.prefix(Int(info.size)))
        }
    }

    func writeKeyBytes(_ key: String, size: UInt32, bytes: [UInt8]) -> Bool {
        guard size > 0, size <= 32, bytes.count <= 32 else { return false }
        var input = SMCReadPacket()
        input.key = ChipTemperatureReader.code(key)
        input.command = 6 // writeBytes
        input.info.size = size
        withUnsafeMutableBytes(of: &input.bytes) { raw in
            raw.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in bytes.enumerated() {
                raw[index] = byte
            }
        }
        return call(&input) != nil
    }

    private func call(_ input: inout SMCReadPacket) -> SMCReadPacket? {
        guard connection != 0 else { return nil }
        var output = SMCReadPacket()
        var size = MemoryLayout<SMCReadPacket>.stride
        let result = IOConnectCallStructMethod(connection, 2, &input, size, &output, &size)
        guard result == KERN_SUCCESS, output.result == 0, size == MemoryLayout<SMCReadPacket>.stride else {
            lastError = (result, output.result)
            return nil
        }
        lastError = (KERN_SUCCESS, 0)
        return output
    }
}

private final class FanControlSMC {
    enum ImmediateApplyResult {
        case applied
        case pendingUnlock
        case failed
    }

    enum UnlockStepResult {
        case applied
        case waiting
        case failed
    }

    private static let ui8Code = ChipTemperatureReader.code("ui8 ")
    private static let fltCode = ChipTemperatureReader.code("flt ")
    private static let fpe2Code = ChipTemperatureReader.code("fpe2")

    private let client = SMCKeyClient()
    private var fanModeUsesLowercase: Bool?

    static func isManualModeActiveReadOnly() -> Bool? {
        let smc = FanControlSMC()
        guard smc.client.isConnected else { return nil }
        #if arch(arm64)
        let key = smc.fanModeKey(0)
        guard let bytes = smc.client.readKeyBytes(key), let mode = bytes.first else { return nil }
        return mode == 1
        #else
        guard let bytes = smc.client.readKeyBytes("FS! "), bytes.count >= 2 else { return nil }
        let mask = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
        return mask != 0
        #endif
    }

    func isAnyFanManual() -> Bool {
        guard client.ensureConnection() else { return false }
        #if arch(arm64)
        guard let count = readFanCount() else { return false }
        for index in 0..<count {
            if client.readKeyBytes(fanModeKey(index))?.first == 1 {
                return true
            }
        }
        return false
        #else
        guard let bytes = client.readKeyBytes("FS! "), bytes.count >= 2 else { return false }
        return ((UInt16(bytes[0]) << 8) | UInt16(bytes[1])) != 0
        #endif
    }

    func beginApplyPreset(_ preset: FanSpeedPreset) -> ImmediateApplyResult {
        guard let resolved = resolveTargets(for: preset) else {
            return .failed
        }

        #if arch(arm64)
        var needsUnlock = false
        var anySystemLocked = false
        for index in 0..<resolved.count {
            let mode = client.readKeyBytes(fanModeKey(index))?.first
            if mode != 1 {
                needsUnlock = true
            }
            if mode == 3 {
                anySystemLocked = true
            }
        }
        if !needsUnlock {
            return writeAllTargets(resolved.targets) ? .applied : .failed
        }

        let hasFtst = client.readKeyInfo("Ftst") != nil
        if !hasFtst || !anySystemLocked {
            var directAllSucceeded = true
            for index in 0..<resolved.count {
                let modeKey = fanModeKey(index)
                guard let info = client.readKeyInfo(modeKey), info.size >= 1 else {
                    directAllSucceeded = false
                    break
                }
                if !client.writeKeyBytes(modeKey, size: info.size, bytes: [1]) {
                    directAllSucceeded = false
                    break
                }
            }
            if directAllSucceeded {
                usleep(50_000)
                if (0..<resolved.count).allSatisfy({ client.readKeyBytes(fanModeKey($0))?.first == 1 }) {
                    return writeAllTargets(resolved.targets) ? .applied : .failed
                }
            }
        }

        // Apple Silicon M1–M4：仅写入 Ftst = 1 后立刻返回 .pendingUnlock，避免阻塞守护线程与前端操作。
        guard hasFtst,
              let ftstInfo = client.readKeyInfo("Ftst"), ftstInfo.size >= 1,
              let ftstCurrent = client.readKeyBytes("Ftst") else {
            return .failed
        }
        if ftstCurrent.first != 1 {
            guard client.writeWithRetry(key: "Ftst", size: ftstInfo.size, bytes: [1], maxAttempts: 20, delayMicros: 50_000) else {
                return .failed
            }
        }
        return .pendingUnlock
        #else
        guard let modeInfo = client.readKeyInfo("FS! "), modeInfo.size >= 2,
              let current = client.readKeyBytes("FS! "), current.count >= 2 else {
            return .failed
        }
        var mask = (UInt16(current[0]) << 8) | UInt16(current[1])
        for target in resolved.targets {
            mask |= UInt16(1) << target.id
        }
        guard client.writeKeyBytes("FS! ", size: modeInfo.size, bytes: [UInt8(mask >> 8), UInt8(mask & 0xFF)]) else {
            return .failed
        }
        return writeAllTargets(resolved.targets) ? .applied : .failed
        #endif
    }

    func stepUnlockAndApply(_ preset: FanSpeedPreset) -> UnlockStepResult {
        guard let resolved = resolveTargets(for: preset) else {
            return .failed
        }

        #if arch(arm64)
        let mode0Key = fanModeKey(0)
        guard let info0 = client.readKeyInfo(mode0Key), info0.size >= 1 else {
            return .failed
        }
        if client.readKeyBytes(mode0Key)?.first != 1 {
            // 单次非阻塞试探 F0Md = 1，由外层 kqueue 定时调度而非长 sleep 阻塞。
            if !client.writeKeyBytes(mode0Key, size: info0.size, bytes: [1]) {
                return .waiting
            }
        }

        for index in 1..<resolved.count {
            let modeKey = fanModeKey(index)
            guard let info = client.readKeyInfo(modeKey), info.size >= 1 else {
                return .failed
            }
            if client.readKeyBytes(modeKey)?.first != 1 {
                if !client.writeWithRetry(key: modeKey, size: info.size, bytes: [1], maxAttempts: 20, delayMicros: 50_000) {
                    return .waiting
                }
            }
        }

        return writeAllTargets(resolved.targets) ? .applied : .failed
        #else
        return beginApplyPreset(preset) == .applied ? .applied : .failed
        #endif
    }

    func resetAllFansToAuto() -> Bool {
        guard client.ensureConnection() else { return false }
        #if arch(arm64)
        let count = readFanCount() ?? 2
        if let ftstInfo = client.readKeyInfo("Ftst"), ftstInfo.size >= 1,
           let ftstBytes = client.readKeyBytes("Ftst") {
            if ftstBytes.first == 1 {
                bestEffortZeroManualFans(fanCount: count)
            }
            if ftstBytes.first != 0 {
                return client.writeWithRetry(key: "Ftst", size: ftstInfo.size, bytes: [0], maxAttempts: 40, delayMicros: 50_000)
            }
            // M3/M4 上 Ftst 已为 0 时，thermalmonitord 会将 F*Md 保持在系统模式 3，不能误写回 0。
            return true
        }

        // 无 Ftst 键的机型（M5+）：仅将当前处于手动模式（1）的风扇恢复为 0。
        var success = true
        for index in 0..<count {
            let modeKey = fanModeKey(index)
            guard let info = client.readKeyInfo(modeKey), info.size >= 1,
                  let bytes = client.readKeyBytes(modeKey), bytes.first == 1 else {
                continue
            }
            if !client.writeWithRetry(key: modeKey, size: info.size, bytes: [0], maxAttempts: 20, delayMicros: 50_000) {
                success = false
            }
            _ = writeFanTarget(index, rpm: 0)
        }
        return success
        #else
        guard let modeInfo = client.readKeyInfo("FS! "), modeInfo.size >= 2 else {
            return false
        }
        return client.writeKeyBytes("FS! ", size: modeInfo.size, bytes: [0, 0])
        #endif
    }

    private func resolveTargets(for preset: FanSpeedPreset) -> (count: Int, targets: [(id: Int, rpm: Int)])? {
        guard client.ensureConnection(),
              let count = readFanCount(), count > 0 else {
            return nil
        }
        var targets: [(id: Int, rpm: Int)] = []
        targets.reserveCapacity(count)
        for index in 0..<count {
            guard let bounds = readFanBounds(index),
                  let rpm = FanSpeedPreset.targetRPM(for: preset, minRPM: bounds.minRPM, maxRPM: bounds.maxRPM) else {
                continue
            }
            targets.append((index, rpm))
        }
        guard !targets.isEmpty else { return nil }
        return (count, targets)
    }

    private func writeAllTargets(_ targets: [(id: Int, rpm: Int)]) -> Bool {
        for target in targets {
            guard writeFanTarget(target.id, rpm: target.rpm) else {
                return false
            }
        }
        return true
    }

    #if arch(arm64)
    private func bestEffortZeroManualFans(fanCount: Int) {
        for index in 0..<fanCount {
            let modeKey = fanModeKey(index)
            guard let info = client.readKeyInfo(modeKey), info.size >= 1,
                  let bytes = client.readKeyBytes(modeKey), bytes.first == 1 else {
                continue
            }
            _ = client.writeKeyBytes(modeKey, size: info.size, bytes: [0])
            _ = writeFanTarget(index, rpm: 0)
        }
    }
    #endif

    private func fanModeKey(_ index: Int) -> String {
        if let lower = fanModeUsesLowercase {
            return lower ? String(format: "F%Xmd", index) : String(format: "F%XMd", index)
        }
        let lower = client.readKeyInfo("F0md") != nil
        fanModeUsesLowercase = lower
        return lower ? String(format: "F%Xmd", index) : String(format: "F%XMd", index)
    }

    private func readFanCount() -> Int? {
        guard let info = client.readKeyInfo("FNum"), info.type == Self.ui8Code, info.size == 1,
              let bytes = client.readKeyBytes("FNum"), let count = bytes.first else {
            return nil
        }
        let intCount = Int(count)
        return (1...16).contains(intCount) ? intCount : nil
    }

    private func readFanBounds(_ index: Int) -> (minRPM: Double, maxRPM: Double)? {
        let minKey = String(format: "F%XMn", index)
        let maxKey = String(format: "F%XMx", index)
        guard let minRPM = readFanValue(minKey),
              let maxRPM = readFanValue(maxKey),
              maxRPM > minRPM else {
            return nil
        }
        return (minRPM, maxRPM)
    }

    private func readFanValue(_ key: String) -> Double? {
        guard let info = client.readKeyInfo(key),
              let bytes = client.readKeyBytes(key) else {
            return nil
        }
        return bytes.withUnsafeBytes { raw -> Double? in
            if info.type == Self.fltCode && raw.count == 4 {
                let bits = UInt32(raw[0]) | UInt32(raw[1]) << 8 | UInt32(raw[2]) << 16 | UInt32(raw[3]) << 24
                let val = Double(Float(bitPattern: bits))
                return val.isFinite ? val : nil
            }
            if info.type == Self.fpe2Code && raw.count == 2 {
                return Double((UInt16(raw[0]) << 8) | UInt16(raw[1])) / 4.0
            }
            return nil
        }
    }

    private func writeFanTarget(_ index: Int, rpm: Int) -> Bool {
        let key = String(format: "F%XTg", index)
        guard let info = client.readKeyInfo(key) else { return false }
        let bytes: [UInt8]
        if info.type == Self.fltCode && info.size == 4 {
            let bits = Float(rpm).bitPattern.littleEndian
            bytes = withUnsafeBytes(of: bits) { Array($0) }
        } else if info.type == Self.fpe2Code && info.size == 2 {
            let clamped = min(16383, max(0, rpm))
            let encoded = UInt16(clamped) << 2
            bytes = [UInt8(encoded >> 8), UInt8(encoded & 0xFF)]
        } else {
            return false
        }
        return client.writeWithRetry(key: key, size: info.size, bytes: bytes, maxAttempts: 20, delayMicros: 50_000)
    }
}

/// 主线程持有风扇档位状态；点击即切换，等待系统释放控制期间不阻塞界面且支持连续换档/取消。
@MainActor
final class FanControlManager: ObservableObject {
    enum DaemonSetupResult: Equatable {
        case ready
        case cancelled
        case installFailed
    }

    enum DaemonStatusReply: Equatable {
        case unlocking
        case applied(FanSpeedPreset)
        case failed
    }

    static let shared = FanControlManager()
    static private(set) var isInstantiated = false

    @Published private(set) var preset: FanSpeedPreset = .auto
    @Published private(set) var isAuthorizing = false
    @Published private(set) var isSyncing = false

    private let ioQueue = DispatchQueue(label: "com.prismkit.fan-control", qos: .userInitiated)
    private var confirmedPreset: FanSpeedPreset = .auto
    private var commandGeneration: UInt64 = 0
    private var statusPollWorkItem: DispatchWorkItem?
    private var didCommunicateWithDaemon = false
    private var wakeObserver: NSObjectProtocol?

    private init() {
        Self.isInstantiated = true
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncHardwareState()
            }
        }
    }

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    func cyclePreset(onNotice: @escaping (String) -> Void) {
        guard !isAuthorizing else { return }
        let target = preset.next
        commandGeneration &+= 1
        let gen = commandGeneration
        statusPollWorkItem?.cancel()
        statusPollWorkItem = nil

        let executablePath = Self.currentExecutablePath()
        let installPrompt = L("PrismKit 需要一次性安装硬件控制服务（用于风扇调速与充电管理），安装后无需重复输入密码。")
        let alreadyInstalled = !executablePath.isEmpty
            && Self.isDaemonInstalledAndMatching(executablePath: executablePath)
            && FileManager.default.fileExists(atPath: FanControlDaemon.socketPath)

        if alreadyInstalled {
            preset = target
            if target == .auto {
                isSyncing = false
            }
        } else {
            isAuthorizing = true
        }

        ioQueue.async { [weak self] in
            guard let self else { return }
            var reply: String?
            if alreadyInstalled {
                reply = Self.sendCommand(.setPreset(target), to: FanControlDaemon.socketPath, timeoutSeconds: 5)
            }

            if reply == nil {
                guard !executablePath.isEmpty else {
                    Log.performance.error("fan-control missing executable path")
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.commandGeneration == gen else { return }
                        self.isAuthorizing = false
                        self.isSyncing = false
                        self.preset = self.confirmedPreset
                        onNotice(L("风扇控制服务安装失败，请重试"))
                    }
                    return
                }

                DispatchQueue.main.async { [weak self] in
                    guard let self, self.commandGeneration == gen else { return }
                    self.isAuthorizing = true
                }

                let setupResult = Self.installAndBootstrapDaemon(executablePath: executablePath, prompt: installPrompt)
                guard setupResult == .ready else {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.commandGeneration == gen else { return }
                        self.isAuthorizing = false
                        self.isSyncing = false
                        self.preset = self.confirmedPreset
                        switch setupResult {
                        case .cancelled:
                            onNotice(L("已取消风扇控制授权"))
                        case .installFailed, .ready:
                            onNotice(L("风扇控制服务安装失败，请重试"))
                        }
                    }
                    return
                }

                DispatchQueue.main.async { [weak self] in
                    guard let self, self.commandGeneration == gen else { return }
                    self.isAuthorizing = false
                    self.preset = target
                }
                reply = Self.sendCommand(.setPreset(target), to: FanControlDaemon.socketPath, timeoutSeconds: 5)
            }

            DispatchQueue.main.async { [weak self] in
                guard let self, self.commandGeneration == gen else { return }
                self.didCommunicateWithDaemon = true
                self.isAuthorizing = false
                switch reply {
                case "OK":
                    self.confirmedPreset = target
                    self.preset = target
                    self.isSyncing = false
                    onNotice(target == .auto ? L("风扇已恢复系统自动控制") : L("风扇已设为 %ld 档", target.rawValue))
                    PerformanceMonitor.shared.refreshAfterFanChange()
                case "PENDING":
                    self.preset = target
                    self.isSyncing = true
                    onNotice(L("正在接管风扇至 %ld 档（约需数秒）…", target.rawValue))
                    self.scheduleStatusPoll(generation: gen, onNotice: onNotice)
                default:
                    Log.performance.error("fan-control setPreset(\(target.rawValue, privacy: .public)) failed, reply=\(reply ?? "nil", privacy: .public)")
                    self.preset = self.confirmedPreset
                    self.isSyncing = false
                    onNotice(L("风扇调速失败，请稍后重试"))
                }
            }
        }
    }

    func syncHardwareState() {
        guard preset != .auto, !isAuthorizing, !isSyncing else { return }
        let expectedGen = commandGeneration
        ioQueue.async { [weak self] in
            let active = FanControlSMC.isManualModeActiveReadOnly()
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.commandGeneration == expectedGen,
                      !self.isAuthorizing,
                      !self.isSyncing else { return }
                if active == false {
                    self.confirmedPreset = .auto
                    self.preset = .auto
                }
            }
        }
    }

    func resetLocalStateAfterUninstall() {
        statusPollWorkItem?.cancel()
        statusPollWorkItem = nil
        commandGeneration &+= 1
        didCommunicateWithDaemon = false
        isAuthorizing = false
        isSyncing = false
        confirmedPreset = .auto
        preset = .auto
    }

    nonisolated static func currentExecutablePath() -> String {
        let rawPath = Bundle.main.executableURL?.path ?? ProcessInfo.processInfo.arguments.first ?? ""
        return rawPath.isEmpty ? "" : FanControlDaemon.canonicalExecutablePath(rawPath)
    }

    nonisolated static func isDaemonInstalledAndMatching(executablePath: String = currentExecutablePath()) -> Bool {
        !executablePath.isEmpty && FanControlDaemon.isInstalledPlistMatching(executablePath: executablePath)
    }

    func shutdown() {
        let shouldNotifyDaemon = didCommunicateWithDaemon || preset != .auto || confirmedPreset != .auto
        statusPollWorkItem?.cancel()
        statusPollWorkItem = nil
        commandGeneration &+= 1
        didCommunicateWithDaemon = false
        isAuthorizing = false
        isSyncing = false
        confirmedPreset = .auto
        preset = .auto
        guard shouldNotifyDaemon else {
            return
        }
        _ = Self.sendCommand(.quit, to: FanControlDaemon.socketPath, timeoutSeconds: 2)
    }

    nonisolated static func classifyOsascriptFailure(stderr: String) -> DaemonSetupResult {
        let lower = stderr.lowercased()
        if lower.contains("(-128)") || lower.contains("user canceled") || stderr.contains("\u{7528}\u{6237}\u{5DF2}\u{53D6}\u{6D88}") {
            return .cancelled
        }
        return .installFailed
    }

    nonisolated static func parseStatusReply(_ reply: String?) -> DaemonStatusReply? {
        guard let trimmed = reply?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        if trimmed == "UNLOCKING" {
            return .unlocking
        }
        if trimmed == "FAILED" {
            return .failed
        }
        if trimmed.hasPrefix("APPLIED ") {
            let rawValueString = trimmed.dropFirst("APPLIED ".count)
            guard let rawValue = Int(rawValueString),
                  let preset = FanSpeedPreset(rawValue: rawValue) else {
                return nil
            }
            return .applied(preset)
        }
        return nil
    }

    private func scheduleStatusPoll(generation: UInt64, onNotice: @escaping (String) -> Void) {
        statusPollWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.commandGeneration == generation else { return }
            self.ioQueue.async { [weak self] in
                let reply = Self.sendCommand(.status, to: FanControlDaemon.socketPath, timeoutSeconds: 2)
                let parsed = Self.parseStatusReply(reply)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.commandGeneration == generation else { return }
                    self.handleStatusPollResult(parsed, rawReply: reply, generation: generation, onNotice: onNotice)
                }
            }
        }
        statusPollWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func handleStatusPollResult(
        _ parsed: DaemonStatusReply?,
        rawReply: String?,
        generation: UInt64,
        onNotice: @escaping (String) -> Void
    ) {
        switch parsed {
        case .unlocking:
            scheduleStatusPoll(generation: generation, onNotice: onNotice)
        case .applied(let applied):
            statusPollWorkItem = nil
            isSyncing = false
            confirmedPreset = applied
            preset = applied
            onNotice(applied == .auto ? L("风扇已恢复系统自动控制") : L("风扇已设为 %ld 档", applied.rawValue))
            PerformanceMonitor.shared.refreshAfterFanChange()
        case .failed, nil:
            statusPollWorkItem = nil
            Log.performance.error("fan-control unlock failed during status poll, reply=\(rawReply ?? "nil", privacy: .public)")
            isSyncing = false
            confirmedPreset = .auto
            preset = .auto
            onNotice(L("风扇调速失败，请稍后重试"))
        }
    }

    nonisolated static func installAndBootstrapDaemon(
        executablePath: String,
        prompt: String
    ) -> DaemonSetupResult {
        let plistContent = FanControlDaemon.renderLaunchdPlist(executablePath: executablePath)
        let tempPlistPath = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("pkfan-plist-\(UUID().uuidString).plist")
        do {
            try plistContent.write(toFile: tempPlistPath, atomically: true, encoding: .utf8)
        } catch {
            Log.performance.error("fan-control failed writing temporary plist: \(error.localizedDescription, privacy: .public)")
            return .installFailed
        }
        defer { try? FileManager.default.removeItem(atPath: tempPlistPath) }

        let label = FanControlDaemon.label
        let plistPath = FanControlDaemon.plistPath
        let socketPath = FanControlDaemon.socketPath
        let cmd = """
        /bin/launchctl bootout system/\(label) >/dev/null 2>&1 || true
        /bin/launchctl bootout system \(posixShellQuote(plistPath)) >/dev/null 2>&1 || true
        /bin/rm -f \(posixShellQuote(socketPath))
        /usr/bin/install -o root -g wheel -m 644 \(posixShellQuote(tempPlistPath)) \(posixShellQuote(plistPath))
        /bin/launchctl enable system/\(label) >/dev/null 2>&1 || true
        if ! /bin/launchctl bootstrap system \(posixShellQuote(plistPath)); then
            /bin/sleep 0.5
            /bin/launchctl bootout system/\(label) >/dev/null 2>&1 || true
            /bin/launchctl bootstrap system \(posixShellQuote(plistPath))
        fi
        """

        let scriptResult = runPrivilegedShellScript(cmd, prompt: prompt)
        guard scriptResult == .ready else { return scriptResult }

        let deadline = CFAbsoluteTimeGetCurrent() + 5.0
        while CFAbsoluteTimeGetCurrent() < deadline {
            if sendCommand(.ping, to: socketPath, timeoutSeconds: 4) == "OK" {
                return .ready
            }
            usleep(100_000)
        }
        Log.performance.error("fan-daemon installed but failed PING within 5s at \(socketPath, privacy: .public)")
        return .installFailed
    }

    nonisolated static func uninstallDaemon(prompt: String) -> DaemonSetupResult {
        let label = FanControlDaemon.label
        let plistPath = FanControlDaemon.plistPath
        let socketPath = FanControlDaemon.socketPath
        let cmd = """
        /bin/launchctl bootout system/\(label) >/dev/null 2>&1 || true
        /bin/launchctl bootout system \(posixShellQuote(plistPath)) >/dev/null 2>&1 || true
        /bin/rm -f \(posixShellQuote(plistPath)) \(posixShellQuote(socketPath))
        """
        let result = runPrivilegedShellScript(cmd, prompt: prompt)
        guard result == .ready else { return result }
        return FileManager.default.fileExists(atPath: plistPath) ? .installFailed : .ready
    }

    private nonisolated static func runPrivilegedShellScript(_ cmd: String, prompt: String) -> DaemonSetupResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = [
            "-e", "on run argv",
            "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
            "-e", "end run",
            "--", cmd, prompt,
        ]
        let errPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            Log.performance.error("fan-control failed launching osascript: \(error.localizedDescription, privacy: .public)")
            return .installFailed
        }

        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            Log.performance.error("fan-control osascript exited with \(proc.terminationStatus, privacy: .public): \(errText, privacy: .public)")
            return classifyOsascriptFailure(stderr: errText)
        }
        return .ready
    }

    private nonisolated static func sendCommand(
        _ command: FanControlCommand,
        to socketPath: String = FanControlDaemon.socketPath,
        timeoutSeconds: Int
    ) -> String? {
        sendRawCommand(command.wireLine, to: socketPath, timeoutSeconds: timeoutSeconds)
    }

    nonisolated static func sendRawCommand(
        _ wireLine: String,
        to socketPath: String = FanControlDaemon.socketPath,
        timeoutSeconds: Int
    ) -> String? {
        var addr = sockaddr_un()
        guard FanControlDaemon.bindUnixAddress(socketPath, to: &addr) else { return nil }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { _ = Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { return nil }

        let outBytes = Array(wireLine.utf8)
        var sent = 0
        while sent < outBytes.count {
            let n = outBytes.withUnsafeBytes { raw -> ssize_t in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.write(fd, base.advanced(by: sent), outBytes.count - sent)
            }
            if n > 0 {
                sent += n
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return nil
            }
        }

        var inBuffer = [UInt8](repeating: 0, count: 256)
        let inCapacity = inBuffer.count
        var received = 0
        while received < inCapacity {
            let n = inBuffer.withUnsafeMutableBytes { raw -> ssize_t in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: received), inCapacity - received)
            }
            if n > 0 {
                received += n
                if inBuffer[0..<received].contains(0x0A) { break }
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        guard received > 0 else { return nil }
        return String(decoding: inBuffer.prefix(received), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func posixShellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
