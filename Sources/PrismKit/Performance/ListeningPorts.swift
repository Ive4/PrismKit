// SPDX-License-Identifier: MIT

import Darwin
import Foundation

/// 本机处于监听状态的 TCP 端口条目。
struct ListeningPortEntry: Equatable, Identifiable {
    let id: String
    let port: UInt16
    let bindAddress: String
    let pid: pid_t
    let processName: String
    let bundleID: String?
    let isIPv6: Bool

    var localURLString: String { "http://localhost:\(port)" }
}

/// 纯 Darwin `libproc` 监听端口扫描器：零 `lsof` 子进程、零提权，仅在展开网络详情页时按需调用。
enum ListeningPortScanner {
    private struct DedupKey: Hashable {
        let pid: pid_t
        let port: UInt16
        let isIPv6: Bool
    }

    private struct ProcessMeta {
        let name: String
        let bundleID: String?
    }

    static func scan(
        runningApps: [pid_t: RunningAppMeta] = [:],
        currentPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> [ListeningPortEntry] {
        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else { return [] }

        var pids = [pid_t](repeating: 0, count: Int(estimatedCount) + 64)
        let bufferBytes = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let actualCount = pids.withUnsafeMutableBytes { raw in
            proc_listallpids(raw.baseAddress, bufferBytes)
        }
        guard actualCount > 0 else { return [] }

        let count = min(Int(actualCount), pids.count)
        let fdStride = MemoryLayout<proc_fdinfo>.stride
        let sockSize = Int32(MemoryLayout<socket_fdinfo>.stride)
        var seen: Set<DedupKey> = []
        var entries: [ListeningPortEntry] = []

        for index in 0..<count {
            let pid = pids[index]
            guard pid > 0, pid != currentPID else { continue }

            let fdBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard fdBytes > 0 else { continue }
            let fdCapacity = Int(fdBytes) / fdStride + 16
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: fdCapacity)
            let actualFDBytes = fds.withUnsafeMutableBytes { raw in
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw.baseAddress, Int32(fdCapacity * fdStride))
            }
            guard actualFDBytes > 0 else { continue }
            let fdCount = min(fdCapacity, Int(actualFDBytes) / fdStride)

            var cachedMeta: ProcessMeta?
            for fdIndex in 0..<fdCount {
                let fd = fds[fdIndex]
                guard fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { continue }

                var sockInfo = socket_fdinfo()
                let ret = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &sockInfo, sockSize)
                guard ret == sockSize else { continue }
                guard sockInfo.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }

                let tcp = sockInfo.psi.soi_proto.pri_tcp
                guard tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }

                let ini = tcp.tcpsi_ini
                let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport))
                guard port > 0 else { continue }

                let family = sockInfo.psi.soi_family
                let isIPv6: Bool
                let bindAddress: String
                if family == AF_INET6 {
                    isIPv6 = true
                    var addr6 = ini.insi_laddr.ina_6
                    bindAddress = formatIPv6(&addr6)
                } else if family == AF_INET {
                    isIPv6 = false
                    var addr4 = ini.insi_laddr.ina_46.i46a_addr4
                    bindAddress = formatIPv4(&addr4)
                } else {
                    continue
                }

                let key = DedupKey(pid: pid, port: port, isIPv6: isIPv6)
                guard seen.insert(key).inserted else { continue }

                let meta = cachedMeta ?? resolveProcessMeta(pid: pid, runningApps: runningApps)
                cachedMeta = meta

                entries.append(ListeningPortEntry(
                    id: "\(pid):\(port):\(isIPv6 ? "6" : "4")",
                    port: port,
                    bindAddress: bindAddress,
                    pid: pid,
                    processName: meta.name,
                    bundleID: meta.bundleID,
                    isIPv6: isIPv6
                ))
            }
        }

        return entries.sorted { lhs, rhs in
            if lhs.port != rhs.port { return lhs.port < rhs.port }
            let nameOrder = lhs.processName.localizedStandardCompare(rhs.processName)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            if lhs.pid != rhs.pid { return lhs.pid < rhs.pid }
            return !lhs.isIPv6 && rhs.isIPv6
        }
    }

    private static func resolveProcessMeta(pid: pid_t, runningApps: [pid_t: RunningAppMeta]) -> ProcessMeta {
        if let app = runningApps[pid], !app.localizedName.isEmpty {
            return ProcessMeta(name: app.localizedName, bundleID: app.bundleIdentifier)
        }

        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let pathLen = pathBuffer.withUnsafeMutableBytes { buf in
            proc_pidpath(pid, buf.baseAddress, UInt32(buf.count))
        }
        if pathLen > 0 {
            let exePath = String(cString: pathBuffer)
            if let appPath = ProcessAggregator.outermostAppBundlePath(forExecutablePath: exePath) {
                let bundleID = runningApps[pid]?.bundleIdentifier ?? Bundle(path: appPath)?.bundleIdentifier
                let appName = URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
                if !appName.isEmpty {
                    return ProcessMeta(name: appName, bundleID: bundleID)
                }
            }
            let exeName = URL(fileURLWithPath: exePath).lastPathComponent
            if !exeName.isEmpty {
                return ProcessMeta(name: exeName, bundleID: runningApps[pid]?.bundleIdentifier)
            }
        }

        var nameBuffer = [CChar](repeating: 0, count: 64)
        let nameLen = nameBuffer.withUnsafeMutableBytes { buf in
            proc_name(pid, buf.baseAddress, UInt32(buf.count))
        }
        if nameLen > 0 {
            let rawName = String(cString: nameBuffer).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rawName.isEmpty {
                return ProcessMeta(name: rawName, bundleID: runningApps[pid]?.bundleIdentifier)
            }
        }

        return ProcessMeta(name: "PID \(pid)", bundleID: runningApps[pid]?.bundleIdentifier)
    }

    private static func formatIPv4(_ addr: inout in_addr) -> String {
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &addr, &buffer, socklen_t(buffer.count)) != nil else {
            return "0.0.0.0"
        }
        return String(cString: buffer)
    }

    private static func formatIPv6(_ addr: inout in6_addr) -> String {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &addr, &buffer, socklen_t(buffer.count)) != nil else {
            return "::"
        }
        return String(cString: buffer)
    }
}
