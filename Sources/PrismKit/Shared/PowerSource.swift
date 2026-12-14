// SPDX-License-Identifier: MIT

import Foundation
import IOKit.ps

enum PowerSource {
    static func isOnBattery() -> Bool {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sourceType = IOPSGetProvidingPowerSourceType(blob)?.takeRetainedValue() as String? else {
            return false
        }
        return sourceType == kIOPSBatteryPowerValue
    }
}

/// 在主运行循环监听系统电源切换（插电 / 电池供电），零轮询开销。仅在主线程创建与销毁。
final class PowerSourceObserver {
    private var runLoopSource: CFRunLoopSource?
    private(set) var isOnBattery: Bool
    private let onChange: (Bool) -> Void

    init(onChange: @escaping (Bool) -> Void) {
        self.isOnBattery = PowerSource.isOnBattery()
        self.onChange = onChange

        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ rawContext in
            guard let rawContext else { return }
            let observer = Unmanaged<PowerSourceObserver>.fromOpaque(rawContext).takeUnretainedValue()
            observer.handleNotification()
        }, context)?.takeRetainedValue() {
            self.runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    deinit {
        stop()
    }

    func stop() {
        guard let source = runLoopSource else { return }
        runLoopSource = nil
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFRunLoopSourceInvalidate(source)
    }

    private func handleNotification() {
        let nowOnBattery = PowerSource.isOnBattery()
        guard nowOnBattery != isOnBattery else { return }
        isOnBattery = nowOnBattery
        onChange(nowOnBattery)
    }
}
