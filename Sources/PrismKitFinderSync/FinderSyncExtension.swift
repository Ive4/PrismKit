// SPDX-License-Identifier: MIT

import AppKit
import FinderSync
import Foundation
import os

@objc(FinderSyncExtension)
final class FinderSyncExtension: FIFinderSync {
    private static let logger = Logger(subsystem: "io.github.lingcore.winshun.FinderSync", category: "menu")
    private static let excludedExtensions: Set<String> = [
        "app", "pkg", "mpkg", "ipa", "xip",
        "docx", "xlsx", "pptx", "epub", "jar", "apk", "vsix"
    ]
    private static let diskImageExtensions: Set<String> = ["dmg"]
    private static let standardArchiveExtensions: Set<String> = [
        "zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "tbz", "tbz2",
        "xz", "txz", "zst", "tzst", "iso", "cab", "wim", "001"
    ]

    private var lastMenuURLs: [URL] = []

    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let targetURLs = resolveTargetURLs(for: menuKind)
        lastMenuURLs = targetURLs
        guard !targetURLs.isEmpty else { return nil }

        let nonExcluded = targetURLs.filter { !Self.isExcludedURL($0) }
        let isChinese = Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? true

        let menu = NSMenu(title: "PrismKit")
        menu.addItem(makeItem(
            title: isChinese ? "使用 PrismKit 压缩" : "Compress with PrismKit",
            symbol: "doc.zipper",
            action: #selector(handleCompress(_:))
        ))

        guard !nonExcluded.isEmpty else {
            return menu
        }

        let hasDMG = nonExcluded.contains { Self.isDiskImageURL($0) }
        let hasStandardArchive = nonExcluded.contains { Self.isStandardArchiveURL($0) }

        if hasDMG {
            menu.addItem(makeItem(
                title: isChinese ? "用 PrismKit 预览 / 安装镜像" : "Preview / Install Image in PrismKit",
                symbol: "opticaldiscdrive",
                action: #selector(handleOpenWorkbench(_:))
            ))
        }

        if hasStandardArchive {
            menu.addItem(makeItem(
                title: isChinese ? "使用 PrismKit 解压到当前目录" : "Extract Here with PrismKit",
                symbol: "arrow.up.bin",
                action: #selector(handleExtract(_:))
            ))
        }

        if !hasDMG || hasStandardArchive {
            menu.addItem(makeItem(
                title: isChinese ? "在 PrismKit 工作台中打开" : "Open in PrismKit Archive Workbench",
                symbol: "archivebox",
                action: #selector(handleOpenWorkbench(_:))
            ))
        }

        return menu
    }

    @objc private func handleCompress(_ sender: Any?) {
        let urls = activeSelectionURLs()
        Self.logger.notice("handleCompress triggered with \(urls.count) item(s)")
        guard !urls.isEmpty else { return }
        dispatchAction("compress", urls: urls)
    }

    @objc private func handleExtract(_ sender: Any?) {
        let urls = activeSelectionURLs().filter { Self.isStandardArchiveURL($0) && !Self.isExcludedURL($0) }
        Self.logger.notice("handleExtract triggered with \(urls.count) item(s)")
        guard !urls.isEmpty else { return }
        dispatchAction("extract", urls: urls)
    }

    @objc private func handleOpenWorkbench(_ sender: Any?) {
        let urls = activeSelectionURLs()
        Self.logger.notice("handleOpenWorkbench triggered with \(urls.count) item(s)")
        guard !urls.isEmpty else { return }
        dispatchAction("open", urls: urls)
    }

    private func resolveTargetURLs(for menuKind: FIMenuKind) -> [URL] {
        let controller = FIFinderSyncController.default()
        let selected = controller.selectedItemURLs() ?? []
        switch menuKind {
        case .contextualMenuForItems:
            return !selected.isEmpty ? selected : (controller.targetedURL().map { [$0] } ?? [])
        case .contextualMenuForContainer, .toolbarItemMenu:
            return !selected.isEmpty ? selected : (controller.targetedURL().map { [$0] } ?? [])
        case .contextualMenuForSidebar:
            return controller.targetedURL().map { [$0] } ?? []
        @unknown default:
            return selected
        }
    }

    private func activeSelectionURLs() -> [URL] {
        let controller = FIFinderSyncController.default()
        if let selected = controller.selectedItemURLs(), !selected.isEmpty {
            return selected
        }
        if let targeted = controller.targetedURL() {
            return [targeted]
        }
        return lastMenuURLs
    }

    private func dispatchAction(_ op: String, urls: [URL]) {
        var components = URLComponents()
        components.scheme = "prismkit"
        components.host = "archive-action"
        var items: [URLQueryItem] = [URLQueryItem(name: "op", value: op)]
        for url in urls {
            items.append(URLQueryItem(name: "p", value: url.path))
        }
        components.queryItems = items
        guard let actionURL = components.url else { return }
        let ok = NSWorkspace.shared.open(actionURL)
        Self.logger.notice("NSWorkspace.open(\(op, privacy: .public)) -> \(ok)")
    }

    private func makeItem(title: String, symbol: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            image.isTemplate = true
            item.image = image
        }
        return item
    }

    private static func isExcludedURL(_ url: URL) -> Bool {
        excludedExtensions.contains(url.pathExtension.lowercased())
    }

    private static func isDiskImageURL(_ url: URL) -> Bool {
        diskImageExtensions.contains(url.pathExtension.lowercased())
    }

    private static func isStandardArchiveURL(_ url: URL) -> Bool {
        if isExcludedURL(url) || isDiskImageURL(url) { return false }
        let ext = url.pathExtension.lowercased()
        if standardArchiveExtensions.contains(ext) {
            return true
        }
        let lowerName = url.lastPathComponent.lowercased()
        return lowerName.hasSuffix(".tar.gz")
            || lowerName.hasSuffix(".tar.xz")
            || lowerName.hasSuffix(".tar.bz2")
            || lowerName.hasSuffix(".tar.zst")
    }
}
