// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

// MARK: - AI Hub Navigation Types

enum AIHubPage: String, CaseIterable, Identifiable, Sendable {
    case overview
    case sessions
    case inbox
    case knowledge
    case distill
    case context
    case devices
    case integrations
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: L("概览")
        case .sessions: L("全部会话")
        case .inbox: L("收件箱")
        case .knowledge: L("知识库")
        case .distill: L("整理")
        case .context: L("上下文")
        case .devices: L("设备")
        case .integrations: L("接入")
        case .settings: L("设置")
        }
    }

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .sessions: "bubble.left.and.text.bubble.right"
        case .inbox: "tray"
        case .knowledge: "book.closed"
        case .distill: "sparkles"
        case .context: "square.3.layers.3d"
        case .devices: "laptopcomputer.and.iphone"
        case .integrations: "powerplug"
        case .settings: "gearshape"
        }
    }

    var shortcutHint: String? {
        switch self {
        case .overview: "⌘1"
        case .sessions: "⌘2"
        case .inbox: "⌘3"
        case .knowledge: "⌘4"
        case .distill: "⌘5"
        case .context: "⌘6"
        case .settings: "⌘,"
        default: nil
        }
    }
}

enum AIHubSettingsSection: String, CaseIterable, Identifiable, Sendable {
    case general
    case sources
    case sync
    case memory
    case runner
    case reading

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: L("通用")
        case .sources: L("采集与隐私")
        case .sync: L("同步与网络")
        case .memory: L("记忆与知识库")
        case .runner: L("整理执行器")
        case .reading: L("阅读与导出")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .sources: "antenna.radiowaves.left.and.right"
        case .sync: "wifi"
        case .memory: "book.closed"
        case .runner: "sparkles"
        case .reading: "eye"
        }
    }

    init(legacyTab: AISessionInWindowSettingsTab) {
        switch legacyTab {
        case .sources: self = .sources
        case .gateway: self = .sync
        case .network: self = .sync
        case .reading: self = .reading
        case .memory: self = .memory
        }
    }

    var legacyTab: AISessionInWindowSettingsTab {
        switch self {
        case .general, .sources: .sources
        case .sync: .network
        case .memory, .runner: .memory
        case .reading: .reading
        }
    }
}

struct AIHubDistillSheetTarget: Identifiable, Sendable {
    var id: String { "\(session.globalID)#\(turn?.turnIndex ?? -1)" }
    let session: CanonicalSession
    let turn: CanonicalTurn?
}

struct AIHubPairSheetTarget: Identifiable, Sendable {
    var id: String { discoveredNode?.id ?? "manual" }
    let discoveredNode: DiscoveredSessionNode?
}

// MARK: - Formatting & Helpers

enum AIHubFormatter {
    private static let relative = Locked<RelativeDateTimeFormatter>({
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }())

    private static let timeOnly = Locked<DateFormatter>({
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }())

    private static let monthDay = Locked<DateFormatter>({
        let f = DateFormatter()
        f.dateFormat = "MM-dd"
        return f
    }())

    private static let weekdayMonthDay = Locked<DateFormatter>({
        let f = DateFormatter()
        f.dateFormat = "EEE MM-dd"
        return f
    }())

    private static let full = Locked<DateFormatter>({
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }())

    private static let headerDate = Locked<DateFormatter>({
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hans_CN")
        f.setLocalizedDateFormatFromTemplate("MMMdEEEE")
        return f
    }())

    private static let headerDateEN = Locked<DateFormatter>({
        let f = DateFormatter()
        f.dateFormat = "EEE, MMM d"
        return f
    }())

    static func todayHeaderString() -> String {
        let now = Date()
        let isEnglish = Locale.preferredLanguages.first?.hasPrefix("en") == true
            && UserDefaults.standard.string(forKey: "appLanguage") != "zh-Hans"
        if isEnglish {
            return headerDateEN.withLock { $0.string(from: now) }
        }
        return headerDate.withLock { $0.string(from: now) }
    }

    static func relativeString(from date: Date) -> String {
        relative.withLock { $0.localizedString(for: date, relativeTo: Date()) }
    }

    static func relativeString(fromMs ms: Int64) -> String {
        guard ms > 0 else { return "—" }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        return relativeString(from: date)
    }

    static func clockString(fromMs ms: Int64) -> String {
        guard ms > 0 else { return "—" }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        return timeOnly.withLock { $0.string(from: date) }
    }

    static func shortDateString(fromMs ms: Int64) -> String {
        guard ms > 0 else { return "—" }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        if Calendar.current.isDateInToday(date) {
            return timeOnly.withLock { $0.string(from: date) }
        }
        return monthDay.withLock { $0.string(from: date) }
    }

    static func fullString(fromMs ms: Int64) -> String {
        guard ms > 0 else { return "—" }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        return full.withLock { $0.string(from: date) }
    }

    static func dayBucketTitle(fromMs ms: Int64) -> String {
        guard ms > 0 else { return L("更早") }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        let cal = Calendar.current
        if cal.isDateInToday(date) { return L("今天") }
        if cal.isDateInYesterday(date) { return L("昨天") }
        if let days = cal.dateComponents([.day], from: date, to: Date()).day, days <= 6 {
            return weekdayMonthDay.withLock { $0.string(from: date) }
        }
        return monthDay.withLock { $0.string(from: date) }
    }

    static func dayBucketKey(fromMs ms: Int64) -> String {
        guard ms > 0 else { return "0000-00-00" }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    static func compactCount(_ value: Int) -> String {
        if value >= 1000 {
            let k = Double(value) / 1000.0
            return String(format: "%.1fk", k)
        }
        return "\(value)"
    }

    static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        if mins > 0 {
            return String(format: "%dm%02ds", mins, secs)
        }
        return String(format: "0:%02d", secs)
    }

    static func formatTimer(_ seconds: Int) -> String {
        let total = max(0, seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func platformSymbol(_ platform: String) -> String {
        switch platform.lowercased() {
        case "windows": "desktopcomputer"
        case "linux": "server.rack"
        default: "laptopcomputer"
        }
    }

    static func platformLabel(_ platform: String) -> String {
        switch platform.lowercased() {
        case "windows": "Windows"
        case "linux": "Linux"
        case "darwin", "macos": "macOS"
        default: platform.isEmpty ? "macOS" : platform
        }
    }

    static func toolMonogram(for tool: String) -> String {
        switch tool.lowercased() {
        case "antigravity": return "AG"
        case "claude": return "CC"
        case "codex": return "CX"
        case "t3code": return "T3"
        case "alma": return "AL"
        case "gemini": return "GM"
        case "opencode": return "OC"
        case "cursor": return "CR"
        case "windsurf": return "WS"
        case "pi": return "PI"
        case "amp": return "AM"
        case "hermes": return "HM"
        case "aider": return "AD"
        case "manual": return "ME"
        default:
            let clean = tool.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.count >= 2 {
                return String(clean.prefix(2)).uppercased()
            }
            return clean.isEmpty ? "··" : clean.uppercased()
        }
    }

    static func shortFilePath(_ path: String, maxComponents: Int = 2) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let parts = trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        guard !parts.isEmpty else { return trimmed }
        return parts.suffix(max(1, maxComponents)).joined(separator: "/")
    }

    static func abbreviatePath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return (trimmed as NSString).abbreviatingWithTildeInPath
    }

    static func copy(_ string: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(string, forType: .string)
    }

    static func revealInFinder(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return true
    }

    static func openFile(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        return NSWorkspace.shared.open(url)
    }
}

// MARK: - Titlebar Drag & Double-Click Zoom Area

struct AIHubTitlebarDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> AIHubTitlebarDragNSView {
        AIHubTitlebarDragNSView()
    }

    func updateNSView(_ nsView: AIHubTitlebarDragNSView, context: Context) {}
}

final class AIHubTitlebarDragNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if window.styleMask.contains(.fullScreen) { return }
        if event.clickCount == 2 {
            let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
            switch action {
            case "Minimize":
                window.miniaturize(nil)
            case "None":
                break
            default:
                window.performZoom(nil)
            }
            return
        }
        window.performDrag(with: event)
    }
}

// MARK: - Borderless Page Header

struct AIHubPageHeader<Actions: View>: View {
    let title: String
    var subtitle: String = ""
    @ViewBuilder let actions: () -> Actions

    init(
        title: String,
        subtitle: String = "",
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.title = title
        self.subtitle = subtitle
        self.actions = actions
    }

    var body: some View {
        HStack(alignment: .center, spacing: PrismSpacing.medium) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(PrismTypography.pageTitle)
                    .foregroundStyle(PrismColors.textPrimary)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(PrismTypography.callout)
                        .foregroundStyle(PrismColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            actions()
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 28)
        .padding(.top, 22)
        .padding(.bottom, 14)
        .background(AIHubTitlebarDragArea())
    }
}

extension AIHubPageHeader where Actions == EmptyView {
    init(title: String, subtitle: String = "") {
        self.init(title: title, subtitle: subtitle, actions: { EmptyView() })
    }
}

// MARK: - Flat Hairline Card

struct AIHubCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(PrismColors.surfaceCard))
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }
}

struct AIHubCardHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var showBottomDivider: Bool = true
    @ViewBuilder let trailing: () -> Trailing

    init(
        title: String,
        subtitle: String? = nil,
        showBottomDivider: Bool = true,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.showBottomDivider = showBottomDivider
        self.trailing = trailing
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: PrismSpacing.xSmall) {
                Text(title)
                    .font(PrismTypography.headline)
                    .foregroundStyle(PrismColors.textPrimary)
                    .lineLimit(1)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(PrismColors.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: PrismSpacing.xSmall)

                trailing()
            }
            .padding(.horizontal, PrismSpacing.medium)
            .frame(minHeight: 44)

            if showBottomDivider {
                Rectangle()
                    .fill(PrismColors.borderSubtle)
                    .frame(height: 0.5)
            }
        }
    }
}

extension AIHubCardHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, showBottomDivider: Bool = true) {
        self.init(title: title, subtitle: subtitle, showBottomDivider: showBottomDivider, trailing: { EmptyView() })
    }
}

struct AIHubCardLinkButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HoverReader { hovering in
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                    .underline(hovering)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Segmented Control (Zero @State)

struct AIHubSegmentOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    var badgeCount: Int? = nil
    var badgeIsWarning: Bool = false

    var id: Value { value }
}

struct AIHubSegmentedControl<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [AIHubSegmentOption<Value>]
    var compact: Bool = false
    var fillWidth: Bool = false

    var body: some View {
        let trackShape = Capsule(style: .continuous)
        HStack(spacing: 1) {
            ForEach(options) { option in
                let isSelected = selection == option.value
                Button {
                    selection = option.value
                } label: {
                    HoverReader { hovering in
                        HStack(spacing: 4) {
                            Text(option.title)
                                .font(.system(size: compact ? 11.5 : 12, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                            if let count = option.badgeCount, count > 0 {
                                Text("\(count)")
                                    .font(PrismTypography.numbers(10.5, weight: .semibold))
                                    .foregroundStyle(option.badgeIsWarning ? PrismColors.statusCheckText : PrismColors.textTertiary)
                            }
                        }
                        .foregroundStyle(isSelected || hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                        .padding(.horizontal, compact ? 9 : 12)
                        .padding(.vertical, compact ? 3 : 4)
                        .frame(maxWidth: fillWidth ? .infinity : nil)
                        .background {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(PrismColors.surfaceRaised)
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                            .allowsHitTesting(false)
                                    )
                            }
                        }
                        .contentShape(Capsule(style: .continuous))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(trackShape.fill(PrismColors.fillSecondary))
        .overlay(
            trackShape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }
}

// MARK: - Chips, Monograms & Keycaps

struct AIHubChipButton: View {
    let title: String
    var symbol: String? = nil
    var count: Int? = nil
    var isSelected: Bool
    var showChevron: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HoverReader { hovering in
                HStack(spacing: 4.5) {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    if let count {
                        Text("\(count)")
                            .font(PrismTypography.numbers(10.5, weight: .medium))
                            .opacity(isSelected ? 0.72 : 0.65)
                    }
                    if showChevron {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .opacity(0.75)
                    }
                }
                .foregroundStyle(isSelected ? PrismColors.onActionPrimary : (hovering ? PrismColors.textPrimary : PrismColors.textSecondary))
                .padding(.horizontal, 10)
                .padding(.trailing, showChevron ? 7 : 10)
                .frame(height: 24)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? PrismColors.actionPrimary : (hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary))
                )
                .contentShape(Capsule(style: .continuous))
            }
        }
        .buttonStyle(.plain)
    }
}

struct AIHubSubChipButton: View {
    let title: String
    var count: Int? = nil
    var isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HoverReader { hovering in
                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                    if let count {
                        Text("\(count)")
                            .font(PrismTypography.numbers(10.5, weight: .regular))
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                }
                .foregroundStyle(isSelected || hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? PrismColors.fillSecondary : (hovering ? PrismColors.surfaceCardHover : Color.clear))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(isSelected ? PrismColors.borderStrong : PrismColors.borderSubtle, lineWidth: 0.5)
                        .allowsHitTesting(false)
                )
                .contentShape(Capsule(style: .continuous))
            }
        }
        .buttonStyle(.plain)
    }
}

struct AIHubToolMark: View {
    enum Size {
        case regular
        case small
        case mini

        var side: CGFloat {
            switch self {
            case .regular: 20
            case .small: 16
            case .mini: 14
            }
        }

        var fontSize: CGFloat {
            switch self {
            case .regular: 9
            case .small: 7.5
            case .mini: 6.5
            }
        }

        var radius: CGFloat {
            switch self {
            case .regular: 5
            case .small: 4
            case .mini: 3
            }
        }
    }

    let tool: String
    var size: Size = .regular

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size.radius, style: .continuous)
        Group {
            if tool.lowercased() == "manual" {
                Image(systemName: "person")
                    .font(.system(size: size.fontSize + 1.5, weight: .semibold))
            } else {
                Text(verbatim: AIHubFormatter.toolMonogram(for: tool))
                    .font(.system(size: size.fontSize, weight: .bold))
            }
        }
        .foregroundStyle(PrismColors.textSecondary)
        .frame(width: size.side, height: size.side)
        .background(shape.fill(PrismColors.fillSecondary))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
        .help(tool.lowercased() == "manual" ? L("手动") : AISessionToolCatalog.displayName(for: tool))
    }
}

struct AIHubOSIconBox: View {
    enum Size {
        case small
        case regular
        case large

        var side: CGFloat {
            switch self {
            case .small: 26
            case .regular: 34
            case .large: 48
            }
        }

        var iconSize: CGFloat {
            switch self {
            case .small: 12.5
            case .regular: 15
            case .large: 21
            }
        }

        var radius: CGFloat {
            switch self {
            case .small: PrismRadius.sm
            case .regular: PrismRadius.md
            case .large: 12
            }
        }
    }

    let symbol: String
    var size: Size = .regular
    var tint: Color = PrismColors.textSecondary

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size.radius, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: size.iconSize, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size.side, height: size.side)
            .background(shape.fill(PrismColors.fillSecondary))
    }
}

struct AIHubKeycap: View {
    let label: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.xs, style: .continuous)
        Text(verbatim: label)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(PrismColors.textTertiary)
            .padding(.horizontal, 4.5)
            .frame(minWidth: 18, minHeight: 17)
            .background(shape.fill(PrismColors.surfaceCard))
            .overlay(
                shape.strokeBorder(PrismColors.borderStrong, lineWidth: 0.75)
                    .allowsHitTesting(false)
            )
    }
}

struct AIHubStatusDot: View {
    enum Level {
        case ok
        case warn
        case off

        var dot: Color {
            switch self {
            case .ok: PrismColors.statusSafeText
            case .warn: PrismColors.statusCheckText
            case .off: PrismColors.textTertiary
            }
        }

        var halo: Color {
            switch self {
            case .ok: PrismColors.statusSafeFill
            case .warn: PrismColors.statusCheckFill
            case .off: PrismColors.fillSecondary
            }
        }
    }

    let level: Level

    var body: some View {
        ZStack {
            Circle()
                .fill(level.halo)
                .frame(width: 14, height: 14)
            Circle()
                .fill(level.dot)
                .frame(width: 7.5, height: 7.5)
        }
    }
}

// MARK: - Banners, Assist Cards & Setting Rows

struct AIHubBanner<Actions: View>: View {
    enum Tone {
        case info
        case check
        case danger
        case neutral

        var bg: Color {
            switch self {
            case .info: PrismColors.statusInfoFill
            case .check: PrismColors.statusCheckFill
            case .danger: PrismColors.statusDangerFill
            case .neutral: PrismColors.surfaceCard
            }
        }

        var iconColor: Color {
            switch self {
            case .info: PrismColors.statusInfoText
            case .check: PrismColors.statusCheckText
            case .danger: PrismColors.statusDangerText
            case .neutral: PrismColors.textSecondary
            }
        }

        var border: Color {
            self == .neutral ? PrismColors.borderSubtle : .clear
        }
    }

    let tone: Tone
    let symbol: String
    let title: String
    var subtitle: String = ""
    @ViewBuilder let actions: () -> Actions

    init(
        tone: Tone,
        symbol: String,
        title: String,
        subtitle: String = "",
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.tone = tone
        self.symbol = symbol
        self.title = title
        self.subtitle = subtitle
        self.actions = actions
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(spacing: PrismSpacing.small) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tone.iconColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(PrismColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            actions()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(shape.fill(tone.bg))
        .overlay(
            shape.strokeBorder(tone.border, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }
}

extension AIHubBanner where Actions == EmptyView {
    init(tone: Tone, symbol: String, title: String, subtitle: String = "") {
        self.init(tone: tone, symbol: symbol, title: title, subtitle: subtitle, actions: { EmptyView() })
    }
}

struct AIHubAssistCard<Trailing: View>: View {
    enum Tone {
        case info
        case safe
        case neutral

        var bg: Color {
            switch self {
            case .info: PrismColors.statusInfoFill
            case .safe: PrismColors.statusSafeFill
            case .neutral: PrismColors.fillSecondary
            }
        }

        var iconColor: Color {
            switch self {
            case .info: PrismColors.statusInfoText
            case .safe: PrismColors.statusSafeText
            case .neutral: PrismColors.textSecondary
            }
        }
    }

    let tone: Tone
    let symbol: String
    let title: String
    var subtitle: String = ""
    @ViewBuilder let trailing: () -> Trailing

    init(
        tone: Tone,
        symbol: String,
        title: String,
        subtitle: String = "",
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.tone = tone
        self.symbol = symbol
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(tone.iconColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(PrismColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tone.bg)
        )
    }
}

extension AIHubAssistCard where Trailing == EmptyView {
    init(tone: Tone, symbol: String, title: String, subtitle: String = "") {
        self.init(tone: tone, symbol: symbol, title: title, subtitle: subtitle, trailing: { EmptyView() })
    }
}

struct AIHubSettingRow<Control: View>: View {
    let title: String
    var subtitle: String = ""
    var monospacedSubtitle: Bool = false
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: PrismSpacing.medium) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(PrismTypography.rowTitle)
                    .foregroundStyle(PrismColors.textPrimary)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(monospacedSubtitle ? PrismTypography.monospaced(11) : .system(size: 11.5))
                        .foregroundStyle(PrismColors.textSecondary)
                        .lineLimit(monospacedSubtitle ? 1 : nil)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: !monospacedSubtitle)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            control()
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, PrismSpacing.medium)
        .padding(.vertical, 11)
        .frame(minHeight: 48)
    }
}

struct AIHubEmptyState<Actions: View>: View {
    let symbol: String
    let title: String
    var subtitle: String = ""
    @ViewBuilder let actions: () -> Actions

    init(
        symbol: String,
        title: String,
        subtitle: String = "",
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.symbol = symbol
        self.title = title
        self.subtitle = subtitle
        self.actions = actions
    }

    var body: some View {
        VStack(spacing: PrismSpacing.xxSmallPlus) {
            Spacer()
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(PrismColors.textTertiary)
            Text(title)
                .font(PrismTypography.rowTitle)
                .foregroundStyle(PrismColors.textPrimary)
                .padding(.top, 2)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textTertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }
            actions()
                .padding(.top, 6)
            Spacer()
        }
        .padding(PrismSpacing.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension AIHubEmptyState where Actions == EmptyView {
    init(symbol: String, title: String, subtitle: String = "") {
        self.init(symbol: symbol, title: title, subtitle: subtitle, actions: { EmptyView() })
    }
}

struct AIHubLinkChip: View {
    let title: String
    var tool: String? = nil
    var isBroken: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HoverReader { hovering in
                HStack(spacing: 4) {
                    if let tool {
                        AIHubToolMark(tool: tool, size: .mini)
                    }
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .strikethrough(isBroken, color: PrismColors.statusDangerText.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .foregroundStyle(isBroken ? PrismColors.statusDangerText : PrismColors.textPrimary)
                .padding(.leading, tool != nil ? 4 : 9)
                .padding(.trailing, 9)
                .frame(height: 22)
                .background(
                    Capsule(style: .continuous)
                        .fill(isBroken
                              ? PrismColors.statusDangerFill
                              : (hovering ? PrismColors.surfaceCardHover : PrismColors.surfaceBase))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(isBroken ? Color.clear : (hovering ? PrismColors.borderStrong : PrismColors.borderSubtle), lineWidth: 0.5)
                        .allowsHitTesting(false)
                )
                .contentShape(Capsule(style: .continuous))
            }
        }
        .buttonStyle(.plain)
        .help(title)
        .disabled(isBroken)
    }
}
