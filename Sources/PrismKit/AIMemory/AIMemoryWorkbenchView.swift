// SPDX-License-Identifier: MIT

import SwiftUI

enum AIMemoryWorkbenchTab: String, CaseIterable, Identifiable, Sendable {
    case overview
    case inbox
    case search
    case review

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: L("概览与健康")
        case .inbox: L("收件箱")
        case .search: L("知识库检索")
        case .review: L("变更与红线")
        }
    }
}

/// Compatibility wrapper delegating to the modular AI Hub memory pages.
struct AIMemoryWorkbenchView: View {
    @ObservedObject var controller: AIMemoryController
    @Binding var config: AIMemoryConfig
    let onBackToSessions: () -> Void
    let onOpenMemorySettings: () -> Void
    let onOpenSession: (String) -> Void

    @StateObject private var inboxUI = AIMemoryInboxUIState()
    @StateObject private var knowledgeUI = AIMemoryKnowledgeUIState()
    @StateObject private var distillUI = AIMemoryDistillUIState()

    var body: some View {
        AIMemoryInboxView(
            memoryController: controller,
            sessionController: AISessionController.shared,
            memoryConfig: $config,
            ui: inboxUI,
            onOpenSession: onOpenSession,
            onOpenNote: { _ in }
        )
    }
}
