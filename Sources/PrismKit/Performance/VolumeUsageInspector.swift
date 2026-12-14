// SPDX-License-Identifier: MIT

import Darwin
import Foundation

/// 正在占用外接卷（导致无法安全推出）的进程信息。
struct VolumeBlockerProcess: Equatable, Identifiable {
    let id: pid_t
    let pid: pid_t
    let name: String
    let bundleID: String?
    let samplePath: String

    init(
        id: pid_t? = nil,
        pid: pid_t,
        name: String,
        bundleID: String?,
        samplePath: String
    ) {
        self.id = id ?? pid
        self.pid = pid
        self.name = name
        self.bundleID = bundleID
        self.samplePath = samplePath
    }
}

/// 通过 Darwin `libproc` 检测当前用户有哪些进程的工作目录或打开文件位于指定挂载卷上。
enum VolumeUsageInspector {
    /// 判断给定路径是否属于目标挂载卷（按 `/` 边界匹配，避免 `/Volumes/Disk2` 误匹配 `/Volumes/Disk`）。
    static func pathBelongsToVolume(_ path: String, mountPath: String) -> Bool {
        let normalizedFile = normalizedPath(path)
        let normalizedMount = normalizedPath(mountPath)
        guard !normalizedFile.isEmpty, !normalizedMount.isEmpty else { return false }
        if normalizedMount == "/" {
            return normalizedFile.hasPrefix("/")
        }
        if normalizedFile == normalizedMount {
            return true
        }
        return normalizedFile.hasPrefix(normalizedMount + "/")
    }

    static func blockers(
        forVolumeAt mountURL: URL,
        runningApps: [pid_t: RunningAppMeta] = [:],
        currentPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> [VolumeBlockerProcess] {
        let mountPath = normalizedPath(mountURL.path)
        guard !mountPath.isEmpty, mountPath != "/" else { return [] }

        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else { return [] }

        var pids = [pid_t](repeating: 0, count: Int(estimatedCount) + 64)
        let bufferBytes = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let actualCount = pids.withUnsafeMutableBytes { raw in
            proc_listallpids(raw.baseAddress, bufferBytes)
        }
        guard actualCount > 0 else { return [] }

        let count = min(Int(actualCount), pids.count)
        let currentUID = getuid()
        let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let vpiSize = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        let fdStride = MemoryLayout<proc_fdinfo>.stride
        let vfdSize = Int32(MemoryLayout<vnode_fdinfowithpath>.stride)

        var blockers: [VolumeBlockerProcess] = []
        var seenPIDs: Set<pid_t> = []

        for index in 0..<count {
            let pid = pids[index]
            guard pid > 1, pid != currentPID, !seenPIDs.contains(pid) else { continue }

            var bsd = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize else { continue }
            guard bsd.pbi_uid == currentUID else { continue }

            var matchedPath: String?

            // 先检查当前工作目录（例如终端停留在该磁盘目录）
            var vpi = proc_vnodepathinfo()
            if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vpi, vpiSize) == vpiSize {
                let cwd = stringFromCStringTuple(&vpi.pvi_cdir.vip_path)
                if pathBelongsToVolume(cwd, mountPath: mountPath) {
                    matchedPath = cwd
                }
            }

            // 再检查打开的 vnode 文件描述符
            if matchedPath == nil {
                let fdBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
                if fdBytes > 0 {
                    let fdCapacity = Int(fdBytes) / fdStride + 16
                    var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: fdCapacity)
                    let actualFDBytes = fds.withUnsafeMutableBytes { raw in
                        proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw.baseAddress, Int32(fdCapacity * fdStride))
                    }
                    if actualFDBytes > 0 {
                        let fdCount = min(fdCapacity, Int(actualFDBytes) / fdStride)
                        for fdIndex in 0..<fdCount {
                            let fd = fds[fdIndex]
                            guard fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { continue }
                            var vfd = vnode_fdinfowithpath()
                            if proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &vfd, vfdSize) == vfdSize {
                                let fdPath = stringFromCStringTuple(&vfd.pvip.vip_path)
                                if pathBelongsToVolume(fdPath, mountPath: mountPath) {
                                    matchedPath = fdPath
                                    break
                                }
                            }
                        }
                    }
                }
            }

            guard let samplePath = matchedPath else { continue }
            seenPIDs.insert(pid)

            let meta = resolveProcessMeta(pid: pid, bsd: &bsd, runningApps: runningApps)
            blockers.append(VolumeBlockerProcess(
                pid: pid,
                name: meta.name,
                bundleID: meta.bundleID,
                samplePath: samplePath
            ))
        }

        return blockers.sorted { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.pid < rhs.pid
        }
    }

    private static func normalizedPath(_ raw: String) -> String {
        var result = raw
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func stringFromCStringTuple<T>(_ tuple: inout T) -> String {
        withUnsafeBytes(of: &tuple) { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let len = bytes.firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes.prefix(len), as: UTF8.self)
        }
    }

    private static func resolveProcessMeta(
        pid: pid_t,
        bsd: inout proc_bsdinfo,
        runningApps: [pid_t: RunningAppMeta]
    ) -> (name: String, bundleID: String?) {
        if let app = runningApps[pid], !app.localizedName.isEmpty {
            return (app.localizedName, app.bundleIdentifier)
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
                    return (appName, bundleID)
                }
            }
            let exeName = URL(fileURLWithPath: exePath).lastPathComponent
            if !exeName.isEmpty {
                return (exeName, runningApps[pid]?.bundleIdentifier)
            }
        }

        let procName = stringFromCStringTuple(&bsd.pbi_name).trimmingCharacters(in: .whitespacesAndNewlines)
        if !procName.isEmpty {
            return (procName, runningApps[pid]?.bundleIdentifier)
        }

        let comm = stringFromCStringTuple(&bsd.pbi_comm).trimmingCharacters(in: .whitespacesAndNewlines)
        if !comm.isEmpty {
            return (comm, runningApps[pid]?.bundleIdentifier)
        }

        return ("PID \(pid)", runningApps[pid]?.bundleIdentifier)
    }
}
