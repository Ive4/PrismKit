// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import SwiftUI

struct CleanerPathInspectTarget: Identifiable, Equatable, Sendable {
    var id: String { path }
    let title: String
    let path: String
    let sizeText: String
    let categoryHint: String?
    let contextSummary: String?
}

enum CleanerPathVerdict: Sendable {
    case safe
    case optional
    case caution
    case keep

    var badgeTitle: String {
        switch self {
        case .safe: L("安全可清")
        case .optional: L("按需清理")
        case .caution: L("谨慎确认")
        case .keep: L("建议保留")
        }
    }

    var symbol: String {
        switch self {
        case .safe: "checkmark.shield.fill"
        case .optional: "questionmark.circle.fill"
        case .caution: "exclamationmark.triangle.fill"
        case .keep: "lock.shield.fill"
        }
    }

    var tint: Color {
        switch self {
        case .safe: .mint
        case .optional: .blue
        case .caution: .orange
        case .keep: .red
        }
    }
}

struct CleanerPathExplanation: Equatable, Sendable {
    let whatItIs: String
    let impact: String
    let verdict: CleanerPathVerdict
    let searchQuery: String
    let aiPrompt: String
    let displayPath: String
    let itemKindText: String
    let modifiedAt: Date?
}

enum CleanerWebSearchEngine: String, CaseIterable, Identifiable, Sendable {
    case bing
    case google
    case baidu
    case github

    var id: Self { self }

    var title: String {
        switch self {
        case .bing: L("必应搜索")
        case .google: "Google"
        case .baidu: L("百度搜索")
        case .github: "GitHub"
        }
    }

    var symbol: String {
        switch self {
        case .bing: "magnifyingglass"
        case .google: "globe"
        case .baidu: "text.magnifyingglass"
        case .github: "chevron.left.forwardslash.chevron.right"
        }
    }

    func url(for query: String) -> URL? {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }
        switch self {
        case .bing:
            return URL(string: "https://www.bing.com/search?q=\(encoded)")
        case .google:
            return URL(string: "https://www.google.com/search?q=\(encoded)")
        case .baidu:
            return URL(string: "https://www.baidu.com/s?wd=\(encoded)")
        case .github:
            return URL(string: "https://github.com/search?q=\(encoded)&type=repositories")
        }
    }
}

/// 内置路径用途解释器与联网检索关键词生成器：
/// - 0ms 在本地解析常见 macOS 系统目录、开发缓存、项目产物、聊天媒体、卸载残留与大文件扩展名。
/// - 自动剥离用户真实主目录名，确保一键联网查询或复制提问词时不泄露个人隐私路径。
enum CleanerPathKnowledgeBase {
    static func explain(
        _ target: CleanerPathInspectTarget,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> CleanerPathExplanation {
        let stdPath = CleanerByteCalculator.standardizedPath(target.path)
        let redactedPath = MoleModuleParsers.abbreviateHomePath(stdPath, homeDirectory: homeDirectory)
        let leaf = (stdPath as NSString).lastPathComponent
        let parent = ((stdPath as NSString).deletingLastPathComponent as NSString).lastPathComponent
        let lowerPath = redactedPath.lowercased()
        let lowerLeaf = leaf.lowercased()
        let hint = (target.categoryHint ?? "").lowercased()

        var st = stat()
        let statOK = Darwin.lstat(stdPath, &st) == 0
        let isDir = statOK && (st.st_mode & S_IFMT) == S_IFDIR
        let isSymlink = statOK && (st.st_mode & S_IFMT) == S_IFLNK
        let modifiedAt: Date? = statOK
            ? Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000)
            : nil

        let itemKindText: String = {
            if !statOK { return L("路径已不存在或待清理登记") }
            if isSymlink { return L("符号链接") }
            if lowerLeaf.hasSuffix(".app") { return L("macOS 应用程序包") }
            if isDir { return L("文件夹") }
            let ext = URL(fileURLWithPath: stdPath).pathExtension.uppercased()
            return ext.isEmpty ? L("文件") : L("%@ 文件", ext)
        }()

        let analysis = classify(
            target: target,
            redactedPath: redactedPath,
            lowerPath: lowerPath,
            leaf: leaf,
            lowerLeaf: lowerLeaf,
            parent: parent,
            hint: hint,
            isDir: isDir
        )

        let query = buildSearchQuery(
            target: target,
            redactedPath: redactedPath,
            leaf: leaf,
            parent: parent,
            hint: hint
        )

        let aiPrompt = L("我的 macOS 电脑上发现路径 `%@`（名称：%@，大小：%@），请帮我解释它是哪个软件或工具产生的、是否属于可重建缓存或卸载残留，以及删除后会不会丢失重要数据？", redactedPath, target.title, target.sizeText)

        return CleanerPathExplanation(
            whatItIs: analysis.whatItIs,
            impact: analysis.impact,
            verdict: analysis.verdict,
            searchQuery: query,
            aiPrompt: aiPrompt,
            displayPath: redactedPath,
            itemKindText: itemKindText,
            modifiedAt: modifiedAt
        )
    }

    private static func classify(
        target: CleanerPathInspectTarget,
        redactedPath: String,
        lowerPath: String,
        leaf: String,
        lowerLeaf: String,
        parent: String,
        hint: String,
        isDir: Bool
    ) -> (whatItIs: String, impact: String, verdict: CleanerPathVerdict) {
        if let ctx = target.contextSummary, !ctx.isEmpty, hint.contains("worktree") {
            let isSafe = hint.contains("safe") || lowerPath.contains("prunable")
            return (
                whatItIs: ctx,
                impact: isSafe
                    ? L("对应分支代码已合并且无未提交修改，移除后仅释放工作区与目标产物，主仓库及 Git 历史完整保留。")
                    : L("该工作区仍可能含未提交修改或独立提交，删除前请确认代码已备份或合入主分支。"),
                verdict: isSafe ? .safe : .caution
            )
        }

        if hint.contains("chat")
            || hint.contains("聊天")
            || lowerPath.contains("xinwechat")
            || lowerPath.contains("weworkmac")
            || lowerPath.contains("wxwork")
            || lowerPath.contains("com.tencent.qq")
            || lowerPath.contains("dingtalk")
            || lowerPath.contains("larkshell")
            || lowerPath.contains("feishu")
            || lowerPath.contains("ime desktop")
            || lowerPath.contains("/tdata/")
        {
            let isTempOrCache = lowerLeaf.contains("cache") || lowerLeaf.contains("temp") || lowerLeaf.contains("log") || lowerLeaf.contains("dumps")
            if isTempOrCache {
                return (
                    whatItIs: target.contextSummary ?? L("聊天客户端生成的缩略图、网页预览或临时运行缓存，不包含主聊天数据库。"),
                    impact: L("清理后不会丢失文字聊天记录，再次浏览图片或内置网页时会自动重新缓存。"),
                    verdict: .safe
                )
            }
            return (
                whatItIs: target.contextSummary ?? L("聊天客户端下载保存的图片、视频或收发附件目录（不含聊天记录数据库）。"),
                impact: L("清理后仅删除本地已缓存的媒体或文件副本（文字聊天记录保留）；未云端同步的老旧本地文件可能无法再次找回。"),
                verdict: .optional
            )
        }

        let ctxLower = (target.contextSummary ?? "").lowercased()
        if hint.contains("leftover") || hint.contains("残留") || ctxLower.contains("leftover") || ctxLower.contains("残留") {
            return (
                whatItIs: L("检测不到对应主程序（.app）的应用遗留目录或配置：%@。%@", redactedPath, target.contextSummary ?? ""),
                impact: L("若你确已卸载该软件，清理这些残留可彻底释放配置与缓存空间；若你以后可能重装并希望保留设置，可保留或移入废纸篓。"),
                verdict: .optional
            )
        }

        if lowerLeaf == "target" || lowerLeaf == "xwin-cache" || lowerPath.contains("/.cargo/") || lowerPath.contains("/.rustup/") {
            return (
                whatItIs: lowerLeaf == "target"
                    ? L("Rust / Cargo（或 JVM）项目编译生成的中间产物与二进制输出目录，常见占用数 GB 至数十 GB。")
                    : L("Rust / Cargo / Rustup 工具链下载与依赖缓存，用于加速项目依赖编译。"),
                impact: L("源码与 Cargo.toml 丝毫不受影响，删除后下次运行 `cargo build` 会重新编译或按需拉取（若含自定义发行产物请先核对）。"),
                verdict: lowerLeaf == "target" ? .optional : .safe
            )
        }

        if lowerPath.contains("/go/pkg/mod") || lowerLeaf == "go-build" {
            return (
                whatItIs: lowerLeaf == "go-build"
                    ? L("Go 编译器增量编译对象缓存（$GOCACHE）。")
                    : L("Go 语言通过 go get / go mod 拉取的第三方依赖只读源码包缓存（$GOMODCACHE）。"),
                impact: L("安全可再生，不影响任何项目代码；清理后下次 `go build` 会自动重新缓存或拉取依赖。"),
                verdict: lowerLeaf == "go-build" ? .safe : .optional
            )
        }

        if [".build", "deriveddata", "node_modules", ".venv", "venv", ".gradle", ".dart_tool", "pods", "dist"].contains(lowerLeaf) {
            return (
                whatItIs: L("开发项目 `%@` 的本地依赖或构建产物目录（%@）。", parent, leaf),
                impact: L("删除不改动源代码与 Git 记录，之后通过包管理器或重新编译即可一键还原；正在高频调试的项目可暂留。"),
                verdict: .optional
            )
        }

        if lowerPath.hasPrefix("~/.trash/") || lowerPath == "~/.trash" {
            return (
                whatItIs: L("macOS 废纸篓中已待删除的文件。"),
                impact: L("从废纸篓清理属于不可逆删除，操作前请确认其中无误删文件。"),
                verdict: .caution
            )
        }

        if lowerPath.hasPrefix("~/library/caches/") || lowerPath.contains("/library/caches/") {
            return (
                whatItIs: L("macOS 应用在 ~/Library/Caches 下存放的可再生运行缓存，用于加速启动与资源加载。"),
                impact: L("通常可安全清理，应用下次启动时会按需重新生成，不影响账号或个人文档。"),
                verdict: .safe
            )
        }

        if lowerPath.hasPrefix("~/library/logs/") || lowerPath.contains("/library/logs/") {
            return (
                whatItIs: L("应用或系统写入的诊断与运行日志文件。"),
                impact: L("安全可清，删除仅移除历史排障记录，不影响应用正常运行。"),
                verdict: .safe
            )
        }

        if lowerPath.hasPrefix("~/library/saved application state/") {
            return (
                whatItIs: L("macOS 保存的应用窗口位置与重启恢复状态快照。"),
                impact: L("清理安全无害，仅在应用下次启动时不自动恢复旧窗口布局。"),
                verdict: .safe
            )
        }

        if lowerPath.hasPrefix("~/library/webkit/") || lowerPath.hasPrefix("~/library/httpstorages/") {
            return (
                whatItIs: L("应用内嵌浏览器组件的网页缓存、本地存储或 HTTP 缓存。"),
                impact: L("清理可释放体积，个别应用内的网页可能需要重新登录或重新加载静态资源。"),
                verdict: .safe
            )
        }

        if lowerPath.hasPrefix("~/library/preferences/") {
            return (
                whatItIs: L("应用或组件的偏好设置属性列表（.plist）与配置文件。"),
                impact: L("若应用已卸载则可安全删除；若软件仍在使用，删除会使其恢复初始默认设置。"),
                verdict: .caution
            )
        }

        if lowerPath.hasPrefix("~/library/application support/") {
            return (
                whatItIs: L("应用存储在 ~/Library/Application Support/%@ 的核心数据、扩展插件、模型或本地配置。", leaf),
                impact: L("请先确认对应软件仍在使用还是已卸载；如正在使用，误删可能导致配置、扩展或本地数据库丢失。"),
                verdict: .caution
            )
        }

        if lowerPath.hasPrefix("~/library/containers/") || lowerPath.hasPrefix("~/library/group containers/") {
            return (
                whatItIs: L("沙盒应用或 App Group 共享数据容器，可能同时包含可清缓存与账号/文档数据库。"),
                impact: L("建议仅在应用确认已卸载、或仅清理内部 Cache/Temp 子目录时删除，避免丢失登录态与本地文档。"),
                verdict: .caution
            )
        }

        if lowerPath.hasPrefix("~/library/launchagents/") || lowerPath.hasPrefix("/library/launchagents/") {
            return (
                whatItIs: L("系统登录后自动拉起后台进程或更新服务的 launchd 配置文件。"),
                impact: L("若对应软件已卸载可删除以阻止空转自启；若软件仍在用，删除可能导致同步或后台守护功能失效。"),
                verdict: .caution
            )
        }

        if !isDir {
            let ext = URL(fileURLWithPath: redactedPath).pathExtension.lowercased()
            if ["dmg", "pkg", "mpkg", "iso", "xip"].contains(ext) {
                return (
                    whatItIs: L("系统或软件安装包映像（.%@）。", ext),
                    impact: L("如果软件已经完成安装，这类安装包可直接移除，不影响已安装程序运行。"),
                    verdict: .safe
                )
            }
            if ["zip", "tar", "gz", "tgz", "7z", "rar", "xz"].contains(ext) {
                return (
                    whatItIs: L("大体积压缩归档文件（.%@）。", ext),
                    impact: L("请确认内部文件是否已解压或已有备份后再清理。"),
                    verdict: .optional
                )
            }
            if ["mp4", "mov", "mkv", "avi", "webm", "m4v"].contains(ext) {
                return (
                    whatItIs: L("本地视频媒体文件（.%@）。", ext),
                    impact: L("清理属于不可逆或移至废纸篓操作，若为重要录屏/素材请确认已备份。"),
                    verdict: .caution
                )
            }
            if ["gguf", "safetensors", "bin", "ckpt", "pt", "pth", "onnx", "ollama"].contains(ext) {
                return (
                    whatItIs: L("AI 模型权重或二进制数据文件（.%@）。", ext),
                    impact: L("若本地模型不再使用可清理以释放大量空间，重新使用需再次下载。"),
                    verdict: .optional
                )
            }
        }

        return (
            whatItIs: target.contextSummary ?? L("用户路径：%@。", redactedPath),
            impact: L("在无法确认是否为纯缓存前，建议先点下方「联网查询」或查看内部文件用途后再决定是否清理。"),
            verdict: .optional
        )
    }

    private static func buildSearchQuery(
        target: CleanerPathInspectTarget,
        redactedPath: String,
        leaf: String,
        parent: String,
        hint: String
    ) -> String {
        let cleanLeaf = leaf.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanParent = parent.trimmingCharacters(in: .whitespacesAndNewlines)

        if redactedPath.hasPrefix("~/Library/") {
            let parts = redactedPath.split(separator: "/")
            let container = parts.count >= 3 ? String(parts[2]) : "Library"
            let subject = parts.count >= 4 ? String(parts[3]) : cleanLeaf
            return L("macOS \"%@\" \"%@\" 是什么 可以删除吗", subject, container)
        }
        if hint.contains("dev") || hint.contains("purge") || hint.contains("worktree") {
            return "macOS \"\(cleanLeaf)\" \(cleanParent) cache safe to delete"
        }
        if redactedPath.hasPrefix("~/") && cleanLeaf.hasPrefix(".") {
            return L("macOS \"%@\" home directory 是什么 软件残留", cleanLeaf)
        }
        return L("macOS \"%@\" 文件 用途 可以删除吗", cleanLeaf)
    }
}

struct CleanerPathInspectorSheet: View {
    let target: CleanerPathInspectTarget
    @ObservedObject var controller: CleanerController
    @Binding var isPresented: CleanerPathInspectTarget?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let explanation = CleanerPathKnowledgeBase.explain(target)
        let verdict = explanation.verdict

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                IconBadge(symbol: verdict.symbol, tint: verdict.tint, size: 30)
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 6) {
                        Text(target.title)
                            .font(.headline)
                            .lineLimit(1)
                        SettingsStatusPill(text: verdict.badgeTitle, tint: verdict.tint)
                    }
                    Text(explanation.displayPath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
                Button(L("关闭")) {
                    isPresented = nil
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)
                .nativeButtonHover()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    SettingsCard(title: L("内置用途解读")) {
                        infoRow(
                            symbol: "doc.text.magnifyingglass",
                            tint: .blue,
                            label: L("这是什么"),
                            body: explanation.whatItIs
                        )
                        SettingsCardDivider()
                        infoRow(
                            symbol: verdict.symbol,
                            tint: verdict.tint,
                            label: L("清理影响与建议"),
                            body: explanation.impact
                        )
                    }

                    SettingsCard(title: L("路径详情（已自动脱敏用户名）")) {
                        HStack(spacing: 16) {
                            detailMetric(label: L("体积"), value: target.sizeText)
                            detailMetric(label: L("类型"), value: explanation.itemKindText)
                            if let modified = explanation.modifiedAt {
                                detailMetric(label: L("最近修改"), value: CleanerFormatters.shortDate(modified))
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }

                    SettingsCard(
                        title: L("联网查询通道"),
                        footer: L("自动使用脱敏关键词 “%@” 在浏览器检索，不含你的本机用户名。", explanation.searchQuery)
                    ) {
                        HStack(spacing: 8) {
                            ForEach(CleanerWebSearchEngine.allCases) { engine in
                                Button {
                                    controller.openWebSearch(query: explanation.searchQuery, engine: engine)
                                } label: {
                                    Label(engine.title, systemImage: engine.symbol)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .frame(maxWidth: .infinity)
                                }
                                .controlSize(.small)
                                .nativeButtonHover()
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)

                        SettingsCardDivider()

                        HStack(spacing: 8) {
                            Button {
                                controller.copyAIPromptToClipboard(explanation.aiPrompt)
                            } label: {
                                Label(L("复制 AI 询问词"), systemImage: "sparkles")
                                    .font(.system(size: 11.5))
                            }
                            .controlSize(.small)
                            .nativeButtonHover()

                            Button {
                                controller.copyPathToClipboard(target.path)
                            } label: {
                                Label(L("复制路径"), systemImage: "doc.on.doc")
                                    .font(.system(size: 11.5))
                            }
                            .controlSize(.small)
                            .nativeButtonHover()

                            Spacer()

                            Button {
                                controller.revealInFinder(target.path)
                            } label: {
                                Label(L("在访达中显示"), systemImage: "folder")
                                    .font(.system(size: 11.5))
                            }
                            .controlSize(.small)
                            .nativeButtonHover()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                }
                .padding(18)
            }
        }
        .frame(width: 560, height: 470)
        .background(palette.canvasBackground)
    }

    private func infoRow(symbol: String, tint: Color, label: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13.5))
                .foregroundStyle(tint)
                .frame(width: 20)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                Text(body)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func detailMetric(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
        }
    }
}
