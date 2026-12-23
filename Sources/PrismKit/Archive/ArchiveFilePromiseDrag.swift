// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct ArchiveInternalDragPayload: Codable, Equatable, Sendable {
    let tabID: UUID
    let entryPaths: [String]
}

enum ArchiveInternalDragPasteboard {
    static let pasteboardType = NSPasteboard.PasteboardType("io.github.lingcore.prismkit.archive-entry-paths")

    static func encode(_ payload: ArchiveInternalDragPayload) -> Data? {
        try? JSONEncoder().encode(payload)
    }

    static func decode(from pasteboard: NSPasteboard) -> ArchiveInternalDragPayload? {
        guard let data = pasteboard.data(forType: pasteboardType) else { return nil }
        return try? JSONDecoder().decode(ArchiveInternalDragPayload.self, from: data)
    }

    static func decode(from providers: [NSItemProvider], completion: @escaping @MainActor (ArchiveInternalDragPayload?) -> Void) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(pasteboardType.rawValue) }) else {
            return false
        }
        provider.loadDataRepresentation(forTypeIdentifier: pasteboardType.rawValue) { data, _ in
            let payload = data.flatMap { try? JSONDecoder().decode(ArchiveInternalDragPayload.self, from: $0) }
            Task { @MainActor in completion(payload) }
        }
        return true
    }
}

struct ArchiveFilePromiseItemPayload: Sendable {
    let tabID: UUID
    let entryPath: String
    let fileName: String
    let nodeKind: ArchiveNodeKind
    let isDirectory: Bool
    let isDiskImage: Bool
}

/// 同时暴露原生 `NSFilePromiseProvider`（支持拖出到访达 / 桌面 / `/Applications`）
/// 和内部 JSON 类型（支持窗内拖到 `/Applications` 安装区以及包内拖拽移动）。
final class ArchiveFilePromiseProvider: NSFilePromiseProvider {
    let itemPayload: ArchiveFilePromiseItemPayload
    let internalPayload: ArchiveInternalDragPayload?

    init(
        fileType: String,
        delegate: NSFilePromiseProviderDelegate,
        itemPayload: ArchiveFilePromiseItemPayload,
        internalPayload: ArchiveInternalDragPayload?
    ) {
        self.itemPayload = itemPayload
        self.internalPayload = internalPayload
        super.init(fileType: fileType, delegate: delegate)
        self.userInfo = itemPayload
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        var types = super.writableTypes(for: pasteboard)
        if internalPayload != nil && !types.contains(ArchiveInternalDragPasteboard.pasteboardType) {
            types.append(ArchiveInternalDragPasteboard.pasteboardType)
        }
        return types
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == ArchiveInternalDragPasteboard.pasteboardType, let internalPayload {
            return ArchiveInternalDragPasteboard.encode(internalPayload)
        }
        return super.pasteboardPropertyList(forType: type)
    }
}

final class ArchiveFilePromiseCoordinator: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    static let shared = ArchiveFilePromiseCoordinator()

    private let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "io.github.lingcore.prismkit.archive-file-promise"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    static func sanitizedPromiseFileName(for rawPath: String) -> String {
        let normalized = rawPath
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let components = normalized.split(separator: "/", omittingEmptySubsequences: true)
        var candidate = components.last.map(String.init) ?? normalized
        candidate = candidate
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.isEmpty || candidate == "." || candidate == ".." {
            return "Untitled"
        }
        return candidate
    }

    static func promiseUTTypeIdentifier(
        nodeKind: ArchiveNodeKind,
        isDirectory: Bool,
        fileName: String
    ) -> String {
        switch nodeKind {
        case .macAppBundle:
            return UTType.applicationBundle.identifier
        case .macInstallerPackage:
            return UTType(filenameExtension: "pkg")?.identifier ?? UTType.package.identifier
        case .folder, .applicationsSymlink:
            return UTType.folder.identifier
        case .file:
            if isDirectory { return UTType.folder.identifier }
            let ext = (fileName as NSString).pathExtension.lowercased()
            if !ext.isEmpty, let ut = UTType(filenameExtension: ext) {
                return ut.identifier
            }
            return UTType.data.identifier
        }
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        promiseQueue
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        if let custom = filePromiseProvider as? ArchiveFilePromiseProvider {
            return Self.sanitizedPromiseFileName(for: custom.itemPayload.fileName)
        }
        if let payload = filePromiseProvider.userInfo as? ArchiveFilePromiseItemPayload {
            return Self.sanitizedPromiseFileName(for: payload.fileName)
        }
        return "Untitled"
    }

    func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        let payload: ArchiveFilePromiseItemPayload?
        if let custom = filePromiseProvider as? ArchiveFilePromiseProvider {
            payload = custom.itemPayload
        } else {
            payload = filePromiseProvider.userInfo as? ArchiveFilePromiseItemPayload
        }
        guard let payload else {
            completionHandler(ArchiveEngineError.invalidArchivePath)
            return
        }

        Task {
            do {
                try await ArchiveController.shared.fulfillFilePromise(payload: payload, destinationURL: url)
                completionHandler(nil)
            } catch {
                completionHandler(error)
            }
        }
    }
}

/// 轻量 AppKit 拖拽源覆盖层：支持点击选中、`⌘` 多选、双击回调、右键菜单透传以及原生 `NSFilePromiseProvider` 单选/多选拖出。
struct ArchiveDragSourceOverlay: NSViewRepresentable {
    let tabID: UUID
    let primaryNode: ArchiveDisplayNode
    let dragItemsProvider: () -> [ArchiveFilePromiseItemPayload]
    let dragIconProvider: () -> NSImage
    let onSelect: (_ commandPressed: Bool) -> Void
    let onDoubleClick: () -> Void
    let onDragStarted: (() -> Void)?

    init(
        tabID: UUID,
        primaryNode: ArchiveDisplayNode,
        dragItemsProvider: @escaping () -> [ArchiveFilePromiseItemPayload],
        dragIconProvider: @escaping () -> NSImage,
        onSelect: @escaping (_ commandPressed: Bool) -> Void = { _ in },
        onDoubleClick: @escaping () -> Void = {},
        onDragStarted: (() -> Void)? = nil
    ) {
        self.tabID = tabID
        self.primaryNode = primaryNode
        self.dragItemsProvider = dragItemsProvider
        self.dragIconProvider = dragIconProvider
        self.onSelect = onSelect
        self.onDoubleClick = onDoubleClick
        self.onDragStarted = onDragStarted
    }

    func makeNSView(context: Context) -> ArchiveDragSourceNSView {
        let view = ArchiveDragSourceNSView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: ArchiveDragSourceNSView, context: Context) {
        update(nsView)
    }

    private func update(_ view: ArchiveDragSourceNSView) {
        view.tabID = tabID
        view.primaryNode = primaryNode
        view.dragItemsProvider = dragItemsProvider
        view.dragIconProvider = dragIconProvider
        view.onSelect = onSelect
        view.onDoubleClick = onDoubleClick
        view.onDragStarted = onDragStarted
    }
}

final class ArchiveDragSourceNSView: NSView, NSDraggingSource {
    var tabID: UUID = UUID()
    var primaryNode: ArchiveDisplayNode?
    var dragItemsProvider: (() -> [ArchiveFilePromiseItemPayload])?
    var dragIconProvider: (() -> NSImage)?
    var onSelect: ((_ commandPressed: Bool) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onDragStarted: (() -> Void)?

    private var mouseDownEvent: NSEvent?
    private var mouseDownLocation: NSPoint = .zero
    private var didStartDragging = false

    override var acceptsFirstResponder: Bool { false }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : [.copy, .move]
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        mouseDownLocation = convert(event.locationInWindow, from: nil)
        didStartDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDragging, let downEvent = mouseDownEvent else { return }
        let current = convert(event.locationInWindow, from: nil)
        let dx = current.x - mouseDownLocation.x
        let dy = current.y - mouseDownLocation.y
        guard hypot(dx, dy) >= 4 else { return }

        let payloads = dragItemsProvider?() ?? []
        guard !payloads.isEmpty else { return }

        didStartDragging = true
        onDragStarted?()

        let internalPayload = ArchiveInternalDragPayload(
            tabID: tabID,
            entryPaths: payloads.map(\.entryPath)
        )
        let icon = dragIconProvider?() ?? NSWorkspace.shared.icon(for: .data)
        icon.size = NSSize(width: 32, height: 32)

        let draggingItems: [NSDraggingItem] = payloads.enumerated().map { idx, payload in
            let utID = ArchiveFilePromiseCoordinator.promiseUTTypeIdentifier(
                nodeKind: payload.nodeKind,
                isDirectory: payload.isDirectory,
                fileName: payload.fileName
            )
            let provider = ArchiveFilePromiseProvider(
                fileType: utID,
                delegate: ArchiveFilePromiseCoordinator.shared,
                itemPayload: payload,
                internalPayload: idx == 0 ? internalPayload : nil
            )
            let item = NSDraggingItem(pasteboardWriter: provider)
            let origin = NSPoint(
                x: mouseDownLocation.x - 16 + CGFloat(min(idx, 3) * 4),
                y: mouseDownLocation.y - 16 - CGFloat(min(idx, 3) * 4)
            )
            item.setDraggingFrame(NSRect(origin: origin, size: NSSize(width: 32, height: 32)), contents: icon)
            return item
        }

        beginDraggingSession(with: draggingItems, event: downEvent, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            mouseDownEvent = nil
            didStartDragging = false
        }
        guard !didStartDragging else { return }
        if event.clickCount == 2 {
            onDoubleClick?()
        } else {
            onSelect?(event.modifierFlags.contains(.command))
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onSelect?(false)
        super.rightMouseDown(with: event)
    }
}
