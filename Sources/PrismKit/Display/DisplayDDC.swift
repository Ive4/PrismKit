// SPDX-License-Identifier: MIT

import CoreGraphics
import Darwin
import Foundation
import IOKit

/// DDC/CI VCP 控制码。
enum DisplayVCPCode: UInt8 {
    case brightness = 0x10
    case inputSource = 0x60
    case volume = 0x62
}

/// DDC/CI 标准显示器输入信号源（VCP 0x60）。
enum DisplayInputSource: UInt16, CaseIterable, Identifiable, Sendable {
    case displayPort1 = 0x0F
    case displayPort2 = 0x10
    case hdmi1 = 0x11
    case hdmi2 = 0x12
    case hdmi3 = 0x13
    case usbC = 0x1B

    var id: UInt16 { rawValue }

    var title: String {
        switch self {
        case .displayPort1: "DisplayPort 1"
        case .displayPort2: "DisplayPort 2"
        case .hdmi1: "HDMI 1"
        case .hdmi2: "HDMI 2"
        case .hdmi3: "HDMI 3"
        case .usbC: "USB-C"
        }
    }
}

/// 从显示器读取到的 VCP 当前值与最大值。
struct DDCValue: Equatable {
    let current: Int
    let max: Int

    var normalizedPercent: Int {
        guard max > 0 else { return min(100, Swift.max(0, current)) }
        return min(100, Swift.max(0, Int((Double(current) / Double(max) * 100.0).rounded())))
    }
}

/// Apple Silicon `IOAVService` DDC/CI 硬件调光与音量控制。
/// 动态加载 `IOKit` 中的 `IOAVService*` 符号；Intel Mac 或不支持 DDC/CI 的屏幕安全返回不支持，供上层回退到软件调光。
enum DisplayDDC {
    private static let ddcAddress: UInt32 = 0x37
    private static let ddcDataOffset: UInt32 = 0x51

    private final class ServiceBox: @unchecked Sendable {
        let ref: AnyObject
        var cachedMaxValues: [UInt8: Int] = [:]

        init(ref: AnyObject) {
            self.ref = ref
        }
    }

    private struct RegistryCandidate {
        let service: io_service_t
        let dispKey: String?
        let vendorID: UInt32?
        let modelID: UInt32?
        let serialNumber: UInt32?
    }

    private struct FramebufferMeta {
        let vendorID: UInt32?
        let modelID: UInt32?
        let serialNumber: UInt32?
    }

    private enum IOAVServiceSPI {
        typealias CreateWithServiceFn = @convention(c) (CFAllocator?, io_service_t) -> UnsafeMutableRawPointer?
        typealias ReadI2CFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
        typealias WriteI2CFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

        static let shared = LoadedSPI()

        struct LoadedSPI {
            let createWithService: CreateWithServiceFn?
            let readI2C: ReadI2CFn?
            let writeI2C: WriteI2CFn?

            var isAvailable: Bool {
                createWithService != nil && readI2C != nil && writeI2C != nil
            }

            init() {
                if let ptr = Self.resolveSymbol("IOAVServiceCreateWithService") {
                    self.createWithService = unsafeBitCast(ptr, to: CreateWithServiceFn.self)
                } else {
                    self.createWithService = nil
                }
                if let ptr = Self.resolveSymbol("IOAVServiceReadI2C") {
                    self.readI2C = unsafeBitCast(ptr, to: ReadI2CFn.self)
                } else {
                    self.readI2C = nil
                }
                if let ptr = Self.resolveSymbol("IOAVServiceWriteI2C") {
                    self.writeI2C = unsafeBitCast(ptr, to: WriteI2CFn.self)
                } else {
                    self.writeI2C = nil
                }
            }

            private static func resolveSymbol(_ symbol: String) -> UnsafeMutableRawPointer? {
                if let mainHandle = dlopen(nil, RTLD_LAZY), let ptr = dlsym(mainHandle, symbol) {
                    return ptr
                }
                if let ioKitHandle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
                   let ptr = dlsym(ioKitHandle, symbol) {
                    return ptr
                }
                return nil
            }
        }
    }

    private static let ioQueue = DispatchQueue(label: "com.prismkit.display.ddc")
    private static let cache = Locked<[CGDirectDisplayID: ServiceBox]>([:])

    // MARK: - Pure DDC/CI Packet Helpers (Testable)

    static func checksum(seed: UInt8 = 0x6E ^ 0x51, payload: [UInt8]) -> UInt8 {
        payload.reduce(seed) { $0 ^ $1 }
    }

    static func makeWritePacket(vcp: UInt8, value: UInt16) -> [UInt8] {
        let high = UInt8((value >> 8) & 0xFF)
        let low = UInt8(value & 0xFF)
        let body: [UInt8] = [0x84, 0x03, vcp, high, low]
        return body + [checksum(payload: body)]
    }

    static func makeReadRequestPacket(vcp: UInt8) -> [UInt8] {
        let body: [UInt8] = [0x82, 0x01, vcp]
        return body + [checksum(payload: body)]
    }

    static func parseReadReply(_ reply: [UInt8], expectedVCP: UInt8, allowZeroMax: Bool = false) -> DDCValue? {
        guard reply.count >= 11 else { return nil }
        guard reply[0] == 0x6E, reply[2] == 0x02, reply[3] == 0x00, reply[4] == expectedVCP else {
            return nil
        }
        let expected50 = reply[0..<10].reduce(UInt8(0x50), ^)
        let expected6F = reply[0..<10].reduce(UInt8(0x6F), ^)
        guard reply[10] == expected50 || reply[10] == expected6F else { return nil }

        let maxVal = (Int(reply[6]) << 8) | Int(reply[7])
        let curVal = (Int(reply[8]) << 8) | Int(reply[9])
        guard allowZeroMax || maxVal > 0 else { return nil }
        return DDCValue(current: curVal, max: maxVal)
    }

    // MARK: - Public Control API

    static func invalidateCache() {
        cache.set([:])
    }

    static func isSupported(displayID: CGDirectDisplayID) -> Bool {
        readVCP(.brightness, displayID: displayID) != nil
    }

    static func probe(displayID: CGDirectDisplayID) -> (brightness: DDCValue?, volume: DDCValue?) {
        guard CGDisplayIsBuiltin(displayID) == 0, IOAVServiceSPI.shared.isAvailable else {
            return (nil, nil)
        }
        let brightness = readVCP(.brightness, displayID: displayID)
        guard let brightness else {
            return (nil, nil)
        }
        let volume = readVCP(.volume, displayID: displayID)
        return (brightness, volume)
    }

    static func readBrightness(displayID: CGDirectDisplayID) -> Int? {
        readVCP(.brightness, displayID: displayID)?.normalizedPercent
    }

    @discardableResult
    static func setBrightness(_ percent: Int, displayID: CGDirectDisplayID) -> Bool {
        writeVCP(.brightness, percent: percent, displayID: displayID)
    }

    static func readVolume(displayID: CGDirectDisplayID) -> Int? {
        readVCP(.volume, displayID: displayID)?.normalizedPercent
    }

    @discardableResult
    static func setVolume(_ percent: Int, displayID: CGDirectDisplayID) -> Bool {
        writeVCP(.volume, percent: percent, displayID: displayID)
    }

    static func readInputSource(displayID: CGDirectDisplayID) -> UInt16? {
        guard let value = readVCP(.inputSource, displayID: displayID, allowZeroMax: true) else { return nil }
        return UInt16(clamping: max(0, value.current))
    }

    @discardableResult
    static func setInputSource(_ source: DisplayInputSource, displayID: CGDirectDisplayID) -> Bool {
        writeRawVCP(.inputSource, value: source.rawValue, displayID: displayID)
    }

    static func readVCP(_ code: DisplayVCPCode, displayID: CGDirectDisplayID, allowZeroMax: Bool = false) -> DDCValue? {
        guard CGDisplayIsBuiltin(displayID) == 0, IOAVServiceSPI.shared.isAvailable else { return nil }
        return ioQueue.sync {
            guard let box = serviceBox(for: displayID),
                  let readFn = IOAVServiceSPI.shared.readI2C,
                  let writeFn = IOAVServiceSPI.shared.writeI2C
            else { return nil }

            let ptr = Unmanaged.passUnretained(box.ref).toOpaque()
            var request = makeReadRequestPacket(vcp: code.rawValue)
            var reply = [UInt8](repeating: 0, count: 11)

            for _ in 0..<3 {
                usleep(10_000)
                let writeStatus = request.withUnsafeMutableBytes { reqRaw in
                    writeFn(ptr, ddcAddress, ddcDataOffset, reqRaw.baseAddress!, UInt32(reqRaw.count))
                }
                guard writeStatus == KERN_SUCCESS else {
                    usleep(25_000)
                    continue
                }
                usleep(40_000)
                let readStatus = reply.withUnsafeMutableBytes { repRaw in
                    readFn(ptr, ddcAddress, ddcDataOffset, repRaw.baseAddress!, UInt32(repRaw.count))
                }
                if readStatus == KERN_SUCCESS,
                   let value = parseReadReply(reply, expectedVCP: code.rawValue, allowZeroMax: allowZeroMax) {
                    if value.max > 0 {
                        box.cachedMaxValues[code.rawValue] = value.max
                    }
                    return value
                }
                usleep(25_000)
            }
            return nil
        }
    }

    @discardableResult
    static func writeVCP(_ code: DisplayVCPCode, percent: Int, displayID: CGDirectDisplayID) -> Bool {
        guard CGDisplayIsBuiltin(displayID) == 0, IOAVServiceSPI.shared.isAvailable else { return false }
        let clamped = min(100, max(0, percent))
        return ioQueue.sync {
            guard let box = serviceBox(for: displayID),
                  let writeFn = IOAVServiceSPI.shared.writeI2C
            else { return false }

            let maxVal = max(1, box.cachedMaxValues[code.rawValue] ?? 100)
            let rawValue = UInt16(min(maxVal, max(0, Int((Double(clamped) / 100.0 * Double(maxVal)).rounded()))))
            return writeRawLocked(code: code, rawValue: rawValue, box: box, writeFn: writeFn)
        }
    }

    @discardableResult
    static func writeRawVCP(_ code: DisplayVCPCode, value: UInt16, displayID: CGDirectDisplayID) -> Bool {
        guard CGDisplayIsBuiltin(displayID) == 0, IOAVServiceSPI.shared.isAvailable else { return false }
        return ioQueue.sync {
            guard let box = serviceBox(for: displayID),
                  let writeFn = IOAVServiceSPI.shared.writeI2C
            else { return false }
            return writeRawLocked(code: code, rawValue: value, box: box, writeFn: writeFn)
        }
    }

    private static func writeRawLocked(
        code: DisplayVCPCode,
        rawValue: UInt16,
        box: ServiceBox,
        writeFn: IOAVServiceSPI.WriteI2CFn
    ) -> Bool {
        var packet = makeWritePacket(vcp: code.rawValue, value: rawValue)
        let ptr = Unmanaged.passUnretained(box.ref).toOpaque()

        for _ in 0..<2 {
            usleep(10_000)
            let status = packet.withUnsafeMutableBytes { raw in
                writeFn(ptr, ddcAddress, ddcDataOffset, raw.baseAddress!, UInt32(raw.count))
            }
            if status == KERN_SUCCESS {
                return true
            }
            usleep(20_000)
        }
        return false
    }

    // MARK: - Service Matching

    private static func serviceBox(for displayID: CGDirectDisplayID) -> ServiceBox? {
        if let cached = cache.withLock({ $0[displayID] }) {
            return cached
        }
        guard let create = IOAVServiceSPI.shared.createWithService else { return nil }
        guard let service = matchIOAVRegistryService(for: displayID) else { return nil }
        defer { IOObjectRelease(service) }

        guard let rawPtr = create(kCFAllocatorDefault, service) else { return nil }
        let retained = Unmanaged<AnyObject>.fromOpaque(rawPtr).takeRetainedValue()
        let box = ServiceBox(ref: retained)
        cache.update { $0[displayID] = box }
        return box
    }

    private static func matchIOAVRegistryService(for displayID: CGDirectDisplayID) -> io_service_t? {
        guard CGDisplayIsBuiltin(displayID) == 0 else { return nil }

        let externalIDs = activeExternalDisplayIDs()
        guard let displayOrderIndex = externalIDs.firstIndex(of: displayID) else { return nil }

        let targetVendor = CGDisplayVendorNumber(displayID)
        let targetModel = CGDisplayModelNumber(displayID)
        let targetSerial = CGDisplaySerialNumber(displayID)

        let fbMap = readFramebufferMetaByDispKey()
        var candidates = collectExternalDCPAVCandidates(framebufferMeta: fbMap)
        guard !candidates.isEmpty else { return nil }

        func releaseAllExcept(_ kept: io_service_t?) {
            for item in candidates where item.service != kept {
                IOObjectRelease(item.service)
            }
            candidates.removeAll()
        }

        // 1. 优先按 Vendor + Model + Serial 精确匹配
        if targetVendor != 0 || targetModel != 0 {
            let exactSerialMatches = candidates.filter {
                $0.vendorID == targetVendor
                    && $0.modelID == targetModel
                    && targetSerial != 0
                    && $0.serialNumber == targetSerial
            }
            if let hit = exactSerialMatches.first {
                releaseAllExcept(hit.service)
                return hit.service
            }

            let vendorModelMatches = candidates.filter {
                $0.vendorID == targetVendor && ($0.modelID == targetModel || (($0.modelID ?? 0) & 0xFFFF) == (targetModel & 0xFFFF))
            }
            if vendorModelMatches.count == 1, let hit = vendorModelMatches.first {
                releaseAllExcept(hit.service)
                return hit.service
            }
            if vendorModelMatches.count > 1 {
                let sameHardwareDisplays = externalIDs.filter {
                    CGDisplayVendorNumber($0) == targetVendor && CGDisplayModelNumber($0) == targetModel
                }
                if let subIdx = sameHardwareDisplays.firstIndex(of: displayID), vendorModelMatches.indices.contains(subIdx) {
                    let hit = vendorModelMatches[subIdx]
                    releaseAllExcept(hit.service)
                    return hit.service
                }
            }
        }

        // 2. 只有一台外接屏与一个外接 AV 服务时直接对应，否则按外接索引顺序兜底
        if candidates.indices.contains(displayOrderIndex) {
            let hit = candidates[displayOrderIndex]
            releaseAllExcept(hit.service)
            return hit.service
        }

        releaseAllExcept(nil)
        return nil
    }

    private static func activeExternalDisplayIDs() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).filter {
            CGDisplayIsActive($0) != 0
                && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay
                && CGDisplayIsBuiltin($0) == 0
        }
    }

    private static func readFramebufferMetaByDispKey() -> [String: FramebufferMeta] {
        var result: [String: FramebufferMeta] = [:]
        for className in ["IOMobileFramebufferShim", "IOMobileFramebufferAP"] {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(iterator) }

            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                guard let meta = extractDisplayAttributesMeta(from: service),
                      let dispKey = ancestorDispKey(for: service) else { continue }
                if result[dispKey] == nil {
                    result[dispKey] = meta
                }
            }
        }
        return result
    }

    private static func collectExternalDCPAVCandidates(
        framebufferMeta: [String: FramebufferMeta]
    ) -> [RegistryCandidate] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var result: [RegistryCandidate] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            let location = (IORegistryEntryCreateCFProperty(service, "Location" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String)
            if location == "Embedded" {
                IOObjectRelease(service)
                continue
            }
            if let supported = IORegistryEntryCreateCFProperty(service, "IOAVServiceUserInterfaceSupported" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Bool, !supported {
                IOObjectRelease(service)
                continue
            }

            let dispKey = ancestorDispKey(for: service)
            var meta = extractEDIDOrAttributesMeta(from: service)
            if meta == nil, let dispKey, let fb = framebufferMeta[dispKey] {
                meta = fb
            }
            result.append(RegistryCandidate(
                service: service,
                dispKey: dispKey,
                vendorID: meta?.vendorID,
                modelID: meta?.modelID,
                serialNumber: meta?.serialNumber
            ))
        }
        return result
    }

    private static func ancestorDispKey(for service: io_registry_entry_t) -> String? {
        var current = service
        IOObjectRetain(current)
        for _ in 0..<8 {
            if let name = entryName(current) {
                let base = name.split(separator: ":", maxSplits: 1).first.map(String.init) ?? name
                let clean = base.split(separator: "@", maxSplits: 1).first.map(String.init) ?? base
                if clean.hasPrefix("disp") {
                    IOObjectRelease(current)
                    return clean
                }
            }
            var parent: io_registry_entry_t = 0
            let kr = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            IOObjectRelease(current)
            guard kr == KERN_SUCCESS, parent != 0 else { return nil }
            current = parent
        }
        IOObjectRelease(current)
        return nil
    }

    private static func extractEDIDOrAttributesMeta(from service: io_registry_entry_t) -> FramebufferMeta? {
        var current = service
        IOObjectRetain(current)
        for _ in 0..<6 {
            if let meta = extractDisplayAttributesMeta(from: current) ?? extractEDIDMeta(from: current) {
                IOObjectRelease(current)
                return meta
            }
            var parent: io_registry_entry_t = 0
            let kr = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            IOObjectRelease(current)
            guard kr == KERN_SUCCESS, parent != 0 else { return nil }
            current = parent
        }
        IOObjectRelease(current)
        return nil
    }

    private static func extractDisplayAttributesMeta(from entry: io_registry_entry_t) -> FramebufferMeta? {
        guard let attrs = IORegistryEntryCreateCFProperty(entry, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any],
              let product = attrs["ProductAttributes"] as? [String: Any]
        else { return nil }

        let vendor = (product["LegacyManufacturerID"] as? NSNumber)?.uint32Value
        let rawProductID = (product["ProductID"] as? NSNumber)?.uint64Value
        let model = rawProductID.map { UInt32($0 & 0xFFFF) }
        let serial = (product["SerialNumber"] as? NSNumber)?.uint32Value
        guard vendor != nil || model != nil else { return nil }
        return FramebufferMeta(vendorID: vendor, modelID: model, serialNumber: serial)
    }

    private static func extractEDIDMeta(from entry: io_registry_entry_t) -> FramebufferMeta? {
        for key in ["EDID", "IODisplayEDID"] {
            if let data = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Data, data.count >= 16 {
                let bytes = [UInt8](data)
                let vendor = (UInt32(bytes[8]) << 8) | UInt32(bytes[9])
                let model = UInt32(bytes[10]) | (UInt32(bytes[11]) << 8)
                let serial = UInt32(bytes[12])
                    | (UInt32(bytes[13]) << 8)
                    | (UInt32(bytes[14]) << 16)
                    | (UInt32(bytes[15]) << 24)
                return FramebufferMeta(vendorID: vendor, modelID: model, serialNumber: serial)
            }
        }
        return nil
    }

    private static func entryName(_ entry: io_registry_entry_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 128)
        guard IORegistryEntryGetName(entry, &buffer) == KERN_SUCCESS else { return nil }
        return String(cString: buffer)
    }
}
