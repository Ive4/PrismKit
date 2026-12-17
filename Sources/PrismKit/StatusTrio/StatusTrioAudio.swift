// SPDX-License-Identifier: MIT

import AudioToolbox
import CoreAudio
import Foundation

enum AudioDeviceCategory: String, Equatable, Sendable {
    case builtInSpeaker
    case headphones
    case bluetoothHeadphones
    case bluetoothSpeaker
    case externalDisplay
    case usbOrOther
    case microphone

    var symbol: String {
        switch self {
        case .builtInSpeaker: "speaker.wave.2.fill"
        case .headphones, .bluetoothHeadphones: "headphones"
        case .bluetoothSpeaker: "hifispeaker.fill"
        case .externalDisplay: "display"
        case .usbOrOther: "cable.connector"
        case .microphone: "mic.fill"
        }
    }
}

struct StatusTrioAudioDevice: Identifiable, Equatable {
    let id: String
    let deviceID: AudioDeviceID
    let name: String
    let category: AudioDeviceCategory
    let isBuiltIn: Bool
    let isBluetooth: Bool
    let isOutput: Bool
    let isDefault: Bool
}

struct StatusTrioAudioState: Equatable {
    var outputVolume: Double = 0.5
    var isOutputMuted: Bool = false
    var canAdjustVolume: Bool = true
    var defaultOutput: StatusTrioAudioDevice?
    var defaultInput: StatusTrioAudioDevice?
    var outputDevices: [StatusTrioAudioDevice] = []
    var inputDevices: [StatusTrioAudioDevice] = []
    var isInputMuted: Bool = false

    var isBluetoothOutputActive: Bool {
        defaultOutput?.isBluetooth == true
    }
}

/// 监听并控制系统音频输入/输出设备与音量（CoreAudio），关闭时彻底移除全部系统监听。
@MainActor
final class StatusTrioAudioController {
    var onChange: ((StatusTrioAudioState) -> Void)?
    private(set) var state = StatusTrioAudioState()

    private var active = false
    private var systemListenersInstalled = false
    private var defaultOutputListener: AudioObjectPropertyListenerBlock?
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private var devicesListener: AudioObjectPropertyListenerBlock?

    private var observedOutputDeviceID: AudioDeviceID?
    private var outputPropertyListeners: [(address: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)] = []

    private var observedInputDeviceID: AudioDeviceID?
    private var inputPropertyListeners: [(address: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)] = []

    // MARK: - Pure Helpers

    nonisolated static func inferCategory(name: String, transport: UInt32, isOutput: Bool) -> AudioDeviceCategory {
        guard isOutput else { return .microphone }
        let lower = name.lowercased()
        if transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE {
            if lower.contains("speaker")
                || lower.contains("homepod")
                || lower.contains("soundbar")
                || lower.contains("音箱") {
                return .bluetoothSpeaker
            }
            return .bluetoothHeadphones
        }
        if transport == kAudioDeviceTransportTypeDisplayPort
            || transport == kAudioDeviceTransportTypeHDMI {
            return .externalDisplay
        }
        if lower.contains("headphone")
            || lower.contains("earphone")
            || lower.contains("耳机") {
            return .headphones
        }
        if transport == kAudioDeviceTransportTypeBuiltIn {
            return .builtInSpeaker
        }
        return .usbOrOther
    }

    nonisolated static func clampedVolume(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(1, max(0, value))
    }

    nonisolated static func volumeSymbol(volume: Double, isMuted: Bool) -> String {
        let clamped = clampedVolume(volume)
        if isMuted || clamped <= 0.001 {
            return "speaker.slash.fill"
        }
        if clamped < 0.33 {
            return "speaker.wave.1.fill"
        }
        if clamped < 0.67 {
            return "speaker.wave.2.fill"
        }
        return "speaker.wave.3.fill"
    }

    // MARK: - Lifecycle

    func start() {
        guard !active else { return }
        active = true
        installSystemListenersIfNeeded()
        refresh()
    }

    func stop() {
        active = false
        removeOutputDeviceListeners()
        removeInputDeviceListeners()
        removeSystemListeners()
    }

    func refresh() {
        let defaultOutID = Self.defaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
        let defaultInID = Self.defaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
        let allDevices = Self.enumerateAllDevices(defaultOutputID: defaultOutID, defaultInputID: defaultInID)

        let outputs = allDevices.outputs
        let inputs = allDevices.inputs
        let defaultOut = outputs.first { $0.isDefault } ?? defaultOutID.flatMap { id in outputs.first { $0.deviceID == id } }
        let defaultIn = inputs.first { $0.isDefault } ?? defaultInID.flatMap { id in inputs.first { $0.deviceID == id } }

        var volume = state.outputVolume
        var outMuted = state.isOutputMuted
        var canAdjust = false

        if let outID = defaultOutID {
            let readout = Self.readOutputVolumeAndMute(deviceID: outID)
            volume = readout.volume
            outMuted = readout.isMuted
            canAdjust = readout.canAdjustVolume
            if active {
                installOutputDeviceListenersIfNeeded(for: outID)
            }
        } else {
            removeOutputDeviceListeners()
        }

        let inMuted: Bool
        if let inID = defaultInID {
            inMuted = Self.readInputMuteState(deviceID: inID)
            if active {
                installInputDeviceListenersIfNeeded(for: inID)
            }
        } else {
            inMuted = false
            removeInputDeviceListeners()
        }

        let next = StatusTrioAudioState(
            outputVolume: volume,
            isOutputMuted: outMuted,
            canAdjustVolume: canAdjust,
            defaultOutput: defaultOut,
            defaultInput: defaultIn,
            outputDevices: outputs,
            inputDevices: inputs,
            isInputMuted: inMuted
        )

        if next != state {
            state = next
            onChange?(next)
        }
    }

    // MARK: - Controls

    @discardableResult
    func setOutputVolume(_ volume: Double) -> Bool {
        guard let outID = Self.defaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice) else {
            return false
        }
        let target = Self.clampedVolume(volume)
        let wrote = Self.writeOutputVolume(Float32(target), deviceID: outID)
        if wrote, target > 0.01, state.isOutputMuted {
            _ = Self.writeOutputMute(false, deviceID: outID)
        }
        refresh()
        return wrote
    }

    @discardableResult
    func adjustOutputVolume(by delta: Double) -> Double {
        let base = state.isOutputMuted && delta > 0 ? 0 : state.outputVolume
        let next = Self.clampedVolume(base + delta)
        _ = setOutputVolume(next)
        return state.outputVolume
    }

    @discardableResult
    func setOutputMuted(_ muted: Bool) -> Bool {
        guard let outID = Self.defaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice) else {
            return false
        }
        var ok = Self.writeOutputMute(muted, deviceID: outID)
        if !ok && muted {
            ok = Self.writeOutputVolume(0, deviceID: outID)
        }
        refresh()
        return ok
    }

    @discardableResult
    func toggleOutputMute() -> Bool {
        let targetMuted = !state.isOutputMuted
        return setOutputMuted(targetMuted)
    }

    @discardableResult
    func setDefaultOutputDevice(uid: String) -> Bool {
        guard let device = state.outputDevices.first(where: { $0.id == uid }) else { return false }
        let ok = Self.setDefaultDevice(device.deviceID, selector: kAudioHardwarePropertyDefaultOutputDevice)
        if ok {
            refresh()
        }
        return ok
    }

    @discardableResult
    func setDefaultInputDevice(uid: String) -> Bool {
        guard let device = state.inputDevices.first(where: { $0.id == uid }) else { return false }
        let ok = MicrophoneLocker.setDefaultInputDevice(device.deviceID)
        if ok {
            if MicrophoneLocker.isInstantiated {
                MicrophoneLocker.shared.refreshDevices()
            }
            refresh()
        }
        return ok
    }

    @discardableResult
    func toggleInputMute() -> Bool {
        let ok = MicrophoneLocker.shared.toggleMute()
        refresh()
        return ok
    }

    // MARK: - CoreAudio Listeners

    private func installSystemListenersIfNeeded() {
        guard !systemListenersInstalled else { return }
        systemListenersInstalled = true

        defaultOutputListener = addSystemListener(selector: kAudioHardwarePropertyDefaultOutputDevice)
        defaultInputListener = addSystemListener(selector: kAudioHardwarePropertyDefaultInputDevice)
        devicesListener = addSystemListener(selector: kAudioHardwarePropertyDevices)
    }

    private func addSystemListener(selector: AudioObjectPropertySelector) -> AudioObjectPropertyListenerBlock? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
        return status == noErr ? block : nil
    }

    private func removeSystemListeners() {
        guard systemListenersInstalled else { return }
        systemListenersInstalled = false

        removeSystemListener(selector: kAudioHardwarePropertyDefaultOutputDevice, block: &defaultOutputListener)
        removeSystemListener(selector: kAudioHardwarePropertyDefaultInputDevice, block: &defaultInputListener)
        removeSystemListener(selector: kAudioHardwarePropertyDevices, block: &devicesListener)
    }

    private func removeSystemListener(
        selector: AudioObjectPropertySelector,
        block: inout AudioObjectPropertyListenerBlock?
    ) {
        guard let listener = block else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            listener
        )
        block = nil
    }

    private func installOutputDeviceListenersIfNeeded(for deviceID: AudioDeviceID) {
        if observedOutputDeviceID == deviceID && !outputPropertyListeners.isEmpty {
            return
        }
        removeOutputDeviceListeners()
        observedOutputDeviceID = deviceID

        let targets: [(AudioObjectPropertySelector, AudioObjectPropertyElement)] = [
            (kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, 1),
            (kAudioDevicePropertyMute, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyMute, 1),
        ]

        for (selector, element) in targets {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
            if AudioObjectAddPropertyListenerBlock(deviceID, &address, DispatchQueue.main, block) == noErr {
                outputPropertyListeners.append((address, block))
            }
        }
    }

    private func removeOutputDeviceListeners() {
        if let deviceID = observedOutputDeviceID {
            for entry in outputPropertyListeners {
                var address = entry.address
                AudioObjectRemovePropertyListenerBlock(deviceID, &address, DispatchQueue.main, entry.block)
            }
        }
        outputPropertyListeners.removeAll()
        observedOutputDeviceID = nil
    }

    private func installInputDeviceListenersIfNeeded(for deviceID: AudioDeviceID) {
        if observedInputDeviceID == deviceID && !inputPropertyListeners.isEmpty {
            return
        }
        removeInputDeviceListeners()
        observedInputDeviceID = deviceID

        let targets: [(AudioObjectPropertySelector, AudioObjectPropertyElement)] = [
            (kAudioDevicePropertyMute, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyMute, 1),
            (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, 1),
        ]

        for (selector, element) in targets {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeInput,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
            if AudioObjectAddPropertyListenerBlock(deviceID, &address, DispatchQueue.main, block) == noErr {
                inputPropertyListeners.append((address, block))
            }
        }
    }

    private func removeInputDeviceListeners() {
        if let deviceID = observedInputDeviceID {
            for entry in inputPropertyListeners {
                var address = entry.address
                AudioObjectRemovePropertyListenerBlock(deviceID, &address, DispatchQueue.main, entry.block)
            }
        }
        inputPropertyListeners.removeAll()
        observedInputDeviceID = nil
    }

    // MARK: - CoreAudio Queries & Writers

    private static func defaultDeviceID(selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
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

    private static func setDefaultDevice(_ deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var mutableID = deviceID
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, size, &mutableID
        ) == noErr
    }

    private static func enumerateAllDevices(
        defaultOutputID: AudioDeviceID?,
        defaultInputID: AudioDeviceID?
    ) -> (outputs: [StatusTrioAudioDevice], inputs: [StatusTrioAudioDevice]) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
        ) == noErr, size > 0 else { return ([], []) }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids
        ) == noErr else { return ([], []) }

        var outputs: [StatusTrioAudioDevice] = []
        var inputs: [StatusTrioAudioDevice] = []

        for id in ids {
            guard let uid = deviceUID(for: id), !uid.isEmpty,
                  let name = deviceName(for: id), !name.isEmpty
            else { continue }
            let transport = transportType(for: id)
            let isBuiltIn = transport == kAudioDeviceTransportTypeBuiltIn
            let isBluetooth = transport == kAudioDeviceTransportTypeBluetooth
                || transport == kAudioDeviceTransportTypeBluetoothLE

            if channelCount(deviceID: id, scope: kAudioObjectPropertyScopeOutput) > 0 {
                outputs.append(StatusTrioAudioDevice(
                    id: uid,
                    deviceID: id,
                    name: name,
                    category: inferCategory(name: name, transport: transport, isOutput: true),
                    isBuiltIn: isBuiltIn,
                    isBluetooth: isBluetooth,
                    isOutput: true,
                    isDefault: id == defaultOutputID
                ))
            }

            if channelCount(deviceID: id, scope: kAudioObjectPropertyScopeInput) > 0 {
                inputs.append(StatusTrioAudioDevice(
                    id: uid,
                    deviceID: id,
                    name: name,
                    category: inferCategory(name: name, transport: transport, isOutput: false),
                    isBuiltIn: isBuiltIn,
                    isBluetooth: isBluetooth,
                    isOutput: false,
                    isDefault: id == defaultInputID
                ))
            }
        }

        let sortRule: (StatusTrioAudioDevice, StatusTrioAudioDevice) -> Bool = { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            if lhs.isBuiltIn != rhs.isBuiltIn { return lhs.isBuiltIn }
            if lhs.isBluetooth != rhs.isBluetooth { return lhs.isBluetooth }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        return (outputs.sorted(by: sortRule), inputs.sorted(by: sortRule))
    }

    private static func readOutputVolumeAndMute(
        deviceID: AudioDeviceID
    ) -> (volume: Double, isMuted: Bool, canAdjustVolume: Bool) {
        let canAdjust = canSetOutputVolume(deviceID: deviceID)
        var volume = 0.0
        if let virtual = readFloatProperty(
            deviceID: deviceID,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioObjectPropertyScopeOutput,
            element: kAudioObjectPropertyElementMain
        ) {
            volume = clampedVolume(Double(virtual))
        } else if let mainScalar = readFloatProperty(
            deviceID: deviceID,
            selector: kAudioDevicePropertyVolumeScalar,
            scope: kAudioObjectPropertyScopeOutput,
            element: kAudioObjectPropertyElementMain
        ) {
            volume = clampedVolume(Double(mainScalar))
        } else {
            let channels = max(1, channelCount(deviceID: deviceID, scope: kAudioObjectPropertyScopeOutput))
            let scalars = (1...channels).compactMap { ch in
                readFloatProperty(
                    deviceID: deviceID,
                    selector: kAudioDevicePropertyVolumeScalar,
                    scope: kAudioObjectPropertyScopeOutput,
                    element: AudioObjectPropertyElement(ch)
                ).map(Double.init)
            }
            if !scalars.isEmpty {
                volume = clampedVolume(scalars.reduce(0, +) / Double(scalars.count))
            }
        }

        var muted = false
        if let muteMain = readUInt32Property(
            deviceID: deviceID,
            selector: kAudioDevicePropertyMute,
            scope: kAudioObjectPropertyScopeOutput,
            element: kAudioObjectPropertyElementMain
        ) {
            muted = muteMain != 0
        } else {
            let channels = max(1, channelCount(deviceID: deviceID, scope: kAudioObjectPropertyScopeOutput))
            let values = (1...channels).compactMap { ch in
                readUInt32Property(
                    deviceID: deviceID,
                    selector: kAudioDevicePropertyMute,
                    scope: kAudioObjectPropertyScopeOutput,
                    element: AudioObjectPropertyElement(ch)
                )
            }
            if !values.isEmpty {
                muted = values.allSatisfy { $0 != 0 }
            }
        }

        return (volume, muted, canAdjust)
    }

    private static func canSetOutputVolume(deviceID: AudioDeviceID) -> Bool {
        if isPropertySettable(
            deviceID: deviceID,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioObjectPropertyScopeOutput,
            element: kAudioObjectPropertyElementMain
        ) {
            return true
        }
        if isPropertySettable(
            deviceID: deviceID,
            selector: kAudioDevicePropertyVolumeScalar,
            scope: kAudioObjectPropertyScopeOutput,
            element: kAudioObjectPropertyElementMain
        ) {
            return true
        }
        let channels = max(1, channelCount(deviceID: deviceID, scope: kAudioObjectPropertyScopeOutput))
        return (1...channels).contains { ch in
            isPropertySettable(
                deviceID: deviceID,
                selector: kAudioDevicePropertyVolumeScalar,
                scope: kAudioObjectPropertyScopeOutput,
                element: AudioObjectPropertyElement(ch)
            )
        }
    }

    private static func writeOutputVolume(_ scalar: Float32, deviceID: AudioDeviceID) -> Bool {
        let target = Float32(clampedVolume(Double(scalar)))
        if isPropertySettable(
            deviceID: deviceID,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioObjectPropertyScopeOutput,
            element: kAudioObjectPropertyElementMain
        ) {
            var value = target
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectSetPropertyData(
                deviceID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value
            ) == noErr {
                return true
            }
        }

        if isPropertySettable(
            deviceID: deviceID,
            selector: kAudioDevicePropertyVolumeScalar,
            scope: kAudioObjectPropertyScopeOutput,
            element: kAudioObjectPropertyElementMain
        ) {
            var value = target
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectSetPropertyData(
                deviceID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value
            ) == noErr {
                return true
            }
        }

        let channels = max(1, channelCount(deviceID: deviceID, scope: kAudioObjectPropertyScopeOutput))
        var anySuccess = false
        for ch in 1...channels {
            let element = AudioObjectPropertyElement(ch)
            guard isPropertySettable(
                deviceID: deviceID,
                selector: kAudioDevicePropertyVolumeScalar,
                scope: kAudioObjectPropertyScopeOutput,
                element: element
            ) else { continue }
            var value = target
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: element
            )
            if AudioObjectSetPropertyData(
                deviceID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value
            ) == noErr {
                anySuccess = true
            }
        }
        return anySuccess
    }

    private static func writeOutputMute(_ muted: Bool, deviceID: AudioDeviceID) -> Bool {
        if isPropertySettable(
            deviceID: deviceID,
            selector: kAudioDevicePropertyMute,
            scope: kAudioObjectPropertyScopeOutput,
            element: kAudioObjectPropertyElementMain
        ) {
            var value: UInt32 = muted ? 1 : 0
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectSetPropertyData(
                deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value
            ) == noErr {
                return true
            }
        }

        let channels = max(1, channelCount(deviceID: deviceID, scope: kAudioObjectPropertyScopeOutput))
        var anySuccess = false
        for ch in 1...channels {
            let element = AudioObjectPropertyElement(ch)
            guard isPropertySettable(
                deviceID: deviceID,
                selector: kAudioDevicePropertyMute,
                scope: kAudioObjectPropertyScopeOutput,
                element: element
            ) else { continue }
            var value: UInt32 = muted ? 1 : 0
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: element
            )
            if AudioObjectSetPropertyData(
                deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value
            ) == noErr {
                anySuccess = true
            }
        }
        return anySuccess
    }

    private static func readInputMuteState(deviceID: AudioDeviceID) -> Bool {
        if let mainMute = readUInt32Property(
            deviceID: deviceID,
            selector: kAudioDevicePropertyMute,
            scope: kAudioObjectPropertyScopeInput,
            element: kAudioObjectPropertyElementMain
        ) {
            return mainMute != 0
        }
        let channels = max(1, channelCount(deviceID: deviceID, scope: kAudioObjectPropertyScopeInput))
        let mutes = (1...channels).compactMap { ch in
            readUInt32Property(
                deviceID: deviceID,
                selector: kAudioDevicePropertyMute,
                scope: kAudioObjectPropertyScopeInput,
                element: AudioObjectPropertyElement(ch)
            )
        }
        if !mutes.isEmpty {
            return mutes.allSatisfy { $0 != 0 }
        }
        if let scalar = readFloatProperty(
            deviceID: deviceID,
            selector: kAudioDevicePropertyVolumeScalar,
            scope: kAudioObjectPropertyScopeInput,
            element: kAudioObjectPropertyElementMain
        ) {
            return scalar <= 0.001
        }
        return false
    }

    private static func isPropertySettable(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement
    ) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr && settable.boolValue
    }

    private static func readFloatProperty(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement
    ) -> Float32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func readUInt32Property(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement
    ) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func channelCount(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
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
