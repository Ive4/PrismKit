// SPDX-License-Identifier: MIT

import SwiftUI

struct CleanerAnalyzeView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    CleanerModuleHeader(module: .analyze, tint: .blue)
                    Button {
                        if let current = controller.analyzeResult, !current.overview {
                            controller.runAnalyze(path: current.path)
                        } else {
                            controller.runAnalyzeOverview()
                        }
                    } label: {
                        Label(L("开始分析"), systemImage: "chart.bar.xaxis")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .nativeButtonHover()
                    .disabled(controller.isBusy)
                }

                quickJumpStrip

                if !controller.analyzeBreadcrumbs.isEmpty {
                    breadcrumbBar
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 10)

            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var quickJumpStrip: some View {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let presets: [(title: String, path: String?)] = [
            (L("全盘总览"), nil),
            (L("主目录"), home),
            (L("资源库"), "\(home)/Library"),
            (L("下载"), "\(home)/Downloads"),
            (L("应用程序"), "/Applications"),
            (L("外接卷"), "/Volumes"),
        ]
        let activePath = controller.analyzeResult?.overview == true ? nil : controller.analyzeResult?.path
        let palette = SettingsPalette(colorScheme)

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(presets, id: \.title) { item in
                    let isSelected = controller.analyzeResult != nil && activePath == item.path
                    Button(item.title) {
                        controller.runAnalyze(path: item.path)
                    }
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(
                        Capsule()
                            .fill(isSelected ? Color.accentColor : palette.subSurfaceFill)
                    )
                    .buttonStyle(.plain)
                    .disabled(controller.isBusy)
                }

                Button(L("选择文件夹…")) {
                    CleanerFilePickers.chooseAnalyzeDirectory(controller: controller)
                }
                .font(.system(size: 11.5, weight: .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(Capsule().fill(palette.subSurfaceFill))
                .buttonStyle(.plain)
                .disabled(controller.isBusy)
            }
            .padding(.vertical, 2)
        }
    }

    private var breadcrumbBar: some View {
        HStack(spacing: 6) {
            Button {
                controller.navigateAnalyzeUp()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(HoverIconStyle())
            .disabled(controller.isBusy)
            .help(L("返回上一级"))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    Button(L("全盘总览")) {
                        controller.runAnalyzeOverview()
                    }
                    .buttonStyle(.hoverLink)
                    .font(.system(size: 11.5))

                    ForEach(Array(controller.analyzeBreadcrumbs.enumerated()), id: \.offset) { idx, path in
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                        let label = (path as NSString).lastPathComponent.isEmpty ? path : (path as NSString).lastPathComponent
                        Button(label) {
                            controller.navigateAnalyzeBreadcrumb(index: idx)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: idx == controller.analyzeBreadcrumbs.count - 1 ? .semibold : .regular))
                        .foregroundStyle(idx == controller.analyzeBreadcrumbs.count - 1 ? Color.primary : Color.secondary)
                        .disabled(controller.isBusy)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var contentArea: some View {
        if controller.analyzeScanning {
            VStack(spacing: 12) {
                Spacer()
                ProgressView()
                    .controlSize(.large)
                Text(L("正在分析磁盘占用…"))
                    .font(.headline)
                Text(L("正在统计目录大小"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Button(L("停止")) {
                    controller.cancelAll()
                }
                .nativeButtonHover()
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } else if let error = controller.analyzeError {
            ScrollView(.vertical) {
                SettingsBanner(
                    tone: .warning,
                    symbol: "exclamationmark.triangle.fill",
                    title: L("磁盘分析失败"),
                    detail: error,
                    primaryTitle: L("重试"),
                    primaryAction: { controller.runAnalyzeOverview() }
                )
                .padding(.horizontal, 24)
                .padding(.top, 12)
            }
        } else if let result = controller.analyzeResult {
            analyzeResultList(result)
        } else {
            ScrollView(.vertical) {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            IconBadge(symbol: "chart.pie.fill", tint: .blue, size: 40)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L("定位占用空间的大文件"))
                                    .font(.headline)
                                Text(L("选择上方目录或点击开始分析，支持下钻和移入废纸篓。"))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Button(L("扫描全盘概览")) {
                            controller.runAnalyzeOverview()
                        }
                        .buttonStyle(.borderedProminent)
                        .nativeButtonHover()
                    }
                    .padding(16)
                }
                .padding(.horizontal, 24)
                .padding(.top, 10)
            }
        }
    }

    private func analyzeResultList(_ result: MoleAnalyzeResult) -> some View {
        let sortedEntries = result.entries.sorted { $0.size > $1.size }
        let maxBytes = max(1, sortedEntries.first?.size ?? 1)
        let totalBytes = max(1, result.effectiveTotalSize)

        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 12) {
                SettingsCard {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(result.overview ? L("全盘空间概览") : MoleModuleParsers.abbreviateHomePath(result.path))
                                .font(.system(size: 13, weight: .semibold))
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
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }

                if sortedEntries.isEmpty {
                    SettingsCard {
                        HStack {
                            Spacer()
                            Text(L("当前目录为空或没有可读条目"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 24)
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
            .padding(.horizontal, 24)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
    }

    private func analyzeEntryRow(_ entry: MoleAnalyzeEntry, maxBytes: Int64, totalBytes: Int64) -> some View {
        let ratio = min(1.0, max(0.0, Double(entry.size) / Double(maxBytes)))
        let sharePct = min(100.0, max(0.0, Double(entry.size) / Double(totalBytes) * 100.0))
        let isSafeToRemove = MoleSelectedPathGuard.isSafeSelectedPath(entry.path)
        let isPendingConfirm = controller.pendingAnalyzeTrashPath == entry.path

        return HStack(spacing: 10) {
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
                            .font(.system(size: 15))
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
                        .frame(height: 4)
                    }

                    Spacer(minLength: 10)

                    VStack(alignment: .trailing, spacing: 1) {
                        Text(CleanerByteFormatter.format(entry.size))
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                        Text(String(format: "%.1f%%", sharePct))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 76, alignment: .trailing)

                    if entry.isDir {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(controller.isBusy)

            Button {
                controller.revealInFinder(entry.path)
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 12))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(HoverIconStyle())
            .help(L("在访达中显示"))

            if isSafeToRemove {
                if isPendingConfirm {
                    Button(configStore.config.cleaner.deletionMode == .trash ? L("确认移入废纸篓") : L("确认删除")) {
                        controller.confirmTrashAnalyzeEntry(entry, configStore: configStore)
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(Color.red))
                    .buttonStyle(.plain)
                } else {
                    Button {
                        controller.requestTrashAnalyzeEntry(entry, configStore: configStore)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(HoverIconStyle(color: .red))
                    .help(configStore.config.cleaner.deletionMode == .trash ? L("移入废纸篓") : L("永久删除"))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
