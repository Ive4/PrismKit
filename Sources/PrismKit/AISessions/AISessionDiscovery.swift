// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import Network

struct AISessionDiscoveryBeaconPacket: Codable, Equatable, Sendable {
    var proto: Int
    var type: String
    var nodeID: String
    var nodeName: String
    var platform: String
    var port: Int
    var fp: String
    var tailscaleIP: String?
    var allowLAN: Bool
    var pairingOpen: Bool

    enum CodingKeys: String, CodingKey {
        case proto
        case type
        case nodeID = "node_id"
        case nodeName = "node_name"
        case platform
        case port
        case fp
        case tailscaleIP = "tailscale_ip"
        case allowLAN = "allow_lan"
        case pairingOpen = "pairing_open"
    }
}

/// Bluetooth-style opt-in service discovery for PrismNode workers.
/// Performs ZERO network activity when stopped; fully releases sockets,
/// timers, and NWBrowser immediately when `stop()` is called.
final class AISessionDiscovery: @unchecked Sendable {
    static let bonjourServiceType = "_prism-node._tcp"
    static let udpDiscoveryPort: UInt16 = 37226
    static let beaconType = "prism-node-beacon"
    static let probeType = "prism-node-probe"

    private let queue = DispatchQueue(label: "io.github.lingcore.winshun.aisessions.discovery", qos: .utility)
    private let onUpdate: ([DiscoveredSessionNode]) -> Void
    private let udpPort: UInt16

    private var running = false
    private var workerPort: Int = AISessionConfig.defaultWorkerPort
    private var localNodeID: String = ""
    private var browser: NWBrowser?
    private var udpFD: Int32 = -1
    private var udpReadSource: DispatchSourceRead?
    private var probeTimer: DispatchSourceTimer?
    private var tailscaleTimer: DispatchSourceTimer?
    private var tailscaleTask: Task<Void, Never>?
    private var peers: [String: DiscoveredSessionNode] = [:]
    private var probingBonjourIDs: Set<String> = []
    private var resolvedBonjourHosts: [String: (host: String, updatedAt: Date)] = [:]

    init(
        udpPort: UInt16 = AISessionDiscovery.udpDiscoveryPort,
        onUpdate: @escaping ([DiscoveredSessionNode]) -> Void
    ) {
        self.udpPort = udpPort
        self.onUpdate = onUpdate
    }

    deinit {
        stop()
    }

    var isRunning: Bool {
        queue.sync { running }
    }

    func start(workerPort: Int, localNodeID: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.workerPort = workerPort
            self.localNodeID = localNodeID
            guard !self.running else {
                self.sendUDPProbeNow()
                self.runTailscaleProbe()
                return
            }
            self.running = true
            self.peers.removeAll()
            self.startBonjourBrowser()
            self.startUDPSocket()
            self.startTimers()
            self.sendUDPProbeNow()
            self.runTailscaleProbe()
        }
    }

    func triggerRescan() {
        queue.async { [weak self] in
            guard let self, self.running else { return }
            self.sendUDPProbeNow()
            self.runTailscaleProbe()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.running = false
            self.browser?.cancel()
            self.browser = nil
            self.probeTimer?.cancel()
            self.probeTimer = nil
            self.tailscaleTimer?.cancel()
            self.tailscaleTimer = nil
            self.tailscaleTask?.cancel()
            self.tailscaleTask = nil
            self.udpReadSource?.cancel()
            self.udpReadSource = nil
            if self.udpFD >= 0 {
                close(self.udpFD)
                self.udpFD = -1
            }
            self.probingBonjourIDs.removeAll()
            self.resolvedBonjourHosts.removeAll()
            self.peers.removeAll()
        }
    }

    // MARK: - Beacon Parsing & Dedup (Testable)

    static func parseBeacon(
        data: Data,
        senderIP: String,
        localNodeID: String,
        now: Date = Date()
    ) -> DiscoveredSessionNode? {
        guard let pkt = try? JSONDecoder().decode(AISessionDiscoveryBeaconPacket.self, from: data),
              pkt.type == beaconType,
              !pkt.nodeID.isEmpty,
              pkt.nodeID != localNodeID,
              pkt.port > 0, pkt.port <= 65535 else {
            return nil
        }
        let host: String
        let source: AISessionDiscoverySource
        if !pkt.allowLAN, let ts = pkt.tailscaleIP, !ts.isEmpty {
            host = ts
            source = .tailscale
        } else if !senderIP.isEmpty {
            host = senderIP
            source = isTailscaleIP(senderIP) ? .tailscale : .lan
        } else if let ts = pkt.tailscaleIP, !ts.isEmpty {
            host = ts
            source = .tailscale
        } else {
            return nil
        }
        return DiscoveredSessionNode(
            id: pkt.nodeID,
            nodeID: pkt.nodeID,
            nodeName: pkt.nodeName.isEmpty ? pkt.nodeID : pkt.nodeName,
            platform: pkt.platform.isEmpty ? "unknown" : pkt.platform.lowercased(),
            hostPort: "\(host):\(pkt.port)",
            fingerprint: pkt.fp.isEmpty ? nil : pkt.fp.lowercased(),
            source: source,
            pairingOpen: pkt.pairingOpen,
            allowLAN: pkt.allowLAN,
            online: true,
            lastSeen: now
        )
    }

    static func mergeNode(_ incoming: DiscoveredSessionNode, into existing: inout [String: DiscoveredSessionNode]) {
        // Deduplicate by nodeID when available, otherwise by hostPort.
        let key: String
        if let nid = incoming.nodeID, !nid.isEmpty {
            key = nid
            // Remove any earlier fallback entry that only knew hostPort.
            if let old = existing[incoming.hostPort], old.nodeID == nil {
                existing.removeValue(forKey: incoming.hostPort)
            }
        } else {
            if let matchedKey = existing.first(where: { $0.value.hostPort == incoming.hostPort })?.key {
                key = matchedKey
            } else {
                key = incoming.hostPort
            }
        }

        if let prev = existing[key] {
            var merged = incoming
            if merged.nodeID == nil { merged.nodeID = prev.nodeID }
            if merged.fingerprint == nil { merged.fingerprint = prev.fingerprint }
            merged.pairingOpen = incoming.pairingOpen || (prev.pairingOpen && incoming.source == .tailscale && !incoming.online)
            // Prefer Tailscale/LAN direct beacon over fallback metadata.
            if prev.source == .lan && incoming.source == .tailscale && prev.allowLAN {
                merged.allowLAN = true
            }
            existing[key] = merged
        } else {
            existing[key] = incoming
        }
    }

    private func upsertAndEmit(_ node: DiscoveredSessionNode) {
        guard running else { return }
        Self.mergeNode(node, into: &peers)
        let cutoff = Date().addingTimeInterval(-35)
        peers = peers.filter { $0.value.lastSeen >= cutoff }
        let sorted = peers.values.sorted { a, b in
            if a.pairingOpen != b.pairingOpen { return a.pairingOpen && !b.pairingOpen }
            if a.online != b.online { return a.online && !b.online }
            return a.nodeName.localizedCaseInsensitiveCompare(b.nodeName) == .orderedAscending
        }
        onUpdate(sorted)
    }

    // MARK: - Bonjour Browser

    private func startBonjourBrowser() {
        let params = NWParameters()
        params.includePeerToPeer = false
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: Self.bonjourServiceType,
            domain: "local."
        )
        let browser = NWBrowser(for: descriptor, using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, self.running else { return }
            for result in results {
                self.handleBonjourResult(result)
            }
        }
        browser.stateUpdateHandler = { state in
            if case .failed(let error) = state {
                Log.sync.error("AI Session Bonjour browse failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    private func handleBonjourResult(_ result: NWBrowser.Result) {
        guard case .bonjour(let txt) = result.metadata,
              let nodeID = txt["id"], !nodeID.isEmpty,
              nodeID != localNodeID,
              let portStr = txt["port"], let port = Int(portStr), port > 0, port <= 65535 else {
            return
        }
        let name = txt["name"] ?? nodeID
        let platform = (txt["os"] ?? "macos").lowercased()
        let fp = txt["fp"]?.lowercased()
        let pairingOpen = txt["pair"] == "1"
        let now = Date()

        if let cached = resolvedBonjourHosts[nodeID], now.timeIntervalSince(cached.updatedAt) < 15 {
            upsertAndEmit(DiscoveredSessionNode(
                id: nodeID,
                nodeID: nodeID,
                nodeName: name,
                platform: platform,
                hostPort: "\(cached.host):\(port)",
                fingerprint: fp,
                source: .bonjour,
                pairingOpen: pairingOpen,
                allowLAN: true,
                online: true,
                lastSeen: now
            ))
            return
        }
        guard !probingBonjourIDs.contains(nodeID) else { return }
        probingBonjourIDs.insert(nodeID)

        resolveEndpointHost(result.endpoint) { [weak self] host in
            guard let self else { return }
            self.probingBonjourIDs.remove(nodeID)
            guard self.running, let host, !host.isEmpty else { return }
            let seen = Date()
            self.resolvedBonjourHosts[nodeID] = (host, seen)
            self.upsertAndEmit(DiscoveredSessionNode(
                id: nodeID,
                nodeID: nodeID,
                nodeName: name,
                platform: platform,
                hostPort: "\(host):\(port)",
                fingerprint: fp,
                source: .bonjour,
                pairingOpen: pairingOpen,
                allowLAN: true,
                online: true,
                lastSeen: seen
            ))
        }
    }

    private func resolveEndpointHost(_ endpoint: NWEndpoint, completion: @escaping (String?) -> Void) {
        if let direct = Self.extractHost(from: endpoint) {
            completion(direct)
            return
        }
        let probe = NWConnection(to: endpoint, using: .tcp)
        var done = false
        let timer = DispatchSource.makeTimerSource(queue: queue)

        func finish(_ host: String?) {
            guard !done else { return }
            done = true
            timer.cancel()
            probe.stateUpdateHandler = nil
            probe.cancel()
            completion(host)
        }

        timer.schedule(deadline: .now() + 2.5)
        timer.setEventHandler { finish(nil) }
        timer.resume()

        probe.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if let remote = probe.currentPath?.remoteEndpoint {
                    finish(Self.extractHost(from: remote))
                } else {
                    finish(nil)
                }
            case .failed, .cancelled:
                finish(nil)
            default:
                break
            }
        }
        probe.start(queue: queue)
    }

    private static func extractHost(from endpoint: NWEndpoint) -> String? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        var raw = "\(host)"
        if let pct = raw.firstIndex(of: "%") {
            raw = String(raw[..<pct])
        }
        return raw.isEmpty ? nil : raw
    }

    // MARK: - UDP LAN Discovery

    private func startUDPSocket() {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            Log.sync.error("AI Session discovery: failed to create UDP socket")
            return
        }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        addr.sin_port = udpPort.bigEndian

        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if bound != 0 {
            // Fallback to ephemeral port so probes & unicast replies still work.
            addr.sin_port = 0
            _ = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in
            self?.drainUDPPackets()
        }
        src.resume()
        self.udpFD = fd
        self.udpReadSource = src
    }

    private func drainUDPPackets() {
        guard running, udpFD >= 0 else { return }
        var buf = [UInt8](repeating: 0, count: 2048)
        while true {
            var sender = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &sender) { ptr -> ssize_t in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    recvfrom(udpFD, &buf, buf.count, 0, sa, &senderLen)
                }
            }
            if n <= 0 { break }
            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var sinAddr = sender.sin_addr
            let senderIP = inet_ntop(AF_INET, &sinAddr, &ipBuf, socklen_t(ipBuf.count)).map { String(cString: $0) } ?? ""
            let data = Data(bytes: buf, count: n)
            if let node = Self.parseBeacon(data: data, senderIP: senderIP, localNodeID: localNodeID) {
                upsertAndEmit(node)
            }
        }
    }

    private func startTimers() {
        let pt = DispatchSource.makeTimerSource(queue: queue)
        pt.schedule(deadline: .now() + 6, repeating: 6, leeway: .seconds(1))
        pt.setEventHandler { [weak self] in
            self?.sendUDPProbeNow()
        }
        pt.resume()
        self.probeTimer = pt

        let tt = DispatchSource.makeTimerSource(queue: queue)
        tt.schedule(deadline: .now() + 12, repeating: 12, leeway: .seconds(2))
        tt.setEventHandler { [weak self] in
            self?.runTailscaleProbe()
        }
        tt.resume()
        self.tailscaleTimer = tt
    }

    private func sendUDPProbeNow() {
        guard running, udpFD >= 0 else { return }
        let payload = Data(#"{"proto":1,"type":"prism-node-probe"}"#.utf8)
        for targetIP in Self.ipv4BroadcastTargets() {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = udpPort.bigEndian
            guard inet_pton(AF_INET, targetIP, &addr.sin_addr) == 1 else { continue }
            payload.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        _ = sendto(udpFD, base, payload.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }

    // MARK: - Tailscale Probe

    private func runTailscaleProbe() {
        guard running else { return }
        let port = workerPort
        let myID = localNodeID
        tailscaleTask?.cancel()
        tailscaleTask = Task { [weak self] in
            let discovered = await AISessionNodeClient.discoverTailscalePeers(workerPort: port)
            guard !Task.isCancelled, let self else { return }

            let cfg = URLSessionConfiguration.ephemeral
            cfg.connectionProxyDictionary = [:]
            cfg.timeoutIntervalForRequest = 1.2
            cfg.timeoutIntervalForResource = 1.5
            let probeSession = URLSession(configuration: cfg)
            defer { probeSession.invalidateAndCancel() }

            await withTaskGroup(of: DiscoveredSessionNode?.self) { group in
                for peer in discovered.peers where peer.online {
                    group.addTask {
                        guard let url = URL(string: "http://\(peer.suggestedHostPort)/v1/health") else { return nil }
                        if let (data, resp) = try? await probeSession.data(from: url),
                           let http = resp as? HTTPURLResponse, http.statusCode == 200,
                           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                           let nodeID = obj["node_id"] as? String, !nodeID.isEmpty, nodeID != myID {
                            return DiscoveredSessionNode(
                                id: nodeID,
                                nodeID: nodeID,
                                nodeName: (obj["node_name"] as? String) ?? peer.hostName,
                                platform: ((obj["platform"] as? String) ?? peer.os).lowercased(),
                                hostPort: peer.suggestedHostPort,
                                fingerprint: (obj["fp"] as? String)?.lowercased(),
                                source: .tailscale,
                                pairingOpen: (obj["pairing_open"] as? Bool) ?? false,
                                allowLAN: false,
                                online: true,
                                lastSeen: Date()
                            )
                        }
                        return DiscoveredSessionNode(
                            id: peer.suggestedHostPort,
                            nodeID: nil,
                            nodeName: peer.hostName,
                            platform: peer.os,
                            hostPort: peer.suggestedHostPort,
                            fingerprint: nil,
                            source: .tailscale,
                            pairingOpen: false,
                            allowLAN: false,
                            online: true,
                            lastSeen: Date()
                        )
                    }
                }
                for await item in group {
                    guard !Task.isCancelled, let item else { continue }
                    self.queue.async { [weak self] in
                        self?.upsertAndEmit(item)
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    static func ipv4BroadcastTargets() -> [String] {
        var targets: Set<String> = ["255.255.255.255"]
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else {
            return Array(targets)
        }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0, (flags & IFF_BROADCAST) != 0,
                  let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  let mask = current.pointee.ifa_netmask, mask.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }
            let ipVal = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let maskVal = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            var bcast = in_addr(s_addr: ipVal | ~maskVal)
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            if let str = inet_ntop(AF_INET, &bcast, &buf, socklen_t(buf.count)).map({ String(cString: $0) }) {
                targets.insert(str)
            }
        }
        return Array(targets)
    }

    static func isTailscaleIP(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 100 && parts[1] >= 64 && parts[1] <= 127
    }
}

/// Responds to UDP discovery probes when macOS PrismKit runs in Worker Node mode.
final class AISessionUDPBeaconResponder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.github.lingcore.winshun.aisessions.beacon", qos: .utility)
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private var provider: (() -> AISessionDiscoveryBeaconPacket?)?
    private var running = false

    deinit {
        stop()
    }

    func start(udpPort: UInt16 = AISessionDiscovery.udpDiscoveryPort, provider: @escaping () -> AISessionDiscoveryBeaconPacket?) {
        queue.async { [weak self] in
            guard let self else { return }
            self.provider = provider
            guard !self.running else { return }
            let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard sock >= 0 else { return }
            var one: Int32 = 1
            setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(sock, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(sock, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_addr = in_addr(s_addr: INADDR_ANY)
            addr.sin_port = udpPort.bigEndian
            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard ok == 0 else {
                close(sock)
                return
            }
            let flags = fcntl(sock, F_GETFL, 0)
            if flags >= 0 { _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK) }

            let src = DispatchSource.makeReadSource(fileDescriptor: sock, queue: queue)
            src.setEventHandler { [weak self] in
                self?.handleIncoming(udpPort: udpPort)
            }
            src.resume()

            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 1, repeating: 12, leeway: .seconds(2))
            t.setEventHandler { [weak self] in
                self?.broadcastBeacon(udpPort: udpPort)
            }
            t.resume()

            self.fd = sock
            self.readSource = src
            self.timer = t
            self.running = true
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self, self.running else { return }
            self.running = false
            self.readSource?.cancel()
            self.readSource = nil
            self.timer?.cancel()
            self.timer = nil
            if self.fd >= 0 {
                close(self.fd)
                self.fd = -1
            }
            self.provider = nil
        }
    }

    private func handleIncoming(udpPort: UInt16) {
        guard running, fd >= 0 else { return }
        var buf = [UInt8](repeating: 0, count: 1024)
        while true {
            var sender = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &sender) { ptr -> ssize_t in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    recvfrom(fd, &buf, buf.count, 0, sa, &senderLen)
                }
            }
            if n <= 0 { break }
            let data = Data(bytes: buf, count: n)
            guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  (obj["type"] as? String) == AISessionDiscovery.probeType,
                  let pkt = provider?(),
                  let encoded = try? JSONEncoder().encode(pkt) else {
                continue
            }
            encoded.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                withUnsafePointer(to: &sender) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        _ = sendto(fd, base, encoded.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
        _ = udpPort
    }

    private func broadcastBeacon(udpPort: UInt16) {
        guard running, fd >= 0, let pkt = provider?(), let encoded = try? JSONEncoder().encode(pkt) else { return }
        for targetIP in AISessionDiscovery.ipv4BroadcastTargets() {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = udpPort.bigEndian
            guard inet_pton(AF_INET, targetIP, &addr.sin_addr) == 1 else { continue }
            encoded.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        _ = sendto(fd, base, encoded.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }
}
