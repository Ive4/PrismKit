// SPDX-License-Identifier: MIT

import SwiftUI

struct CleanerAnalyzeView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController
    @Environment(\.colorScheme) private var colorScheme

    private static let segmentPalette: [Color] = [
        .blue, .mint, .orange, .purple, .pink, .teal,
    ]

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 0) {
            topNavigationBar
                .padding(.horizontal, 22)
                .padding(.top, 16)
                .padding(.bottom, 10)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)

            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - 单行顶部导航栏

    private var topNavigationBar: some View {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let canGoUp = !controller.analyzeBreadcrumbs.isEmpty || (controller.analyzeResult?.overview == false)

        return HStack(spacing: 8) {
            Button {
                controller.navigateAnalyzeUp()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13.5, weight: .medium))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(HoverIconStyle(size: .toolbar))
            .disabled(!canGoUp)
            .help(L("返回上一级"))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    Button(L("全盘总览")) {
                        controller.runAnalyzeOverview()
                    }
                    .buttonStyle(.hoverLink)
                    .font(.system(size: 12.5, weight: controller.analyzeBreadcrumbs.isEmpty ? .semibold : .regular))

                    ForEach(Array(controller.analyzeBreadcrumbs.enumerated()), id: \.offset) { idx, path in
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                        let label = (path as NSString).lastPathComponent.isEmpty ? path : (path as NSString).lastPathComponent
                        Button(label) {
                            controller.navigateAnalyzeBreadcrumb(index: idx)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12.5, weight: idx == controller.analyzeBreadcrumbs.count - 1 ? .semibold : .regular))
                        .foregroundStyle(idx == controller.analyzeBreadcrumbs.count - 1 ? Color.primary : Color.secondary)
                    }
                }
            }

            Spacer(minLength: 8)

            Menu {
                Button(L("全盘总览")) { controller.runAnalyzeOverview() }
                Button(L("主目录")) { controller.runAnalyze(path: home) }
                Button(L("资源库")) { controller.runAnalyze(path: "\(home)/Library") }
                Button(L("下载")) { controller.runAnalyze(path: "\(home)/Downloads") }
                Button(L("应用程序")) { controller.runAnalyze(path: "/Applications") }
                Button(L("外接卷")) { controller.runAnalyze(path: "/Volumes") }
                Divider()
                Button(L("选择文件夹…")) {
                    CleanerFilePickers.chooseAnalyzeDirectory(controller: controller)
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.blue)
                    Text(L("位置"))
                        .font(.system(size: 12, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Button {
                if let current = controller.analyzeResult, !current.overview {
                    controller.runAnalyze(path: current.path, bypassCache: true)
                } else {
                    controller.runAnalyzeOverview(bypassCache: true)
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13.5, weight: .medium))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(HoverIconStyle(size: .toolbar))
            .help(L("重新分析当前目录"))
        }
    }

    // MARK: - 主体区域

    @ViewBuilder
    private var contentArea: some View {
        if controller.analyzeScanning {
            CleanerScanningStage(
                symbol: CleanerModule.analyze.symbol,
                tint: .blue,
                title: L("正在分析磁盘占用…"),
                subtitle: L("正在统计目录大小，可随时切至其他目录"),
                onStop: { controller.cancel(slot: .analyze) }
            )
        } else if let error = controller.analyzeError {
            ScrollView(.vertical) {
                SettingsBanner(
                    tone: .warning,
                    symbol: "exclamationmark.triangle.fill",
                    title: L("磁盘分析失败"),
                    detail: error,
                    primaryTitle: L("重试"),
                    primaryAction: { controller.runAnalyzeOverview(bypassCache: true) }
                )
                .padding(24)
            }
        } else if let result = controller.analyzeResult {
            analyzeResultList(result)
        } else {
            CleanerHeroStage(
                symbol: CleanerModule.analyze.symbol,
                tint: .blue,
                title: L("空间透镜"),
                subtitle: L("可视化分析磁盘占用，快速定位大文件夹与孤立大文件。"),
                highlights: [
                    CleanerHeroHighlight(symbol: "chart.bar.xaxis", text: L("空间占比分布")),
                    CleanerHeroHighlight(symbol: "arrow.turn.down.right", text: L("目录逐级下钻")),
                    CleanerHeroHighlight(symbol: "trash", text: L("安全移入废纸篓")),
                ],
                primaryTitle: L("扫描全盘概览"),
                primarySymbol: "chart.pie.fill",
                primaryAction: { controller.runAnalyzeOverview() },
                secondaryTitle: L("选择文件夹…"),
                secondaryAction: { CleanerFilePickers.chooseAnalyzeDirectory(controller: controller) }
            )
        }
    }

    private func analyzeResultList(_ result: MoleAnalyzeResult) -> some View {
        let sortedEntries = result.entries.sorted { $0.size > $1.size }
        let maxBytes = max(1, sortedEntries.first?.size ?? 1)
        let totalBytes = max(1, result.effectiveTotalSize)

        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                storageOverviewCard(result: result, sortedEntries: sortedEntries, totalBytes: totalBytes)

                if sortedEntries.isEmpty {
                    SettingsCard {
                        HStack {
                            Spacer()
                            Text(L("当前目录为空或没有可读条目"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 28)
                            Spacer()
                        }
                    }
                } else {
                    SettingsCard {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(sortedEntries.enumerated()), id: \.element.id) { idx, entry in
                                if idx > 0 { SettingsCardDivider() }
                                analyzeEntryRow(entry, maxBytes: maxBytes, totalBytes: totalBytes)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 24)
        }
    }

    // MARK: - 分段存储占比条卡片

    private struct BarSegment: Identifiable {
        let id: String
        let title: String
        let bytes: Int64
        let fraction: Double
        let color: Color
        let drillPath: String?
    }

    private func buildSegments(from sortedEntries: [MoleAnalyzeEntry], totalBytes: Int64) -> [BarSegment] {
        let top = Array(sortedEntries.prefix(6))
        var segments: [BarSegment] = []
        var coveredBytes: Int64 = 0

        for (index, entry) in top.enumerated() where entry.size > 0 {
            coveredBytes += entry.size
            let fraction = Double(entry.size) / Double(totalBytes)
            segments.append(BarSegment(
                id: entry.id,
                title: entry.name,
                bytes: entry.size,
                fraction: max(0.015, fraction),
                color: Self.segmentPalette[index % Self.segmentPalette.count],
                drillPath: entry.isDir ? entry.path : nil
            ))
        }

        let remainder = max(0, totalBytes - coveredBytes)
        if sortedEntries.count > 6 && remainder > 0 {
            let fraction = Double(remainder) / Double(totalBytes)
            segments.append(BarSegment(
                id: "__other__",
                title: L("其他"),
                bytes: remainder,
                fraction: max(0.015, fraction),
                color: .secondary.opacity(0.35),
                drillPath: nil
            ))
        }

        let sumFractions = segments.reduce(0.0) { $0 + $1.fraction }
        guard sumFractions > 0 else { return [] }
        return segments.map {
            BarSegment(
                id: $0.id,
                title: $0.title,
                bytes: $0.bytes,
                fraction: $0.fraction / sumFractions,
                color: $0.color,
                drillPath: $0.drillPath
            )
        }
    }

    private func storageOverviewCard(result: MoleAnalyzeResult, sortedEntries: [MoleAnalyzeEntry], totalBytes: Int64) -> some View {
        let segments = buildSegments(from: sortedEntries, totalBytes: totalBytes)
        let isDark = colorScheme == .dark

        return SettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.overview ? L("全盘空间概览") : MoleModuleParsers.abbreviateHomePath(result.path))
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 10) {
                            Text(L("合计 %@", CleanerByteFormatter.format(result.effectiveTotalSize)))
                            if let files = result.totalFiles {
                                Text(L("%ld 个文件", files))
                            }
                            if let ms = result.durationMs {
                                Text(L("耗时 %ld ms", ms))
                            }
                        }
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if result.scanStatus == "partial" {
                        SettingsStatusPill(text: L("部分目录受权限限制"), tint: .orange)
                    }
                }

                if !segments.isEmpty {
                    GeometryReader { geo in
                        let gapTotal = CGFloat(max(0, segments.count - 1)) * 2
                        let usableWidth = max(20, geo.size.width - gapTotal)
                        HStack(spacing: 2) {
                            ForEach(segments) { seg in
                                let width = max(4, usableWidth * seg.fraction)
                                Button {
                                    if let path = seg.drillPath {
                                        controller.runAnalyze(path: path)
                                    }
                                } label: {
                                    Rectangle()
                                        .fill(seg.color.gradient)
                                        .frame(width: width, height: 14)
                                }
                                .buttonStyle(.plain)
                                .help("\(seg.title) · \(CleanerByteFormatter.format(seg.bytes))")
                            }
                        }
                        .clipShape(Capsule())
                        .background(
                            Capsule()
                                .fill(Color.primary.opacity(isDark ? 0.08 : 0.05))
                        )
                    }
                    .frame(height: 14)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(segments) { seg in
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(seg.color)
                                        .frame(width: 7, height: 7)
                                    Text(seg.title)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(CleanerByteFormatter.format(seg.bytes))
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .padding(14)
        }
    }

    // MARK: - 列表条目

    private func analyzeEntryRow(_ entry: MoleAnalyzeEntry, maxBytes: Int64, totalBytes: Int64) -> some View {
        let ratio = min(1.0, max(0.0, Double(entry.size) / Double(maxBytes)))
        let sharePct = min(100.0, max(0.0, Double(entry.size) / Double(totalBytes) * 100.0))
        let isSafeToRemove = MoleSelectedPathGuard.isSafeSelectedPath(entry.path)
        let isPendingConfirm = controller.pendingAnalyzeTrashPath == entry.path

        return CleanerHoverRow(verticalPadding: 7.5) {
            Button {
                if entry.isDir {
                    controller.runAnalyze(path: entry.path)
                } else {
                    controller.revealInFinder(entry.path)
                }
            } label: {
                HStack(spacing: 10) {
                    if entry.path.lowercased().hasSuffix(".app") {
                        CleanerAppIconView(appPath: entry.path, size: 22)
                    } else {
                        Image(systemName: entry.isDir ? "folder.fill" : "doc.fill")
                            .font(.system(size: 14.5))
                            .foregroundStyle(entry.isDir ? Color.blue : Color.secondary)
                            .frame(width: 22)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(entry.name)
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(1)
                            if entry.insight == true {
                                SettingsStatusPill(text: L("缓存洞察"), tint: .mint)
                            }
                            if entry.scanStatus == "partial" {
                                SettingsStatusPill(text: L("受限"), tint: .orange)
                            }
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.primary.opacity(0.08))
                                Capsule()
                                    .fill((entry.insight == true ? Color.mint : Color.blue).opacity(0.75))
                                    .frame(width: max(3, geo.size.width * ratio))
                            }
                        }
                        .frame(height: 3.5)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } hoverActions: {
            HStack(spacing: 3) {
                Button {
                    controller.inspectPath(
                        title: entry.name,
                        path: entry.path,
                        sizeText: CleanerByteFormatter.format(entry.size),
                        categoryHint: entry.insight == true ? L("磁盘分析 · 缓存洞察") : (entry.isDir ? L("目录") : L("文件")),
                        contextSummary: L("磁盘分析视图条目（体积 %@）", CleanerByteFormatter.format(entry.size))
                    )
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(color: .blue, size: .row))
                .help(L("查询用途与清理建议"))

                Button {
                    controller.revealInFinder(entry.path)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .help(L("在访达中显示"))

                if isSafeToRemove {
                    if isPendingConfirm {
                        Button(configStore.config.cleaner.deletionMode == .trash ? L("确认移入废纸篓") : L("确认删除")) {
                            controller.confirmTrashAnalyzeEntry(entry, configStore: configStore)
                        }
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.red))
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            controller.requestTrashAnalyzeEntry(entry, configStore: configStore)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(HoverIconStyle(color: .red, size: .row))
                        .help(configStore.config.cleaner.deletionMode == .trash ? L("移入废纸篓") : L("永久删除"))
                    }
                }
            }
        } trailing: {
            HStack(spacing: 8) {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(CleanerByteFormatter.format(entry.size))
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                    Text(String(format: "%.1f%%", sharePct))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(width: 70, alignment: .trailing)

                if entry.isDir {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                } else {
                    Spacer().frame(width: 12)
                }
            }
        }
        .contextMenu {
            if entry.isDir {
                Button(L("进入目录")) {
                    controller.runAnalyze(path: entry.path)
                }
            }
            Button(L("查询用途与清理建议")) {
                controller.inspectPath(
                    title: entry.name,
                    path: entry.path,
                    sizeText: CleanerByteFormatter.format(entry.size),
                    categoryHint: entry.insight == true ? L("磁盘分析 · 缓存洞察") : (entry.isDir ? L("目录") : L("文件")),
                    contextSummary: L("磁盘分析视图条目（体积 %@）", CleanerByteFormatter.format(entry.size))
                )
            }
            Button(L("在访达中显示")) {
                controller.revealInFinder(entry.path)
            }
            if isSafeToRemove {
                Button(configStore.config.cleaner.deletionMode == .trash ? L("移入废纸篓") : L("永久删除"), role: .destructive) {
                    controller.requestTrashAnalyzeEntry(entry, configStore: configStore)
                }
            }
        }
    }
}
