// SPDX-License-Identifier: MIT

import Combine
import CoreAudio
import Foundation

/// 可选的音频输入设备信息（麦克风）。
struct AudioInputDevice: Identifiable, Equatable {
    let id: String
    let deviceID: AudioDeviceID
    let name: String
    let isBuiltIn: Bool
    let isBluetooth: Bool
}

/// 锁定默认麦克风：阻止蓝牙耳机（HFP）或会议软件在连接时抢占系统输入导致音质下降。
/// 关闭时移除全部 CoreAudio 监听，零后台开销。
@MainActor
final class MicrophoneLocker: ObservableObject {
    private(set) static var isInstantiated = false
    static let shared = MicrophoneLocker()

    @Published private(set) var inputDevices: [AudioInputDevice] = []
    @Published private(set) var currentInputUID: String = ""
    @Published private(set) var isMuted: Bool = false

    private var enabled = false
    private var targetUID = ""
    private var listenersInstalled = false
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private var devicesListener: AudioObjectPropertyListenerBlock?
    private var observedMuteDeviceID: AudioDeviceID?
    private var mutePropertyListeners: [(address: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)] = []
    private var savedVolumeScalars: [String: Float32] = [:]
    private var enforceWork: DispatchWorkItem?
    private var lastEnforceAt: TimeInterval = 0

    private init() {
        Self.isInstantiated = true
    }

    deinit {
        enforceWork?.cancel()
    }

    func clearIdleCache() {
        guard !enabled else { return }
        inputDevices.removeAll()
        updateObserversForCurrentState()
    }

    func apply(enabled: Bool, targetUID: String) {
        self.enabled = enabled
        self.targetUID = targetUID.trimmingCharacters(in: .whitespacesAndNewlines)

        if enabled {
            installSystemListenersIfNeeded()
            refreshDevices()
            scheduleEnforce(delay: 0.05)
        } else {
            enforceWork?.cancel()
            enforceWork = nil
            updateObserversForCurrentState()
        }
    }

    func stop() {
        enabled = false
        targetUID = ""
        enforceWork?.cancel()
        enforceWork = nil
        removeAllListeners()
    }

    /// 供设置页或外部手动刷新设备列表。
    func refreshDevices() {
        let devices = Self.enumerateInputDevices()
        let currentID = Self.defaultInputDeviceID()
        let currentUID = currentID.flatMap(Self.deviceUID(for:)) ?? ""
        if inputDevices != devices {
            inputDevices = devices
        }
        if currentInputUID != currentUID {
            currentInputUID = currentUID
        }
        refreshMuteState()
    }

    func refreshMuteState() {
        guard let deviceID = Self.defaultInputDeviceID() else {
            if isMuted { isMuted = false }
            updateObserversForCurrentState()
            return
        }
        let mutedNow = Self.readMuteState(deviceID: deviceID)
        if isMuted != mutedNow {
            isMuted = mutedNow
        }
        updateObserversForCurrentState()
    }

    @discardableResult
    func toggleMute() -> Bool {
        refreshMuteState()
        let targetMuted = !isMuted
        let ok = setMuted(targetMuted)
        if ok {
            EnhancementHUD.shared.show(
                symbol: isMuted ? "mic.slash.fill" : "mic.fill",
                text: isMuted ? L("麦克风已静音") : L("麦克风已开启")
            )
        } else {
            EnhancementHUD.shared.show(
                symbol: "mic.slash",
                text: L("无法调节当前麦克风静音")
            )
        }
        return ok
    }

    @discardableResult
    func setMuted(_ muted: Bool) -> Bool {
        guard let deviceID = Self.defaultInputDeviceID(),
              let control = Self.muteControl(for: deviceID)
        else {
            if isMuted { isMuted = false }
            updateObserversForCurrentState()
            return false
        }

        let succeeded: Bool
        switch control {
        case .muteProperty(let elements):
            var anySuccess = false
            for element in elements {
                var address = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute,
                    mScope: kAudioObjectPropertyScopeInput,
                    mElement: element
                )
                var value: UInt32 = muted ? 1 : 0
                let size = UInt32(MemoryLayout<UInt32>.size)
                if AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value) == noErr {
                    anySuccess = true
                }
            }
            succeeded = anySuccess

        case .volumeScalar(let elements):
            let key = Self.deviceUID(for: deviceID) ?? "\(deviceID)"
            if muted {
                let current = elements.compactMap { element in
                    Self.readVolumeScalar(deviceID: deviceID, element: element)
                }.max() ?? 0
                if current > 0.001 {
                    savedVolumeScalars[key] = current
                }
            }
            let restored = savedVolumeScalars[key]
            let targetScalar: Float32 = muted ? 0.0 : ((restored ?? 0) > 0.001 ? restored! : 0.75)
            if !muted {
                savedVolumeScalars.removeValue(forKey: key)
            }
            var anySuccess = false
            for element in elements {
                var address = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyVolumeScalar,
                    mScope: kAudioObjectPropertyScopeInput,
                    mElement: element
                )
                var value = targetScalar
                let size = UInt32(MemoryLayout<Float32>.size)
                if AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value) == noErr {
                    anySuccess = true
                }
            }
            succeeded = anySuccess
        }

        if succeeded {
            isMuted = muted
        }
        refreshMuteState()
        return succeeded
    }

    /// 供单元测试验证目标选择逻辑：
    /// - 指定了 UID：只要该设备在线且当前不是它，就切回该设备；
    /// - 未指定 UID（自动防蓝牙降音质）：仅当当前输入变成了蓝牙设备时，切回内置麦克风。
    nonisolated static func preferredTargetDevice(
        targetUID: String,
        currentUID: String,
        devices: [AudioInputDevice]
    ) -> AudioInputDevice? {
        let trimmed = targetUID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            guard trimmed != currentUID else { return nil }
            return devices.first { $0.id == trimmed }
        }
        guard let current = devices.first(where: { $0.id == currentUID }),
              current.isBluetooth
        else { return nil }
        return devices.first(where: { $0.isBuiltIn })
            ?? devices.first(where: { !$0.isBluetooth })
    }

    private func scheduleEnforce(delay: TimeInterval) {
        guard enabled else { return }
        enforceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.enforceNow()
            }
        }
        enforceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func enforceNow() {
        guard enabled else { return }
        refreshDevices()
        guard let target = Self.preferredTargetDevice(
            targetUID: targetUID,
            currentUID: currentInputUID,
            devices: inputDevices
        ) else { return }

        let now = ProcessInfo.processInfo.systemUptime
        // 避免极端情况下与其它音频管理软件陷入死循环
        if now - lastEnforceAt < 0.25 { return }
        lastEnforceAt = now

        if Self.setDefaultInputDevice(target.deviceID) {
            currentInputUID = target.id
            Log.app.info("已将默认麦克风切回：\(target.name, privacy: .public)")
            refreshMuteState()
        }
    }

    // MARK: - CoreAudio 监听与枚举

    private enum MuteControl {
        case muteProperty(elements: [AudioObjectPropertyElement])
        case volumeScalar(elements: [AudioObjectPropertyElement])
    }

    private func updateObserversForCurrentState() {
        if enabled || isMuted {
            installSystemListenersIfNeeded()
            if let deviceID = Self.defaultInputDeviceID() {
                installMuteListenersIfNeeded(for: deviceID)
            } else {
                removeMuteListeners()
            }
        } else {
            removeAllListeners()
        }
    }

    private func installSystemListenersIfNeeded() {
        guard !listenersInstalled else { return }
        listenersInstalled = true

        var defaultAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let defaultBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshDevices()
                self?.scheduleEnforce(delay: 0.15)
            }
        }
        defaultInputListener = defaultBlock
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultAddress,
            DispatchQueue.main,
            defaultBlock
        )

        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devicesBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshDevices()
                self?.scheduleEnforce(delay: 0.25)
            }
        }
        devicesListener = devicesBlock
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddress,
            DispatchQueue.main,
            devicesBlock
        )
    }

    private func removeAllListeners() {
        removeMuteListeners()
        guard listenersInstalled else { return }
        listenersInstalled = false

        if let defaultBlock = defaultInputListener {
            var defaultAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &defaultAddress,
                DispatchQueue.main,
                defaultBlock
            )
            defaultInputListener = nil
        }

        if let devicesBlock = devicesListener {
            var devicesAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &devicesAddress,
                DispatchQueue.main,
                devicesBlock
            )
            devicesListener = nil
        }
    }

    private func installMuteListenersIfNeeded(for deviceID: AudioDeviceID) {
        if observedMuteDeviceID == deviceID && !mutePropertyListeners.isEmpty {
            return
        }
        removeMuteListeners()
        guard let control = Self.muteControl(for: deviceID) else { return }

        let selector: AudioObjectPropertySelector
        let elements: [AudioObjectPropertyElement]
        switch control {
        case .muteProperty(let els):
            selector = kAudioDevicePropertyMute
            elements = els
        case .volumeScalar(let els):
            selector = kAudioDevicePropertyVolumeScalar
            elements = els
        }

        observedMuteDeviceID = deviceID
        for element in elements {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeInput,
                mElement: element
            )
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.refreshMuteState()
                }
            }
            if AudioObjectAddPropertyListenerBlock(deviceID, &address, DispatchQueue.main, block) == noErr {
                mutePropertyListeners.append((address, block))
            }
        }
    }

    private func removeMuteListeners() {
        if let deviceID = observedMuteDeviceID {
            for entry in mutePropertyListeners {
                var address = entry.address
                AudioObjectRemovePropertyListenerBlock(deviceID, &address, DispatchQueue.main, entry.block)
            }
        }
        mutePropertyListeners.removeAll()
        observedMuteDeviceID = nil
    }

    private static func isPropertySettable(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector,
        element: AudioObjectPropertyElement
    ) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: element
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr && settable.boolValue
    }

    private static func muteControl(for deviceID: AudioDeviceID) -> MuteControl? {
        let channels = max(1, inputChannelCount(deviceID: deviceID))
        let channelElements = (1...channels).map { AudioObjectPropertyElement($0) }

        if isPropertySettable(deviceID: deviceID, selector: kAudioDevicePropertyMute, element: kAudioObjectPropertyElementMain) {
            return .muteProperty(elements: [kAudioObjectPropertyElementMain])
        }
        let settableMuteChannels = channelElements.filter {
            isPropertySettable(deviceID: deviceID, selector: kAudioDevicePropertyMute, element: $0)
        }
        if !settableMuteChannels.isEmpty {
            return .muteProperty(elements: settableMuteChannels)
        }

        if isPropertySettable(deviceID: deviceID, selector: kAudioDevicePropertyVolumeScalar, element: kAudioObjectPropertyElementMain) {
            return .volumeScalar(elements: [kAudioObjectPropertyElementMain])
        }
        let settableVolumeChannels = channelElements.filter {
            isPropertySettable(deviceID: deviceID, selector: kAudioDevicePropertyVolumeScalar, element: $0)
        }
        if !settableVolumeChannels.isEmpty {
            return .volumeScalar(elements: settableVolumeChannels)
        }
        return nil
    }

    private static func readMuteState(deviceID: AudioDeviceID) -> Bool {
        if let muteValue = readMuteProperty(deviceID: deviceID, element: kAudioObjectPropertyElementMain) {
            return muteValue != 0
        }
        guard let control = muteControl(for: deviceID) else { return false }
        switch control {
        case .muteProperty(let elements):
            let values = elements.compactMap { readMuteProperty(deviceID: deviceID, element: $0) }
            return !values.isEmpty && values.allSatisfy { $0 != 0 }
        case .volumeScalar(let elements):
            let values = elements.compactMap { readVolumeScalar(deviceID: deviceID, element: $0) }
            return !values.isEmpty && values.allSatisfy { $0 <= 0.001 }
        }
    }

    private static func readMuteProperty(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: element
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &muted) == noErr else { return nil }
        return muted
    }

    private static func readVolumeScalar(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Float32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: element
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var scalar: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &scalar) == noErr else { return nil }
        return scalar
    }

    static func enumerateInputDevices() -> [AudioInputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
        ) == noErr, size > 0 else { return [] }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids
        ) == noErr else { return [] }

        var result: [AudioInputDevice] = []
        for id in ids {
            guard hasInputChannels(deviceID: id),
                  let uid = deviceUID(for: id), !uid.isEmpty,
                  let name = deviceName(for: id), !name.isEmpty
            else { continue }
            let transport = transportType(for: id)
            let isBuiltIn = transport == kAudioDeviceTransportTypeBuiltIn
            let isBluetooth = transport == kAudioDeviceTransportTypeBluetooth
                || transport == kAudioDeviceTransportTypeBluetoothLE
            result.append(AudioInputDevice(
                id: uid,
                deviceID: id,
                name: name,
                isBuiltIn: isBuiltIn,
                isBluetooth: isBluetooth
            ))
        }
        return result.sorted { lhs, rhs in
            if lhs.isBuiltIn != rhs.isBuiltIn { return lhs.isBuiltIn }
            if lhs.isBluetooth != rhs.isBluetooth { return !lhs.isBluetooth }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    static func defaultInputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
        ) == noErr, deviceID != 0 else { return nil }
        return deviceID
    }

    @discardableResult
    static func setDefaultInputDevice(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var mutableID = deviceID
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, size, &mutableID
        ) == noErr
    }

    private static func hasInputChannels(deviceID: AudioDeviceID) -> Bool {
        inputChannelCount(deviceID: deviceID) > 0
    }

    private static func inputChannelCount(deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioBufferList>.size)
        else { return 0 }

        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else {
            return 0
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func deviceUID(for deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr,
              let cfStr = value?.takeRetainedValue()
        else { return nil }
        return cfStr as String
    }

    private static func deviceName(for deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr,
              let cfStr = value?.takeRetainedValue()
        else { return nil }
        return cfStr as String
    }

    private static func transportType(for deviceID: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr else {
            return 0
        }
        return transport
    }
}
