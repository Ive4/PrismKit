// SPDX-License-Identifier: MIT

import AppKit
import QuickLookUI
import SwiftUI

enum ArchiveWindowShortcutAction: Equatable, Sendable {
    case quickLook
    case open
    case newTab
    case save
    case saveAs
    case closeTab
    case focusSearch
    case extractDefault
    case extractChooseFolder
    case deleteSelected
}

private final class ArchiveQuickLookDataSource: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    var urls: [URL] = []

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        urls.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        urls[index] as NSURL
    }
}

/// BetterZip 风格独立压缩工作台窗口控制器。
@MainActor
final class ArchiveWindowController: NSObject, NSWindowDelegate {
    static let shared = ArchiveWindowController()
    static let windowID = NSUserInterfaceItemIdentifier("PrismKitArchiveWorkbench")
    static let focusSearchNotification = Notification.Name("PrismKitArchiveFocusSearch")

    private var window: NSWindow?
    private var keyMonitor: Any?
    private let quickLookSource = ArchiveQuickLookDataSource()
    private var bypassDirtyGuardOnce = false
    var onOpenSettings: (() -> Void)?

    var isVisible: Bool { window?.isVisible == true }

    deinit {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    nonisolated static func shortcutAction(
        forKeyCode keyCode: UInt16,
        characters: String?,
        modifiers: NSEvent.ModifierFlags
    ) -> ArchiveWindowShortcutAction? {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)

        if flags.isEmpty && keyCode == 49 {
            return .quickLook
        }
        if flags.isEmpty && (keyCode == 51 || keyCode == 117) {
            return .deleteSelected
        }
        if flags == .command && (keyCode == 51 || keyCode == 117) {
            return .deleteSelected
        }

        guard let ch = characters?.lowercased() else { return nil }
        if flags == .command {
            switch ch {
            case "o": return .open
            case "n": return .newTab
            case "s": return .save
            case "w": return .closeTab
            case "f": return .focusSearch
            case "e": return .extractDefault
            default: return nil
            }
        }
        if flags == [.command, .shift] {
            switch ch {
            case "s": return .saveAs
            case "e": return .extractChooseFolder
            default: return nil
            }
        }
        return nil
    }

    func show(opening urls: [URL] = [], compressPreset: ArchiveCompressPreset? = nil, at pointer: CGPoint = NSEvent.mouseLocation) {
        let controller = ArchiveController.shared
        Task { await controller.refreshEngineAvailability() }

        if urls.isEmpty {
            controller.ensureInitialTabIfEmpty()
        } else if let compressPreset {
            controller.openNewDraftTab(prefilledFiles: urls, preset: compressPreset)
        } else {
            var archives: [URL] = []
            var regularItems: [URL] = []
            for url in urls {
                if ArchiveFormat.isExcludedSoftwareOrContainer(url) {
                    continue
                }
                if ArchiveFormat.detect(from: url) != nil {
                    archives.append(url)
                } else {
                    regularItems.append(url)
                }
            }
            for archiveURL in archives {
                controller.openArchive(url: archiveURL)
            }
            if !regularItems.isEmpty {
                controller.openNewDraftTab(prefilledFiles: regularItems)
            }
        }

        var center = false
        if window == nil {
            let root = ArchiveWorkbenchView(
                controller: controller,
                configStore: ConfigStore.shared,
                windowController: self
            )
            let host = NSHostingController(rootView: root)
            host.sizingOptions = []
            let window = NSWindow(contentViewController: host)
            window.title = L("压缩与解压工作台")
            window.identifier = Self.windowID
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.backgroundColor = NSColor(PrismColors.surfaceBase)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.minSize = NSSize(width: 920, height: 580)
            window.setFrameAutosaveName("ArchiveWorkbenchWindowV2")
            center = !window.setFrameUsingName("ArchiveWorkbenchWindowV2")
            if center {
                let defaultSize: NSSize
                if let visibleFrame = WindowPlacement.pointerScreen(at: pointer)?.visibleFrame ?? NSScreen.main?.visibleFrame {
                    defaultSize = NSSize(
                        width: min(1200, max(920, visibleFrame.width - 80)),
                        height: min(740, max(580, visibleFrame.height - 80))
                    )
                } else {
                    defaultSize = NSSize(width: 1200, height: 740)
                }
                window.setContentSize(defaultSize)
            }
            self.window = window
            installKeyboardShortcuts(for: window)
        }

        if let window {
            StandaloneWindowCoordinator.shared.register(window)
            if window.isMiniaturized { window.deminiaturize(nil) }
            WindowPlacement.place(window, on: WindowPlacement.pointerScreen(at: pointer), centered: center)
            Foreground.bring(window)
        }
    }

    func closeIfVisible() {
        window?.close()
    }

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.title = L("打开压缩包")
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            Task { @MainActor in
                for url in panel.urls {
                    ArchiveController.shared.openArchive(url: url)
                }
            }
        }
        if let window, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    func presentAddFilesPanel(for tabID: UUID, intoFolder folder: String) {
        let panel = NSOpenPanel()
        panel.title = L("添加文件或文件夹到压缩包")
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            Task { @MainActor in
                ArchiveController.shared.stageAdditions(panel.urls, intoFolder: folder, tabID: tabID)
            }
        }
        if let window, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    func presentSavePanel(for tab: ArchiveTabSession, closeTabOnSuccess: Bool = false) {
        let panel = NSSavePanel()
        panel.title = L("保存压缩包")
        let baseName = tab.archiveURL.map { ArchiveFormat.archiveBaseName(for: $0) } ?? L("归档")
        panel.nameFieldStringValue = "\(baseName).\(tab.selectedFormat.primaryExtension)"
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    try await ArchiveController.shared.saveTabAs(id: tab.id, destinationURL: url)
                    if closeTabOnSuccess {
                        _ = ArchiveController.shared.closeTab(id: tab.id, force: true)
                        if ArchiveController.shared.tabs.isEmpty {
                            self.bypassDirtyGuardOnce = true
                            self.window?.close()
                        }
                    }
                } catch {
                    ArchiveController.shared.saveErrorMessage = error.localizedDescription
                }
            }
        }
        if let window, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    func presentExtractFolderPanel(for tab: ArchiveTabSession, entryPaths: [String]?) {
        let panel = NSOpenPanel()
        panel.title = L("选择解压目标文件夹")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let folder = panel.url else { return }
            Task { @MainActor in
                await ArchiveController.shared.extractEntries(
                    tabID: tab.id,
                    entryPaths: entryPaths,
                    to: folder,
                    preset: nil
                )
            }
        }
        if let window, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    func triggerSave(for tab: ArchiveTabSession, forceSaveAs: Bool = false) {
        if forceSaveAs || tab.archiveURL == nil {
            presentSavePanel(for: tab)
        } else {
            Task {
                do {
                    try await ArchiveController.shared.saveTab(id: tab.id)
                } catch {
                    ArchiveController.shared.saveErrorMessage = error.localizedDescription
                }
            }
        }
    }

    func requestCloseTab(_ tab: ArchiveTabSession) {
        let controller = ArchiveController.shared
        if !tab.hasUnsavedChanges {
            _ = controller.closeTab(id: tab.id, force: true)
            if controller.tabs.isEmpty {
                bypassDirtyGuardOnce = true
                window?.close()
            }
            return
        }

        let alert = NSAlert()
        alert.messageText = String(format: L("是否保存对“%@”的修改？"), tab.title)
        alert.informativeText = L("关闭标签前可以立即写入压缩包或放弃未保存改动。")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("保存"))
        alert.addButton(withTitle: L("放弃改动"))
        alert.addButton(withTitle: L("取消"))

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            if tab.archiveURL == nil {
                presentSavePanel(for: tab, closeTabOnSuccess: true)
            } else {
                Task {
                    do {
                        try await controller.saveTab(id: tab.id)
                        _ = controller.closeTab(id: tab.id, force: true)
                        if controller.tabs.isEmpty {
                            self.bypassDirtyGuardOnce = true
                            self.window?.close()
                        }
                    } catch {
                        controller.saveErrorMessage = error.localizedDescription
                    }
                }
            }
        case .alertSecondButtonReturn:
            _ = controller.closeTab(id: tab.id, force: true)
            if controller.tabs.isEmpty {
                bypassDirtyGuardOnce = true
                window?.close()
            }
        default:
            break
        }
    }

    func previewSelectedEntries(in tab: ArchiveTabSession) {
        let selected = Array(tab.selectedEntryPaths)
        guard !selected.isEmpty else { return }
        if let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
            return
        }

        Task {
            do {
                let urls = try await ArchiveController.shared.prepareQuickLookURLs(tabID: tab.id, entryPaths: selected)
                guard !urls.isEmpty else { return }
                self.quickLookSource.urls = urls
                if let panel = QLPreviewPanel.shared() {
                    panel.dataSource = self.quickLookSource
                    panel.delegate = self.quickLookSource
                    panel.reloadData()
                    panel.makeKeyAndOrderFront(nil)
                }
            } catch {
                Log.archive.warning("QuickLook preview failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - Keyboard Shortcuts

    private func installKeyboardShortcuts(for window: NSWindow) {
        tearDownKeyboardMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            guard let self, let window, event.window === window else { return event }
            if window.attachedSheet != nil {
                return event
            }
            let isTypingInText = window.firstResponder is NSTextView
            guard let action = Self.shortcutAction(
                forKeyCode: event.keyCode,
                characters: event.charactersIgnoringModifiers,
                modifiers: event.modifierFlags
            ) else {
                return event
            }
            if isTypingInText && (action == .quickLook || action == .deleteSelected) {
                return event
            }
            self.handleShortcutAction(action)
            return nil
        }
    }

    private func handleShortcutAction(_ action: ArchiveWindowShortcutAction) {
        let controller = ArchiveController.shared
        switch action {
        case .open:
            presentOpenPanel()
        case .newTab:
            controller.openNewDraftTab()
        case .focusSearch:
            NotificationCenter.default.post(name: Self.focusSearchNotification, object: nil)
        case .save:
            if let tab = controller.activeTab {
                triggerSave(for: tab, forceSaveAs: false)
            }
        case .saveAs:
            if let tab = controller.activeTab {
                triggerSave(for: tab, forceSaveAs: true)
            }
        case .closeTab:
            if let tab = controller.activeTab {
                requestCloseTab(tab)
            } else {
                window?.close()
            }
        case .quickLook:
            if let tab = controller.activeTab {
                previewSelectedEntries(in: tab)
            }
        case .extractDefault:
            if let tab = controller.activeTab, tab.archiveURL != nil {
                let paths = tab.selectedEntryPaths.isEmpty ? nil : Array(tab.selectedEntryPaths)
                if ConfigStore.shared.config.archive.defaultExtractDestinationMode == .askEachTime {
                    presentExtractFolderPanel(for: tab, entryPaths: paths)
                } else {
                    Task {
                        await controller.extractEntries(tabID: tab.id, entryPaths: paths, to: nil, preset: nil)
                    }
                }
            }
        case .extractChooseFolder:
            if let tab = controller.activeTab, tab.archiveURL != nil {
                let paths = tab.selectedEntryPaths.isEmpty ? nil : Array(tab.selectedEntryPaths)
                presentExtractFolderPanel(for: tab, entryPaths: paths)
            }
        case .deleteSelected:
            if let tab = controller.activeTab, !tab.selectedEntryPaths.isEmpty, !tab.isReadOnly {
                controller.stageDeletions(tab.selectedEntryPaths, tabID: tab.id)
            }
        }
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === window else { return true }
        if bypassDirtyGuardOnce {
            bypassDirtyGuardOnce = false
            return true
        }
        let dirtyTabs = ArchiveController.shared.tabs.filter(\.hasUnsavedChanges)
        guard !dirtyTabs.isEmpty else { return true }

        let alert = NSAlert()
        alert.messageText = L("仍有未保存的压缩包改动")
        alert.informativeText = L("关闭工作台将丢失未保存的增删改操作，是否放弃改动并关闭？")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("继续编辑"))
        alert.addButton(withTitle: L("放弃关闭"))
        let res = alert.runModal()
        if res == .alertSecondButtonReturn {
            for tab in dirtyTabs {
                ArchiveController.shared.discardDraftChanges(tabID: tab.id)
            }
            return true
        }
        return false
    }

    private func tearDownKeyboardMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        tearDownKeyboardMonitor()
        if let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
        }
        if ArchiveController.isInstantiated {
            ArchiveController.shared.detachAllDMGsForWindowClose()
        }
        window?.delegate = nil
        window?.contentViewController = nil
        window = nil
        StandaloneWindowCoordinator.shared.unregister(closing)
        MemoryReclaimer.scheduleRelief()
    }
}
