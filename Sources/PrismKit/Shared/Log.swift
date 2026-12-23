// SPDX-License-Identifier: MIT

import os

/// 日志。用“控制台”应用按子系统 io.github.lingcore.winshun 过滤查看。
enum Log {
    private static let subsystem = "io.github.lingcore.winshun"

    static let app = Logger(subsystem: subsystem, category: "app")
    static let keyboard = Logger(subsystem: subsystem, category: "keyboard")
    static let mouse = Logger(subsystem: subsystem, category: "mouse")
    static let clipboard = Logger(subsystem: subsystem, category: "clipboard")
    static let capture = Logger(subsystem: subsystem, category: "capture")
    static let sync = Logger(subsystem: subsystem, category: "sync")
    static let cleaner = Logger(subsystem: subsystem, category: "cleaner")
    static let performance = Logger(subsystem: subsystem, category: "performance")
    static let battery = Logger(subsystem: subsystem, category: "battery")
    static let translation = Logger(subsystem: subsystem, category: "translation")
    static let statusTrio = Logger(subsystem: subsystem, category: "statusTrio")
    static let archive = Logger(subsystem: subsystem, category: "archive")
    static let appUpdate = Logger(subsystem: subsystem, category: "appUpdate")
    static let voice = Logger(subsystem: subsystem, category: "voice")
    static let ai = Logger(subsystem: subsystem, category: "ai")
    static let download = Logger(subsystem: subsystem, category: "download")
}
