// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

/// 侧栏功能分组，按使用场景归纳 20 个设置页。
enum SettingsGroup: String, CaseIterable, Identifiable {
    case efficiency
    case devices
    case system

    var id: Self { self }

    var title: String {
        switch self {
        case .efficiency: L("效率工具")
        case .devices: L("设备与监控")
        case .system: L("系统")
        }
    }

    var tabs: [SettingsTab] {
        switch self {
        case .efficiency: [.capture, .recording, .clipboard, .fileSearch, .translation, .archive, .inputSource, .voiceInput, .aiCenter, .downloads]
        case .devices: [.display, .microphone, .performance, .battery, .statusTrio]
        case .system: [.cleaner, .keepAwake, .presentationMode, .quitGuard, .general]
        }
    }
}

/// 剪贴板设置页内的分段视图。
enum ClipboardSettingsSection: String, CaseIterable, Identifiable {
    case history
    case sync

    var id: Self { self }

    var title: String {
        switch self {
        case .history: L("本地历史")
        case .sync: L("跨设备共享")
        }
    }
}

enum SettingsTab: Hashable, CaseIterable, Identifiable {
    case capture, recording, clipboard, fileSearch, translation, archive, inputSource, voiceInput, aiCenter, downloads
    case display, microphone, performance, battery, statusTrio
    case cleaner, keepAwake, presentationMode, quitGuard, general

    var id: Self { self }

    /// 侧栏中的设置页（与分组顺序一致）。
    static let settings: [SettingsTab] = [
        .capture, .recording, .clipboard, .fileSearch, .translation, .archive, .inputSource, .voiceInput, .aiCenter, .downloads,
        .display, .microphone, .performance, .battery, .statusTrio,
        .cleaner, .keepAwake, .presentationMode, .quitGuard, .general,
    ]

    var group: SettingsGroup {
        switch self {
        case .capture, .recording, .clipboard, .fileSearch, .translation, .archive, .inputSource, .voiceInput, .aiCenter, .downloads: .efficiency
        case .display, .microphone, .performance, .battery, .statusTrio: .devices
        case .cleaner, .keepAwake, .presentationMode, .quitGuard, .general: .system
        }
    }

    /// 侧边栏里的名字
    var title: String {
        switch self {
        case .capture: L("截图")
        case .recording: L("录屏")
        case .clipboard: L("剪贴板")
        case .fileSearch: L("文件搜索")
        case .translation: L("翻译")
        case .archive: L("压缩与解压")
        case .inputSource: L("输入法")
        case .voiceInput: L("语音输入")
        case .aiCenter: L("AI 中心")
        case .downloads: L("下载工具")
        case .display: L("显示器")
        case .microphone: L("麦克风")
        case .performance: L("监控")
        case .battery: L("电池与充电")
        case .statusTrio: L("状态三合一")
        case .cleaner: L("清理与升级")
        case .keepAwake: L("防休眠")
        case .presentationMode: L("演示模式")
        case .quitGuard: L("防误触")
        case .general: L("通用")
        }
    }

    /// 页面顶部的标题
    var headline: String {
        switch self {
        case .capture: L("截图")
        case .recording: L("录屏与 GIF")
        case .clipboard: L("剪贴板历史")
        case .fileSearch: L("文件搜索")
        case .translation: L("翻译")
        case .archive: L("压缩与解压工作台")
        case .inputSource: L("输入法")
        case .voiceInput: L("语音输入")
        case .aiCenter: L("AI 中心")
        case .downloads: L("下载工具与共享引擎")
        case .display: L("显示器")
        case .microphone: L("麦克风")
        case .performance: L("监控")
        case .battery: L("电池与充电管理")
        case .statusTrio: L("状态三合一")
        case .cleaner: L("清理与升级")
        case .keepAwake: L("防休眠")
        case .presentationMode: L("演示/会议模式")
        case .quitGuard: L("防误触退出")
        case .general: L("通用")
        }
    }

    var symbol: String {
        switch self {
        case .capture: "viewfinder"
        case .recording: "record.circle.fill"
        case .clipboard: "doc.on.clipboard.fill"
        case .fileSearch: "doc.text.magnifyingglass"
        case .translation: "character.book.closed.fill"
        case .archive: "doc.zipper"
        case .inputSource: "character.cursor.ibeam"
        case .voiceInput: "waveform.and.mic"
        case .aiCenter: "cpu.fill"
        case .downloads: "arrow.down.circle.fill"
        case .display: "display"
        case .microphone: "mic.fill"
        case .performance: "gauge.with.dots.needle.50percent"
        case .battery: "battery.100percent.bolt"
        case .statusTrio: "switch.2"
        case .cleaner: "sparkles.rectangle.stack.fill"
        case .keepAwake: "cup.and.saucer.fill"
        case .presentationMode: "person.wave.2.fill"
        case .quitGuard: "hand.raised.fill"
        case .general: "gearshape.fill"
        }
    }

    var tint: Color {
        switch self {
        case .capture: .blue
        case .recording: .red
        case .clipboard: .orange
        case .fileSearch: .green
        case .translation: .indigo
        case .archive: .indigo
        case .inputSource: .pink
        case .voiceInput: .teal
        case .aiCenter: .purple
        case .downloads: .cyan
        case .display: .teal
        case .microphone: .red
        case .performance: .cyan
        case .battery: .green
        case .statusTrio: .blue
        case .cleaner: .mint
        case .keepAwake: .brown
        case .presentationMode: .indigo
        case .quitGuard: .purple
        case .general: .gray
        }
    }
}

/// 全应用范围内的全局快捷键槽位，供设置页统一检测跨页面热键冲突。
enum GlobalShortcutSlot: Hashable {
    case captureImage
    case captureText
    case captureScroll
    case captureColorPicker
    case startRecording
    case togglePins
    case clipboardOpen
    case clipboardPastePlain
    case translationOpen
    case translationSelection
    case translationCapture
    case toggleMicMute
    case togglePresentationMode
    case openCleaner
    case openArchive
    case openSettings
    case voiceInputToggle
    case openAIWorkbench
    case openDownloadWorkbench
}

extension AppConfig {
    /// 返回除指定槽位外，其余所有已配置的全局快捷键。
    func otherGlobalShortcuts(excluding slot: GlobalShortcutSlot) -> [WinShortcut] {
        let entries: [(GlobalShortcutSlot, WinShortcut?)] = [
            (.captureImage, keyboard.captureShortcut),
            (.captureText, keyboard.captureTextShortcut),
            (.captureScroll, capture.scrollCaptureShortcut),
            (.captureColorPicker, capture.colorPickerShortcut),
            (.startRecording, recording.shortcut),
            (.togglePins, capture.togglePinsShortcut),
            (.clipboardOpen, clipboard.openShortcut),
            (.clipboardPastePlain, clipboard.pastePlainShortcut),
            (.translationOpen, translation.openShortcut),
            (.translationSelection, translation.selectionShortcut),
            (.translationCapture, translation.captureShortcut),
            (.toggleMicMute, enhancements.toggleMicMuteShortcut),
            (.togglePresentationMode, enhancements.togglePresentationModeShortcut),
            (.openCleaner, cleaner.openShortcut),
            (.openArchive, archive.openShortcut),
            (.openSettings, general.openSettingsShortcut),
            (.voiceInputToggle, voiceInput.toggleShortcut),
            (.openAIWorkbench, aiCenter.openShortcut),
            (.openDownloadWorkbench, downloads.openShortcut),
        ]
        return entries.compactMap { $0.0 == slot ? nil : $0.1 }
    }
}

final class SettingsSelection: ObservableObject {
    @Published var tab: SettingsTab = .capture
    @Published var clipboardSection: ClipboardSettingsSection = .history
    /// 设置窗口现在看不看得见
    @Published var windowVisible = true
    /// 侧栏搜索框里的文字；不为空时侧栏显示搜索结果
    @Published var query = "" {
        didSet {
            guard query != oldValue else { return }
            selectedSearchIndex = 0
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                opened = nil
            }
        }
    }
    /// 键盘上下选择搜索结果时的当前索引
    @Published var selectedSearchIndex = 0
    /// 搜索结果里点开的那一项
    @Published var opened: SettingsItem.ID?
    /// 要滚过去并闪一下的那一项
    @Published var highlight: SettingsItem.ID?

    private var highlightToken: UInt64 = 0

    func open(_ item: SettingsItem) {
        opened = item.id
        if let section = SettingsItem.clipboardSection(for: item.id) {
            clipboardSection = section
        }
        reveal(item.id, in: item.tab)
    }

    /// 换到那一页，滚到那一项并闪一下
    func reveal(_ id: SettingsItem.ID, in tab: SettingsTab) {
        if let section = SettingsItem.clipboardSection(for: id) {
            clipboardSection = section
        }
        self.tab = tab
        highlightToken &+= 1
        let token = highlightToken
        highlight = id
        // 高亮闪一下就收，token 防止连续跳转时旧延时回调提前清除新高亮
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let self, self.highlightToken == token, self.highlight == id else { return }
            self.highlight = nil
        }
    }

    func moveSearchSelection(_ delta: Int, count: Int) {
        guard count > 0 else {
            selectedSearchIndex = 0
            return
        }
        let clamped = min(max(selectedSearchIndex, 0), count - 1)
        selectedSearchIndex = (clamped + (delta % count) + count) % count
    }

    func clearSearch() {
        query = ""
        selectedSearchIndex = 0
        opened = nil
    }
}

extension Notification.Name {
    /// 设置里点“现在试试”，打开文件搜索
    static let openFileSearch = Notification.Name("PrismKit.openFileSearch")
    /// 设置里点“现在试试”，打开翻译窗口
    static let openTranslation = Notification.Name("PrismKit.openTranslation")
    /// 设置里点击立即截图 / 屏幕取字 / 延时截图
    static let startCapture = Notification.Name("PrismKit.startCapture")
    /// 设置里点击选择区域录制 / 录制全屏
    static let startRecording = Notification.Name("PrismKit.startRecording")
    /// 设置里点击打开手机互传
    static let openPhoneShare = Notification.Name("PrismKit.openPhoneShare")
}
