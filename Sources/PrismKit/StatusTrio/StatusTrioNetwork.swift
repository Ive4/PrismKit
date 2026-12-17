// SPDX-License-Identifier: MIT

import AppKit
import CoreLocation
@preconcurrency import CoreWLAN
import Darwin
import Foundation
import Network
import SystemConfiguration

enum StatusTrioConnectionKind: Equatable {
    case wifi
    case ethernet
    case disconnected
    case wifiOff
}

enum LocationAccessState: Equatable {
    case notDetermined
    case authorized
    case denied
    case restricted

    var isAuthorized: Bool { self == .authorized }
}

struct StatusTrioWiFiNetwork: Identifiable, Equatable {
    let id: String
    let ssid: String
    let bssid: String?
    let rssi: Int
    let signalBars: Int
    let bandLabel: String?
    let isSecured: Bool
    let isCurrent: Bool
    let requiresPassword: Bool
}

struct StatusTrioNetworkState: Equatable {
    var connectionKind: StatusTrioConnectionKind = .disconnected
    var wifiPowerOn: Bool = true
    var wifiAvailable: Bool = true
    var ssid: String?
    var bssid: String?
    var rssi: Int = 0
    var signalBars: Int = 0
    var transmitRateMbps: Double?
    var bandLabel: String?
    var interfaceName: String?
    var ipv4Address: String?
    var locationStatus: LocationAccessState = .notDetermined
    var nearbyNetworks: [StatusTrioWiFiNetwork] = []
    var isScanning: Bool = false
    var isTogglingPower: Bool = false
    var connectingNetworkID: String?
    var lastError: String?
}

enum StatusTrioWiFiJoinResult: Equatable {
    case connected
    case needsPassword
    case failed(String)
}

/// 监听并控制 Wi-Fi 电源、链接指标、IPv4 与按需定位授权及附近网络扫描/连接（CoreWLAN 阻塞调用全在后台串行队列执行）。
@MainActor
final class StatusTrioNetworkController: NSObject, CWEventDelegate, CLLocationManagerDelegate {
    var onChange: ((StatusTrioNetworkState) -> Void)?
    private(set) var state = StatusTrioNetworkState()

    private let wifiQueue = DispatchQueue(label: "io.github.lingcore.winshun.statustrio.wifi", qos: .utility)
    private var locationManager: CLLocationManager?
    private var pathMonitor: NWPathMonitor?
    private var active = false
    private var eventsRegistered = false
    private var refreshToken: UInt64 = 0
    private var scanToken: UInt64 = 0
    private var cachedCWNetworks: [String: CWNetwork] = [:]

    // MARK: - Pure Helpers

    nonisolated static func signalBars(forRSSI rssi: Int, connected: Bool = true) -> Int {
        guard connected, rssi < 0 else { return 0 }
        if rssi >= -55 { return 3 }
        if rssi >= -68 { return 2 }
        if rssi >= -80 { return 1 }
        return 1
    }

    nonisolated static func bandLabel(for band: CWChannelBand) -> String? {
        switch band {
        case .band2GHz: "2.4 GHz"
        case .band5GHz: "5 GHz"
        case .band6GHz: "6 GHz"
        default: nil
        }
    }

    nonisolated static func deduplicateAndSort(
        _ raw: [StatusTrioWiFiNetwork],
        currentSSID: String?,
        currentBSSID: String?
    ) -> [StatusTrioWiFiNetwork] {
        var bestByKey: [String: StatusTrioWiFiNetwork] = [:]
        for item in raw {
            let trimmedSSID = item.ssid.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedSSID.isEmpty else { continue }
            let isCur = item.isCurrent
                || (currentSSID != nil && trimmedSSID == currentSSID)
                || (currentBSSID != nil && item.bssid != nil && item.bssid?.caseInsensitiveCompare(currentBSSID!) == .orderedSame)
            let normalized = StatusTrioWiFiNetwork(
                id: trimmedSSID,
                ssid: trimmedSSID,
                bssid: item.bssid,
                rssi: item.rssi,
                signalBars: item.signalBars,
                bandLabel: item.bandLabel,
                isSecured: item.isSecured,
                isCurrent: isCur,
                requiresPassword: item.requiresPassword
            )
            if let existing = bestByKey[trimmedSSID] {
                if (normalized.isCurrent && !existing.isCurrent)
                    || (normalized.isCurrent == existing.isCurrent && normalized.rssi > existing.rssi) {
                    bestByKey[trimmedSSID] = normalized
                }
            } else {
                bestByKey[trimmedSSID] = normalized
            }
        }
        return bestByKey.values.sorted { lhs, rhs in
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            if lhs.rssi != rhs.rssi { return lhs.rssi > rhs.rssi }
            return lhs.ssid.localizedStandardCompare(rhs.ssid) == .orderedAscending
        }
    }

    // MARK: - Lifecycle

    func start() {
        guard !active else { return }
        active = true
        ensureLocationManager()
        registerCoreWLANEeventsIfNeeded()
        startPathMonitorIfNeeded()
        refresh()
    }

    func stop() {
        active = false
        refreshToken &+= 1
        scanToken &+= 1
        stopPathMonitor()
        unregisterCoreWLANEvents()
        cachedCWNetworks.removeAll()
        locationManager?.delegate = nil
        locationManager = nil
    }

    func clearTransientScanState() {
        scanToken &+= 1
        cachedCWNetworks.removeAll()
        var next = state
        next.isScanning = false
        next.connectingNetworkID = nil
        next.lastError = nil
        if next != state {
            state = next
            onChange?(next)
        }
    }

    func refresh() {
        let locStatus = currentLocationAccessState()
        refreshToken &+= 1
        let token = refreshToken

        wifiQueue.async { [weak self] in
            let snapshot = Self.readSnapshot(locationStatus: locStatus)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active, self.refreshToken == token else { return }
                var next = self.state
                next.connectionKind = snapshot.connectionKind
                next.wifiPowerOn = snapshot.wifiPowerOn
                next.wifiAvailable = snapshot.wifiAvailable
                next.ssid = snapshot.ssid
                next.bssid = snapshot.bssid
                next.rssi = snapshot.rssi
                next.signalBars = snapshot.signalBars
                next.transmitRateMbps = snapshot.transmitRateMbps
                next.bandLabel = snapshot.bandLabel
                next.interfaceName = snapshot.interfaceName
                next.ipv4Address = snapshot.ipv4Address
                next.locationStatus = locStatus
                if !snapshot.wifiPowerOn {
                    next.nearbyNetworks.removeAll()
                }
                if next != self.state {
                    self.state = next
                    self.onChange?(next)
                }
            }
        }
    }

    // MARK: - Location Authorization (On-Demand Only)

    func requestLocationAuthorization() {
        let manager = ensureLocationManager()
        let status = Self.mapLocationStatus(manager.authorizationStatus)
        switch status {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            Self.openLocationSystemSettings()
        case .authorized:
            refresh()
        }
    }

    static func openLocationSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openWiFiSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Wi-Fi Power, Scan & Connect

    func setWiFiPower(_ on: Bool) {
        guard state.wifiAvailable, !state.isTogglingPower else { return }
        var next = state
        next.isTogglingPower = true
        next.lastError = nil
        state = next
        onChange?(next)

        wifiQueue.async { [weak self] in
            var errorMessage: String?
            if let iface = CWWiFiClient.shared().interface() {
                do {
                    try iface.setPower(on)
                } catch {
                    errorMessage = error.localizedDescription
                }
            } else {
                errorMessage = L("未检测到可用的 Wi-Fi 网卡")
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                var updated = self.state
                updated.isTogglingPower = false
                if let errorMessage {
                    updated.lastError = errorMessage
                }
                self.state = updated
                self.onChange?(updated)
                self.refresh()
                if on && errorMessage == nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                        self?.refresh()
                    }
                }
            }
        }
    }

    func toggleWiFiPower() {
        setWiFiPower(!state.wifiPowerOn)
    }

    func scanNearbyNetworks() {
        guard state.wifiAvailable, state.wifiPowerOn else {
            var next = state
            next.isScanning = false
            next.nearbyNetworks = []
            state = next
            onChange?(next)
            return
        }

        scanToken &+= 1
        let token = scanToken
        var next = state
        next.isScanning = true
        next.lastError = nil
        state = next
        onChange?(next)

        let curSSID = state.ssid
        let curBSSID = state.bssid

        wifiQueue.async { [weak self] in
            guard let iface = CWWiFiClient.shared().interface() else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.scanToken == token else { return }
                    var updated = self.state
                    updated.isScanning = false
                    updated.lastError = L("未检测到可用的 Wi-Fi 网卡")
                    self.state = updated
                    self.onChange?(updated)
                }
                return
            }

            do {
                let rawNetworks = try iface.scanForNetworks(withSSID: nil)
                var rawList: [StatusTrioWiFiNetwork] = []
                var cache: [String: CWNetwork] = [:]
                for net in rawNetworks {
                    guard let name = net.ssid?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !name.isEmpty else { continue }
                    let rssi = net.rssiValue
                    let band = net.wlanChannel.map { Self.bandLabel(for: $0.channelBand) } ?? nil
                    let secured = !net.supportsSecurity(.none)
                    let isCur = (curSSID != nil && name == curSSID)
                        || (curBSSID != nil && net.bssid != nil && net.bssid?.caseInsensitiveCompare(curBSSID!) == .orderedSame)
                    let model = StatusTrioWiFiNetwork(
                        id: name,
                        ssid: name,
                        bssid: net.bssid,
                        rssi: rssi,
                        signalBars: Self.signalBars(forRSSI: rssi, connected: true),
                        bandLabel: band,
                        isSecured: secured,
                        isCurrent: isCur,
                        requiresPassword: secured
                    )
                    rawList.append(model)
                    if let existing = cache[name] {
                        if net.rssiValue > existing.rssiValue {
                            cache[name] = net
                        }
                    } else {
                        cache[name] = net
                    }
                }
                let sorted = Self.deduplicateAndSort(rawList, currentSSID: curSSID, currentBSSID: curBSSID)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.active, self.scanToken == token else { return }
                    self.cachedCWNetworks = cache
                    var updated = self.state
                    updated.nearbyNetworks = sorted
                    updated.isScanning = false
                    self.state = updated
                    self.onChange?(updated)
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.active, self.scanToken == token else { return }
                    var updated = self.state
                    updated.isScanning = false
                    updated.lastError = L("扫描附近网络失败：%@", error.localizedDescription)
                    self.state = updated
                    self.onChange?(updated)
                }
            }
        }
    }

    func connect(
        to networkID: String,
        password: String?,
        completion: @escaping @MainActor (StatusTrioWiFiJoinResult) -> Void
    ) {
        guard let cwNetwork = cachedCWNetworks[networkID] else {
            completion(.failed(L("网络列表已过期，请刷新后重试")))
            return
        }

        var next = state
        next.connectingNetworkID = networkID
        next.lastError = nil
        state = next
        onChange?(next)

        wifiQueue.async { [weak self] in
            guard let iface = CWWiFiClient.shared().interface() else {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    var updated = self.state
                    updated.connectingNetworkID = nil
                    updated.lastError = L("未检测到可用的 Wi-Fi 网卡")
                    self.state = updated
                    self.onChange?(updated)
                    completion(.failed(L("未检测到可用的 Wi-Fi 网卡")))
                }
                return
            }

            let joinResult: StatusTrioWiFiJoinResult
            do {
                try iface.associate(to: cwNetwork, password: password)
                joinResult = .connected
            } catch let nsError as NSError {
                let hadPassword = !(password ?? "").isEmpty
                let isAuthFailure = !hadPassword && !cwNetwork.supportsSecurity(.none)
                if isAuthFailure {
                    joinResult = .needsPassword
                } else {
                    Log.statusTrio.notice("Wi-Fi 连接失败 code=\(nsError.code, privacy: .public)")
                    joinResult = .failed(nsError.localizedDescription)
                }
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                var updated = self.state
                updated.connectingNetworkID = nil
                if case .failed(let message) = joinResult {
                    updated.lastError = message
                } else {
                    updated.lastError = nil
                }
                self.state = updated
                self.onChange?(updated)
                self.refresh()
                completion(joinResult)
            }
        }
    }

    // MARK: - CWEventDelegate

    nonisolated func powerStateDidChangeForWiFiInterface(withName interfaceName: String) {
        Task { @MainActor [weak self] in self?.refresh() }
    }

    nonisolated func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
        Task { @MainActor [weak self] in self?.refresh() }
    }

    nonisolated func bssidDidChangeForWiFiInterface(withName interfaceName: String) {
        Task { @MainActor [weak self] in self?.refresh() }
    }

    nonisolated func linkDidChangeForWiFiInterface(withName interfaceName: String) {
        Task { @MainActor [weak self] in self?.refresh() }
    }

    nonisolated func linkQualityDidChangeForWiFiInterface(withName interfaceName: String, rssi: Int, transmitRate: Double) {
        Task { @MainActor [weak self] in self?.refresh() }
    }

    // MARK: - CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            self?.refresh()
        }
    }

    // MARK: - Private Setup & Snapshot

    @discardableResult
    private func ensureLocationManager() -> CLLocationManager {
        if let locationManager { return locationManager }
        let manager = CLLocationManager()
        manager.delegate = self
        locationManager = manager
        return manager
    }

    private func currentLocationAccessState() -> LocationAccessState {
        let manager = ensureLocationManager()
        return Self.mapLocationStatus(manager.authorizationStatus)
    }

    private static func mapLocationStatus(_ raw: CLAuthorizationStatus) -> LocationAccessState {
        switch raw {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .authorizedAlways: .authorized
        default: .authorized
        }
    }

    private func registerCoreWLANEeventsIfNeeded() {
        guard !eventsRegistered else { return }
        let client = CWWiFiClient.shared()
        client.delegate = self
        let types: [CWEventType] = [
            .powerDidChange,
            .ssidDidChange,
            .bssidDidChange,
            .linkDidChange,
            .linkQualityDidChange,
        ]
        for event in types {
            try? client.startMonitoringEvent(with: event)
        }
        eventsRegistered = true
    }

    private func unregisterCoreWLANEvents() {
        guard eventsRegistered else { return }
        let client = CWWiFiClient.shared()
        try? client.stopMonitoringAllEvents()
        if client.delegate === self {
            client.delegate = nil
        }
        eventsRegistered = false
    }

    private func startPathMonitorIfNeeded() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        monitor.start(queue: wifiQueue)
        pathMonitor = monitor
    }

    private func stopPathMonitor() {
        pathMonitor?.cancel()
        pathMonitor = nil
    }

    private struct NetworkSnapshot {
        let connectionKind: StatusTrioConnectionKind
        let wifiPowerOn: Bool
        let wifiAvailable: Bool
        let ssid: String?
        let bssid: String?
        let rssi: Int
        let signalBars: Int
        let transmitRateMbps: Double?
        let bandLabel: String?
        let interfaceName: String?
        let ipv4Address: String?
    }

    nonisolated private static func readSnapshot(locationStatus: LocationAccessState) -> NetworkSnapshot {
        let iface = CWWiFiClient.shared().interface()
        let wifiAvailable = iface != nil
        let wifiName = iface?.interfaceName
        let wifiPowerOn = iface?.powerOn() ?? false

        let channel = iface?.wlanChannel()
        let rawRSSI = iface?.rssiValue() ?? 0
        let rawRate = iface?.transmitRate() ?? 0
        // 注意：未授权定位时 macOS 会对 ssid() 返回 nil，绝不能据此判定断网。
        let wifiConnected = wifiPowerOn && (channel != nil || rawRSSI != 0 || rawRate > 0)
        let ssid: String? = locationStatus.isAuthorized ? iface?.ssid() : nil
        let bssid: String? = locationStatus.isAuthorized ? iface?.bssid() : nil

        let primaryInterface = readPrimaryIPv4Interface()
        let activeInterface = primaryInterface ?? (wifiConnected ? wifiName : nil)
        let ipv4 = activeInterface.flatMap { readIPv4Address(for: $0) }
            ?? (wifiConnected ? wifiName.flatMap { readIPv4Address(for: $0) } : nil)

        let connectionKind: StatusTrioConnectionKind
        if let primaryInterface,
           primaryInterface != wifiName,
           readIPv4Address(for: primaryInterface) != nil {
            connectionKind = .ethernet
        } else if !wifiAvailable {
            connectionKind = ipv4 != nil ? .ethernet : .disconnected
        } else if !wifiPowerOn {
            connectionKind = .wifiOff
        } else if wifiConnected {
            connectionKind = .wifi
        } else {
            connectionKind = .disconnected
        }

        let bars = signalBars(forRSSI: rawRSSI, connected: wifiConnected)
        let band = channel.flatMap { bandLabel(for: $0.channelBand) }
        let rate: Double? = (wifiConnected && rawRate > 0) ? rawRate : nil

        return NetworkSnapshot(
            connectionKind: connectionKind,
            wifiPowerOn: wifiPowerOn,
            wifiAvailable: wifiAvailable,
            ssid: ssid,
            bssid: bssid,
            rssi: wifiConnected ? rawRSSI : 0,
            signalBars: bars,
            transmitRateMbps: rate,
            bandLabel: wifiConnected ? band : nil,
            interfaceName: activeInterface ?? wifiName,
            ipv4Address: ipv4
        )
    }

    nonisolated private static func readPrimaryIPv4Interface() -> String? {
        guard let raw = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let name = raw["PrimaryInterface"] as? String,
              !name.isEmpty else {
            return nil
        }
        return name
    }

    nonisolated private static func readIPv4Address(for interfaceName: String) -> String? {
        var ptr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ptr) == 0, let first = ptr else { return nil }
        defer { freeifaddrs(first) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }
            let name = String(cString: current.pointee.ifa_name)
            guard name == interfaceName else { continue }

            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &buffer,
                socklen_t(buffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            if result == 0 {
                let ip = String(cString: buffer)
                if !ip.isEmpty, !ip.hasPrefix("169.254.") {
                    return ip
                }
            }
        }
        return nil
    }
}
