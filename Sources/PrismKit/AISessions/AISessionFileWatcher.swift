// SPDX-License-Identifier: MIT

import CoreServices
import Foundation

/// Layer 1 filesystem watcher built on CoreServices FSEvents.
/// Watches only existing root directories, coalesces bursts over `debounceSeconds`,
/// and exposes `drainPendingDirtyPaths()` for synchronous polling fast-paths.
final class AISessionFileWatcher: @unchecked Sendable {
    private final class CallbackBox {
        weak var watcher: AISessionFileWatcher?
        init(watcher: AISessionFileWatcher) {
            self.watcher = watcher
        }
    }

    private struct State {
        var isActive: Bool = false
        var watchedPaths: [String] = []
        var pendingDirtyPaths: Set<String> = []
    }

    private let debounceSeconds: TimeInterval
    private let onDirtyPaths: @Sendable (Set<String>) -> Void
    private let queue = DispatchQueue(label: "io.github.lingcore.winshun.aisessions.filewatcher", qos: .utility)
    private let state = Locked(State())

    // Accessed exclusively on `queue`.
    private var stream: FSEventStreamRef?
    private var debounceWorkItem: DispatchWorkItem?

    init(debounceSeconds: TimeInterval = 1.5, onDirtyPaths: @escaping @Sendable (Set<String>) -> Void) {
        self.debounceSeconds = max(0.05, debounceSeconds)
        self.onDirtyPaths = onDirtyPaths
    }

    deinit {
        stop()
    }

    var isActive: Bool {
        state.withLock { $0.isActive }
    }

    func start(paths: [String]) {
        let normalized = Self.existingNormalizedPaths(paths)
        queue.sync {
            stopStreamLocked()
            guard !normalized.isEmpty else {
                state.update {
                    $0.watchedPaths = []
                    $0.isActive = false
                }
                return
            }
            startStreamLocked(paths: normalized)
        }
    }

    func updatePaths(_ paths: [String]) {
        let normalized = Self.existingNormalizedPaths(paths)
        queue.sync {
            let current = state.withLock { ($0.watchedPaths, $0.isActive) }
            if current.1 && current.0 == normalized {
                return
            }
            stopStreamLocked()
            guard !normalized.isEmpty else {
                state.update {
                    $0.watchedPaths = []
                    $0.isActive = false
                }
                return
            }
            startStreamLocked(paths: normalized)
        }
    }

    func stop() {
        queue.sync {
            cancelDebounceLocked()
            stopStreamLocked()
            state.update {
                $0.watchedPaths = []
                $0.isActive = false
            }
        }
    }

    func drainPendingDirtyPaths() -> Set<String> {
        queue.sync {
            cancelDebounceLocked()
            return state.update { s in
                let drained = s.pendingDirtyPaths
                s.pendingDirtyPaths.removeAll(keepingCapacity: true)
                return drained
            }
        }
    }

    // MARK: - Internal Stream Lifecycle (runs on `queue`)

    private func startStreamLocked(paths: [String]) {
        let box = CallbackBox(watcher: self)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(box).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                _ = Unmanaged<CallbackBox>.fromOpaque(pointer).retain()
                return UnsafeRawPointer(pointer)
            },
            release: { pointer in
                guard let pointer else { return }
                Unmanaged<CallbackBox>.fromOpaque(pointer).release()
            },
            copyDescription: nil
        )
        // Balance initial passRetained once FSEventStreamCreate calls retain (or immediately if it returns nil).
        defer { Unmanaged.passUnretained(box).release() }

        let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
            guard let info,
                  let watcher = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue().watcher,
                  numEvents > 0 else { return }
            let pathsArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
            var batch = Set<String>()
            batch.reserveCapacity(pathsArray.count)
            for idx in 0..<min(numEvents, pathsArray.count) {
                let flags = eventFlags[idx]
                // Skip purely metadata-unchanged events if any, but always keep root/rescan flags.
                let relevant = (flags & UInt32(
                    kFSEventStreamEventFlagItemCreated
                        | kFSEventStreamEventFlagItemModified
                        | kFSEventStreamEventFlagItemRenamed
                        | kFSEventStreamEventFlagItemRemoved
                        | kFSEventStreamEventFlagItemInodeMetaMod
                        | kFSEventStreamEventFlagMustScanSubDirs
                        | kFSEventStreamEventFlagRootChanged
                )) != 0
                if relevant || flags == 0 {
                    batch.insert(AISessionFileWatcher.canonicalPath(pathsArray[idx]))
                }
            }
            if !batch.isEmpty {
                watcher.enqueueDirtyPathsLocked(batch)
            }
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagUseCFTypes
        )
        let latency = min(0.2, debounceSeconds)
        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            state.update {
                $0.watchedPaths = []
                $0.isActive = false
            }
            return
        }

        FSEventStreamSetDispatchQueue(created, queue)
        let started = FSEventStreamStart(created)
        if !started {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            state.update {
                $0.watchedPaths = []
                $0.isActive = false
            }
            return
        }

        stream = created
        state.update {
            $0.watchedPaths = paths
            $0.isActive = true
        }
    }

    private func stopStreamLocked() {
        guard let current = stream else { return }
        stream = nil
        FSEventStreamStop(current)
        FSEventStreamInvalidate(current)
        FSEventStreamRelease(current)
    }

    private func cancelDebounceLocked() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
    }

    private func enqueueDirtyPathsLocked(_ paths: Set<String>) {
        state.update { s in
            s.pendingDirtyPaths.formUnion(paths)
        }
        cancelDebounceLocked()
        let delay = debounceSeconds
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.debounceWorkItem = nil
            let flushed = self.state.update { s -> Set<String> in
                let drained = s.pendingDirtyPaths
                s.pendingDirtyPaths.removeAll(keepingCapacity: true)
                return drained
            }
            if !flushed.isEmpty {
                self.onDirtyPaths(flushed)
            }
        }
        debounceWorkItem = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    static func canonicalPath(_ raw: String) -> String {
        URL(fileURLWithPath: raw).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func existingNormalizedPaths(_ paths: [String]) -> [String] {
        let fm = FileManager.default
        var seen = Set<String>()
        var result: [String] = []
        for raw in paths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let canonical = canonicalPath(trimmed)
            guard fm.fileExists(atPath: canonical), seen.insert(canonical).inserted else { continue }
            result.append(canonical)
        }
        return result.sorted()
    }
}
