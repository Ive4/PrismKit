// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import Network
import SystemConfiguration

struct AISessionNetworkInterface: Identifiable, Equatable, Hashable, Sendable {
    enum Kind: String, Equatable, Hashable, Sendable {
        case tailscale
        case lan
        case vpn
        case other
    }

    let name: String
    let displayName: String
    let ipv4: String
    let ipv4Addrs: [String]
    let broadcast: String?
    let kind: Kind
    let isUp: Bool
    let isTailscale: Bool
    let isLinkLocal: Bool
    let isUserspace: Bool

    init(
        name: String,
        displayName: String,
        ipv4: String,
        ipv4Addrs: [String],
        broadcast: String?,
        kind: Kind,
        isUp: Bool,
        isTailscale: Bool,
        isLinkLocal: Bool,
        isUserspace: Bool = false
    ) {
        self.name = name
        self.displayName = displayName
        self.ipv4 = ipv4
        self.ipv4Addrs = ipv4Addrs
        self.broadcast = broadcast
        self.kind = kind
        self.isUp = isUp
        self.isTailscale = isTailscale
        self.isLinkLocal = isLinkLocal
        self.isUserspace = isUserspace
    }

    var id: String { name }
    var isVirtual: Bool { kind == .tailscale || kind == .vpn }
    var titleLabel: String {
        if isUserspace {
            return (!displayName.isEmpty && displayName != name) ? "Tailscale · \(displayName)" : "Tailscale"
        }
        if !displayName.isEmpty && displayName != name && !isTailscale {
            return "\(displayName) · \(name)"
        }
        return name
    }
}

struct RawAISessionNetworkInterface: Equatable, Sendable {
    let name: String
    let displayName: String
    let isUp: Bool
    let isLoopback: Bool
    let ipv4Addrs: [String]
    let broadcast: String?

    init(
        name: String,
        displayName: String = "",
        isUp: Bool,
        isLoopback: Bool = false,
        ipv4Addrs: [String],
        broadcast: String? = nil
    ) {
        self.name = name
        self.displayName = displayName
        self.isUp = isUp
        self.isLoopback = isLoopback
        self.ipv4Addrs = ipv4Addrs
        self.broadcast = broadcast
    }
}

enum AISessionInterfaceBindError: LocalizedError, Equatable, Sendable {
    case notFound(String)
    case interfaceDown(String)
    case linkLocalOnly(String, String)

    var errorDescription: String? {
        switch self {
        case .notFound(let name):
            return L("已绑定的网卡“%@”当前不可用，请检查网络连接或切换为自动", name)
        case .interfaceDown(let name):
            return L("网卡“%@”当前未启用，请检查网络连接或切换为自动", name)
        case .linkLocalOnly(let name, let ip):
            return L("网卡“%@”仅有链路本地地址 %@（169.254.x.x），请检查 Tailscale 或 DHCP 是否已连接", name, ip)
        }
    }
}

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
    private var boundInterface: String?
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

    func start(workerPort: Int, localNodeID: String, bindInterface: String = "") {
        queue.async { [weak self] in
            guard let self else { return }
            let trimmed = bindInterface.trimmingCharacters(in: .whitespacesAndNewlines)
            let newBound: String? = trimmed.isEmpty ? nil : trimmed
            self.workerPort = workerPort
            self.localNodeID = localNodeID
            if self.running {
                if self.boundInterface != newBound {
                    self.stopLocked(clearPeers: true)
                    self.boundInterface = newBound
                    self.running = true
                    self.startBonjourBrowser()
                    self.startUDPSocket()
                    self.startTimers()
                    self.sendUDPProbeNow()
                    self.runTailscaleProbe()
                } else {
                    self.sendUDPProbeNow()
                    self.runTailscaleProbe()
                }
                return
            }
            self.boundInterface = newBound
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
            self.stopLocked(clearPeers: true)
            self.boundInterface = nil
        }
    }

    private func stopLocked(clearPeers: Bool) {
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
        if clearPeers {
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

    static func parseTailscaleHealth(
        data: Data,
        statusCode: Int,
        peer: TailscaleDiscoveredPeer,
        localNodeID: String,
        now: Date = Date()
    ) -> DiscoveredSessionNode? {
        guard statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (obj["ok"] as? Bool) == true,
              let nodeID = obj["node_id"] as? String,
              !nodeID.isEmpty,
              nodeID != localNodeID else {
            return nil
        }
        let rawName = (obj["node_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nodeName = (rawName?.isEmpty == false) ? rawName! : peer.hostName
        let rawPlatform = (obj["platform"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let platform = ((rawPlatform?.isEmpty == false) ? rawPlatform! : peer.os).lowercased()
        return DiscoveredSessionNode(
            id: nodeID,
            nodeID: nodeID,
            nodeName: nodeName,
            platform: platform,
            hostPort: peer.suggestedHostPort,
            fingerprint: (obj["fp"] as? String)?.lowercased(),
            source: .tailscale,
            pairingOpen: (obj["pairing_open"] as? Bool) ?? false,
            allowLAN: false,
            online: true,
            lastSeen: now
        )
    }

    private func sortedPeersLocked() -> [DiscoveredSessionNode] {
        peers.values.sorted { a, b in
            if a.pairingOpen != b.pairingOpen { return a.pairingOpen && !b.pairingOpen }
            if a.online != b.online { return a.online && !b.online }
            return a.nodeName.localizedCaseInsensitiveCompare(b.nodeName) == .orderedAscending
        }
    }

    private func pruneStalePeersLocked(now: Date = Date(), emitIfChanged: Bool = true) {
        let cutoff = now.addingTimeInterval(-35)
        let beforeCount = peers.count
        peers = peers.filter { $0.value.lastSeen >= cutoff }
        if emitIfChanged && peers.count != beforeCount {
            onUpdate(sortedPeersLocked())
        }
    }

    private func upsertAndEmit(_ node: DiscoveredSessionNode) {
        guard running else { return }
        Self.mergeNode(node, into: &peers)
        pruneStalePeersLocked(emitIfChanged: false)
        onUpdate(sortedPeersLocked())
    }

    // MARK: - Bonjour Browser

    private func startBonjourBrowser() {
        if let bound = boundInterface {
            switch Self.resolveInterface(named: bound) {
            case .success(let iface):
                guard let iface, !iface.isVirtual else { return }
            case .failure:
                return
            }
        }
        let params = NWParameters()
        params.includePeerToPeer = false
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: Self.bonjourServiceType,
            domain: "local."
        )
        let browser = NWBrowser(for: descriptor, using: params)
        browser.browseResultsChangedHandler = { [weak self] results, changes in
            guard let self, self.running else { return }
            var removedAny = false
            for change in changes {
                if case .removed(let old) = change,
                   case .bonjour(let txt) = old.metadata,
                   let nodeID = txt["id"], !nodeID.isEmpty,
                   self.peers[nodeID]?.source == .bonjour {
                    self.peers.removeValue(forKey: nodeID)
                    self.resolvedBonjourHosts.removeValue(forKey: nodeID)
                    self.probingBonjourIDs.remove(nodeID)
                    removedAny = true
                }
            }
            if removedAny {
                self.onUpdate(self.sortedPeersLocked())
            }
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

        if let bound = boundInterface {
            if case .success(let iface) = Self.resolveInterface(named: bound), iface?.isUserspace == true {
                close(fd)
                return
            }
            var ifIndex = if_nametoindex(bound)
            guard ifIndex != 0 else {
                Log.sync.warning("AI Session discovery bound interface \(bound, privacy: .public) does not exist")
                close(fd)
                return
            }
            if setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &ifIndex, socklen_t(MemoryLayout<UInt32>.size)) != 0 {
                Log.sync.warning("AI Session discovery IP_BOUND_IF failed for \(bound, privacy: .public): errno=\(errno)")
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
            self?.pruneStalePeersLocked()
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
        for targetIP in Self.ipv4BroadcastTargets(boundInterface: boundInterface) {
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
        if let bound = boundInterface {
            switch Self.resolveInterface(named: bound) {
            case .success(let iface):
                guard let iface, iface.isTailscale && !iface.isLinkLocal else { return }
            case .failure:
                return
            }
        }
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
                        guard let url = URL(string: "http://\(peer.suggestedHostPort)/v1/health"),
                              let (data, resp) = try? await probeSession.data(from: url),
                              let http = resp as? HTTPURLResponse else {
                            return nil
                        }
                        return Self.parseTailscaleHealth(
                            data: data,
                            statusCode: http.statusCode,
                            peer: peer,
                            localNodeID: myID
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
            guard !Task.isCancelled else { return }
            self.queue.async { [weak self] in
                guard let self, self.running else { return }
                self.pruneStalePeersLocked()
            }
        }
    }

    // MARK: - Helpers

    // MARK: - Network Interface Enumeration & Classification (PrismNode Parity)

    private static let vpnNameKeywords: [String] = [
        "wg", "utun", "tun", "tap", "clash", "mihomo",
        "zerotier", "wireguard", "easytier", "headscale",
        "sing-box", "v2ray", "zt",
    ]

    private static func isIgnoredSystemInterface(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasPrefix("awdl")
            || lower.hasPrefix("llw")
            || lower.hasPrefix("anpi")
            || lower.hasPrefix("ap")
    }

    private static func localizedInterfaceNames() -> [String: String] {
        var result: [String: String] = [:]
        let cfArray = SCNetworkInterfaceCopyAll() as NSArray
        for ref in cfArray {
            let cf = ref as CFTypeRef
            guard CFGetTypeID(cf) == SCNetworkInterfaceGetTypeID() else { continue }
            let iface = unsafeBitCast(cf, to: SCNetworkInterface.self)
            guard let bsd = SCNetworkInterfaceGetBSDName(iface) as String?, !bsd.isEmpty else { continue }
            if let localized = (SCNetworkInterfaceGetLocalizedDisplayName(iface) as String?)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !localized.isEmpty {
                result[bsd] = localized
            }
        }
        return result
    }

    private static let userspaceTailscaleCache = Locked<(interfaces: [AISessionNetworkInterface], updatedAt: Date)?>(nil)

    static func tailscaleCLICandidates() -> [String] {
        let candidates = [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale",
        ]
        return candidates.filter { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func cachedUserspaceTailscaleInterfaces() -> [AISessionNetworkInterface] {
        userspaceTailscaleCache.withLock { $0?.interfaces ?? [] }
    }

    static func parseTailscaleStatusJSON(_ data: Data) -> [AISessionNetworkInterface] {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return []
        }
        let backendState = ((json["BackendState"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isUp = backendState.lowercased() == "running"
        let selfObj = json["Self"] as? [String: Any]

        var rawIPs: [String] = []
        if let topIPs = json["TailscaleIPs"] as? [String] {
            rawIPs.append(contentsOf: topIPs)
        }
        if let selfIPs = selfObj?["TailscaleIPs"] as? [String] {
            rawIPs.append(contentsOf: selfIPs)
        }
        var seen = Set<String>()
        let ipv4List = rawIPs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { isTailscaleIP($0) && seen.insert($0).inserted }
        guard !ipv4List.isEmpty else { return [] }

        let currentTailnet = ((json["CurrentTailnet"] as? [String: Any])?["Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let selfTailnet = (selfObj?["TailnetName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let tailnetName = !currentTailnet.isEmpty ? currentTailnet : selfTailnet

        return ipv4List.enumerated().map { idx, ip in
            let ifaceName = ipv4List.count == 1 ? "tailscale" : "tailscale-\(idx + 1)"
            return AISessionNetworkInterface(
                name: ifaceName,
                displayName: tailnetName,
                ipv4: ip,
                ipv4Addrs: ipv4List,
                broadcast: nil,
                kind: .tailscale,
                isUp: isUp,
                isTailscale: true,
                isLinkLocal: false,
                isUserspace: true
            )
        }
    }

    static func runTailscaleStatusJSON(executable: String, timeoutSeconds: TimeInterval = 1.5) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["status", "--json"]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }

        let readDone = DispatchSemaphore(value: 0)
        var data = Data()
        DispatchQueue.global(qos: .utility).async {
            data = stdout.fileHandleForReading.readDataToEndOfFile()
            readDone.signal()
        }

        if finished.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            process.terminate()
            _ = readDone.wait(timeout: .now() + 0.5)
            return nil
        }
        _ = readDone.wait(timeout: .now() + 0.8)
        return data.isEmpty ? nil : data
    }

    static func detectUserspaceTailscaleInterfaces(forceRefresh: Bool = false) -> [AISessionNetworkInterface] {
        if !forceRefresh, let cached = userspaceTailscaleCache.withLock({ $0 }),
           Date().timeIntervalSince(cached.updatedAt) < 5.0 {
            return cached.interfaces
        }

        var collected: [AISessionNetworkInterface] = []
        var seenIPs = Set<String>()
        for executable in tailscaleCLICandidates() {
            guard let data = runTailscaleStatusJSON(executable: executable) else { continue }
            let parsed = parseTailscaleStatusJSON(data)
            for item in parsed {
                if let existingIdx = collected.firstIndex(where: { $0.ipv4 == item.ipv4 }) {
                    if !collected[existingIdx].isUp && item.isUp {
                        collected[existingIdx] = item
                    }
                    continue
                }
                if seenIPs.insert(item.ipv4).inserted {
                    collected.append(item)
                }
            }
            if collected.contains(where: { $0.isUp }) {
                break
            }
        }
        collected.sort { lhs, rhs in
            if lhs.isUp != rhs.isUp { return lhs.isUp && !rhs.isUp }
            return lhs.ipv4 < rhs.ipv4
        }
        if collected.count > 1 {
            collected = collected.enumerated().map { idx, item in
                AISessionNetworkInterface(
                    name: "tailscale-\(idx + 1)",
                    displayName: item.displayName,
                    ipv4: item.ipv4,
                    ipv4Addrs: item.ipv4Addrs,
                    broadcast: nil,
                    kind: .tailscale,
                    isUp: item.isUp,
                    isTailscale: true,
                    isLinkLocal: false,
                    isUserspace: true
                )
            }
        }
        userspaceTailscaleCache.set((collected, Date()))
        return collected
    }

    static func mergeUserspaceTailscaleInterfaces(
        kernel: [AISessionNetworkInterface],
        userspace: [AISessionNetworkInterface]
    ) -> [AISessionNetworkInterface] {
        let kernelIPs = Set(kernel.flatMap { $0.ipv4Addrs + [$0.ipv4] })
        let extras = userspace.filter { !kernelIPs.contains($0.ipv4) }
        return (kernel + extras).sorted { lhs, rhs in
            let lRank = interfaceSortRank(lhs)
            let rRank = interfaceSortRank(rhs)
            if lRank != rRank { return lRank < rRank }
            let lLower = lhs.name.lowercased()
            let rLower = rhs.name.lowercased()
            if lLower != rLower { return lLower < rLower }
            return lhs.name < rhs.name
        }
    }

    static func availableNetworkInterfaces(
        includeUserspaceTailscale: Bool = true,
        forceRefreshCLI: Bool = false
    ) -> [AISessionNetworkInterface] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else {
            return includeUserspaceTailscale ? detectUserspaceTailscaleInterfaces(forceRefresh: forceRefreshCLI) : []
        }
        defer { freeifaddrs(first) }

        let displayNames = localizedInterfaceNames()
        var order: [String] = []
        var grouped: [String: (isUp: Bool, isLoopback: Bool, addrs: [String], broadcast: String?)] = [:]

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }
            let name = String(cString: current.pointee.ifa_name)
            guard !isIgnoredSystemInterface(name) else { continue }
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard !isLoopback,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == sa_family_t(AF_INET) else {
                continue
            }

            var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &sin, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let ip = String(cString: buf)
            guard !ip.isEmpty, ip != "0.0.0.0", !ip.hasPrefix("127.") else { continue }

            var broadcast: String?
            if (flags & IFF_BROADCAST) != 0,
               let dst = current.pointee.ifa_dstaddr,
               dst.pointee.sa_family == sa_family_t(AF_INET) {
                var dstSin = dst.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var dstBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &dstSin, &dstBuf, socklen_t(INET_ADDRSTRLEN)) != nil {
                    let bcast = String(cString: dstBuf)
                    if !bcast.isEmpty && bcast != "0.0.0.0" {
                        broadcast = bcast
                    }
                }
            }

            if var entry = grouped[name] {
                entry.isUp = entry.isUp || isUp
                entry.addrs.append(ip)
                if entry.broadcast == nil { entry.broadcast = broadcast }
                grouped[name] = entry
            } else {
                order.append(name)
                grouped[name] = (isUp: isUp, isLoopback: isLoopback, addrs: [ip], broadcast: broadcast)
            }
        }

        let raws = order.compactMap { name -> RawAISessionNetworkInterface? in
            guard let entry = grouped[name] else { return nil }
            return RawAISessionNetworkInterface(
                name: name,
                displayName: displayNames[name] ?? "",
                isUp: entry.isUp,
                isLoopback: entry.isLoopback,
                ipv4Addrs: entry.addrs,
                broadcast: entry.broadcast
            )
        }
        let kernel = classifyNetworkInterfaces(raws)
        guard includeUserspaceTailscale else { return kernel }
        let userspace = detectUserspaceTailscaleInterfaces(forceRefresh: forceRefreshCLI)
        return mergeUserspaceTailscaleInterfaces(kernel: kernel, userspace: userspace)
    }

    static func classifyNetworkInterfaces(_ raws: [RawAISessionNetworkInterface]) -> [AISessionNetworkInterface] {
        var out: [AISessionNetworkInterface] = []
        for raw in raws {
            guard !raw.isLoopback, !raw.ipv4Addrs.isEmpty else { continue }
            var seen = Set<String>()
            var unique: [String] = []
            for addr in raw.ipv4Addrs {
                let trimmed = addr.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, ipv4Octets(trimmed) != nil else { continue }
                if seen.insert(trimmed).inserted {
                    unique.append(trimmed)
                }
            }
            guard let primary = pickPrimaryIPv4(unique) else { continue }
            let isLinkLocal = isLinkLocalIPv4(primary)
            let lowerName = raw.name.lowercased()
            let isTailscale = isTailscaleIP(primary) || lowerName.contains("tailscale")
            let isVPNName = vpnNameKeywords.contains { lowerName.contains($0) }

            let kind: AISessionNetworkInterface.Kind
            if isTailscale {
                kind = .tailscale
            } else if isRFC1918IPv4(primary) && !isVPNName {
                kind = .lan
            } else if isVPNName || isBenchmarkIPv4(primary) {
                kind = .vpn
            } else {
                kind = .other
            }

            out.append(AISessionNetworkInterface(
                name: raw.name,
                displayName: raw.displayName,
                ipv4: primary,
                ipv4Addrs: unique,
                broadcast: raw.broadcast,
                kind: kind,
                isUp: raw.isUp,
                isTailscale: isTailscale,
                isLinkLocal: isLinkLocal
            ))
        }

        return out.sorted { lhs, rhs in
            let lRank = interfaceSortRank(lhs)
            let rRank = interfaceSortRank(rhs)
            if lRank != rRank { return lRank < rRank }
            let lLower = lhs.name.lowercased()
            let rLower = rhs.name.lowercased()
            if lLower != rLower { return lLower < rLower }
            return lhs.name < rhs.name
        }
    }

    private static func pickPrimaryIPv4(_ addrs: [String]) -> String? {
        var first: String?
        var nonLinkLocal: String?
        for ip in addrs {
            if first == nil { first = ip }
            if isTailscaleIP(ip) { return ip }
            if nonLinkLocal == nil && !isLinkLocalIPv4(ip) {
                nonLinkLocal = ip
            }
        }
        return nonLinkLocal ?? first
    }

    private static func interfaceSortRank(_ info: AISessionNetworkInterface) -> Int {
        if info.isUp && !info.isLinkLocal {
            if info.isTailscale { return 0 }
            if info.kind == .vpn { return 1 }
            if info.kind == .lan { return 2 }
        }
        return 3
    }

    private static func ipv4Octets(_ ip: String) -> [Int]? {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return nil }
        return parts
    }

    static func isLinkLocalIPv4(_ ip: String) -> Bool {
        guard let p = ipv4Octets(ip) else { return false }
        return p[0] == 169 && p[1] == 254
    }

    static func isBenchmarkIPv4(_ ip: String) -> Bool {
        guard let p = ipv4Octets(ip) else { return false }
        return p[0] == 198 && (p[1] == 18 || p[1] == 19)
    }

    static func isRFC1918IPv4(_ ip: String) -> Bool {
        guard let p = ipv4Octets(ip) else { return false }
        return p[0] == 10 || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 192 && p[1] == 168)
    }

    static func resolveInterface(
        named name: String,
        in interfaces: [AISessionNetworkInterface]? = nil
    ) -> Result<AISessionNetworkInterface?, AISessionInterfaceBindError> {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .success(nil) }
        let list = interfaces ?? availableNetworkInterfaces()
        let matched = list.first(where: { $0.name == trimmed })
            ?? list.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame })
        guard let matched else {
            return .failure(.notFound(trimmed))
        }
        guard matched.isUp else {
            return .failure(.interfaceDown(matched.name))
        }
        guard !matched.isLinkLocal else {
            return .failure(.linkLocalOnly(matched.name, matched.ipv4))
        }
        return .success(matched)
    }

    static func ipv4BroadcastTargets(
        from interfaces: [AISessionNetworkInterface],
        boundInterface: String?
    ) -> [String] {
        let trimmed = boundInterface?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            guard case .success(let iface) = resolveInterface(named: trimmed, in: interfaces),
                  let iface,
                  let bcast = iface.broadcast, !bcast.isEmpty else {
                return []
            }
            return [bcast]
        }
        var targets: Set<String> = ["255.255.255.255"]
        for iface in interfaces where iface.isUp && !iface.isLinkLocal && !iface.isVirtual {
            if let bcast = iface.broadcast, !bcast.isEmpty {
                targets.insert(bcast)
            }
        }
        return Array(targets)
    }

    static func ipv4BroadcastTargets(boundInterface: String? = nil) -> [String] {
        let trimmed = boundInterface?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            return ipv4BroadcastTargets(from: availableNetworkInterfaces(), boundInterface: trimmed)
        }
        return ipv4BroadcastTargets(from: availableNetworkInterfaces(), boundInterface: nil)
    }

    static func isTailscaleIP(_ ip: String) -> Bool {
        guard let parts = ipv4Octets(ip) else { return false }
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
    private var boundInterface: String?
    private var udpPort: UInt16 = AISessionDiscovery.udpDiscoveryPort
    private var running = false

    deinit {
        stop()
    }

    func start(
        udpPort: UInt16 = AISessionDiscovery.udpDiscoveryPort,
        bindInterface: String? = nil,
        provider: @escaping () -> AISessionDiscoveryBeaconPacket?
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let trimmed = bindInterface?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let newBound: String? = trimmed.isEmpty ? nil : trimmed
            self.provider = provider
            self.udpPort = udpPort
            if self.running {
                if self.boundInterface == newBound {
                    return
                }
                self.stopLocked(clearProvider: false)
            }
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
            if let bound = newBound {
                if case .success(let iface) = AISessionDiscovery.resolveInterface(named: bound), iface?.isUserspace == true {
                    close(sock)
                    return
                }
                var ifIndex = if_nametoindex(bound)
                guard ifIndex != 0 else {
                    Log.sync.warning("AI Session beacon bound interface \(bound, privacy: .public) does not exist")
                    close(sock)
                    return
                }
                if setsockopt(sock, IPPROTO_IP, IP_BOUND_IF, &ifIndex, socklen_t(MemoryLayout<UInt32>.size)) != 0 {
                    Log.sync.warning("AI Session beacon IP_BOUND_IF failed for \(bound, privacy: .public): errno=\(errno)")
                }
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
            self.boundInterface = newBound
            self.running = true
        }
    }

    func triggerBroadcast() {
        queue.async { [weak self] in
            guard let self else { return }
            self.broadcastBeacon(udpPort: self.udpPort)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopLocked(clearProvider: true)
        }
    }

    private func stopLocked(clearProvider: Bool) {
        guard self.running else {
            if clearProvider {
                self.provider = nil
                self.boundInterface = nil
            }
            return
        }
        self.running = false
        self.readSource?.cancel()
        self.readSource = nil
        self.timer?.cancel()
        self.timer = nil
        if self.fd >= 0 {
            close(self.fd)
            self.fd = -1
        }
        self.boundInterface = nil
        if clearProvider {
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
        for targetIP in AISessionDiscovery.ipv4BroadcastTargets(boundInterface: boundInterface) {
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
