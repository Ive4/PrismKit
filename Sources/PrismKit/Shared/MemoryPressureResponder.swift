// SPDX-License-Identifier: MIT

import Foundation

/// 监听 macOS 内核内存压力事件（warning / critical），在非关键告警时节流触发闲置缓存释放，critical 时立即释放。
@MainActor
final class MemoryPressureResponder {
    enum Level: Equatable {
        case warning
        case critical
    }

    private let warningThrottleInterval: TimeInterval
    private var source: DispatchSourceMemoryPressure?
    private var onPressure: (@MainActor (Level) -> Void)?
    private var lastWarningAt: TimeInterval?

    init(warningThrottleInterval: TimeInterval = 10) {
        self.warningThrottleInterval = warningThrottleInterval
    }

    deinit {
        source?.cancel()
        source = nil
    }

    func start(onPressure: @escaping @MainActor (Level) -> Void) {
        stop()
        self.onPressure = onPressure
        let pressureSource = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main
        )
        pressureSource.setEventHandler { [weak self, weak pressureSource] in
            guard let self, let pressureSource else { return }
            let flags = pressureSource.data
            let level: Level = flags.contains(.critical) ? .critical : .warning
            self.handleEvent(level: level)
        }
        source = pressureSource
        pressureSource.resume()
    }

    func stop() {
        source?.cancel()
        source = nil
        onPressure = nil
        lastWarningAt = nil
    }

    func handleEvent(level: Level, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let onPressure else { return }
        switch level {
        case .critical:
            onPressure(.critical)
        case .warning:
            if let lastWarningAt, now - lastWarningAt < warningThrottleInterval {
                return
            }
            lastWarningAt = now
            onPressure(.warning)
        }
    }
}
