// SPDX-License-Identifier: MIT

import Foundation

/// 一条已绑定全局触发词的剪贴板片段。
struct SnippetTriggerEntry: Equatable, Sendable {
    let itemID: UUID
    let trigger: String
    let text: String
}

/// 供事件拦截线程无锁竞争读取的全局触发词快照。
struct SnippetTriggerSnapshot: Equatable, Sendable {
    var enabled = true
    /// 按 `trigger.count` 降序排列，确保更长的触发词优先匹配。
    var entries: [SnippetTriggerEntry] = []

    init(enabled: Bool = true, entries: [SnippetTriggerEntry] = []) {
        self.enabled = enabled
        self.entries = entries.sorted { lhs, rhs in
            if lhs.trigger.count != rhs.trigger.count {
                return lhs.trigger.count > rhs.trigger.count
            }
            return lhs.trigger < rhs.trigger
        }
    }
}

enum SnippetTriggerRegistry {
    static let shared = Locked(SnippetTriggerSnapshot())
}

/// 触发词合法性校验。
enum SnippetTriggerValidator {
    static let minLength = 2
    static let maxLength = 32

    enum ValidationError: Equatable, LocalizedError {
        case tooShort
        case tooLong
        case containsWhitespace
        case duplicate

        var errorDescription: String? {
            switch self {
            case .tooShort:
                L("触发词至少需要 2 个字符")
            case .tooLong:
                L("触发词最多 32 个字符")
            case .containsWhitespace:
                L("触发词不能包含空格或换行")
            case .duplicate:
                L("已有其他片段使用相同触发词")
            }
        }
    }

    static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func validate(_ raw: String, existing: [String]) -> Result<String, ValidationError> {
        let trimmed = normalize(raw)
        if trimmed.isEmpty { return .success("") }
        if trimmed.count < minLength { return .failure(.tooShort) }
        if trimmed.count > maxLength { return .failure(.tooLong) }
        if trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) {
            return .failure(.containsWhitespace)
        }
        if existing.contains(trimmed) {
            return .failure(.duplicate)
        }
        return .success(trimmed)
    }
}

/// 监听线程内的轻量滚动字符缓冲，命中触发词后立即清空并交由主线程展开。
struct SnippetTriggerBuffer {
    static let capacity = 64
    private var buffer: [Character] = []

    var currentText: String { String(buffer) }

    mutating func append(_ chars: String, snapshot: SnippetTriggerSnapshot) -> SnippetTriggerEntry? {
        guard snapshot.enabled, !snapshot.entries.isEmpty else {
            if !buffer.isEmpty { buffer.removeAll(keepingCapacity: true) }
            return nil
        }
        let filtered = chars.filter { ch in
            !ch.isNewline && !ch.unicodeScalars.allSatisfy { CharacterSet.controlCharacters.contains($0) }
        }
        guard !filtered.isEmpty else { return nil }

        buffer.append(contentsOf: filtered)
        if buffer.count > Self.capacity {
            buffer.removeFirst(buffer.count - Self.capacity)
        }
        let text = String(buffer)
        for entry in snapshot.entries where text.hasSuffix(entry.trigger) {
            buffer.removeAll(keepingCapacity: true)
            return entry
        }
        return nil
    }

    mutating func backspace() {
        if !buffer.isEmpty {
            buffer.removeLast()
        }
    }

    mutating func reset() {
        if !buffer.isEmpty {
            buffer.removeAll(keepingCapacity: true)
        }
    }
}
