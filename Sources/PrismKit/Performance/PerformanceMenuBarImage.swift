// SPDX-License-Identifier: MIT

import AppKit
import CoreText
import IOSurface

/// 复用同一块位图上下文，避免每次刷新都重新分配 CGContext 缓冲。仅限单线程顺序使用。
final class PerformanceMenuBarRenderer {
    private struct CacheKey: Equatable {
        let pixelWidth: Int
        let pixelHeight: Int
        let isAlphaOnly: Bool
        let flipped: Bool
        let scale: CGFloat
    }

    private var cachedKey: CacheKey?
    private var cachedContext: CGContext?

    func makeImage(
        size: NSSize,
        scale: CGFloat,
        isAlphaOnly: Bool,
        flipped: Bool,
        draw: (CGContext) -> Void
    ) -> CGImage? {
        let pixelWidth = max(1, Int((size.width * scale).rounded()))
        let pixelHeight = max(1, Int((size.height * scale).rounded()))
        let key = CacheKey(
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            isAlphaOnly: isAlphaOnly,
            flipped: flipped,
            scale: scale
        )
        let cg: CGContext
        if key == cachedKey, let existing = cachedContext {
            cg = existing
            cg.saveGState()
            cg.concatenate(cg.ctm.inverted())
            cg.clear(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
            cg.restoreGState()
        } else {
            let created: CGContext?
            if isAlphaOnly {
                created = CGContext(
                    data: nil, width: pixelWidth, height: pixelHeight,
                    bitsPerComponent: 8, bytesPerRow: pixelWidth,
                    space: nil,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue)
                )
            } else {
                created = CGContext(
                    data: nil, width: pixelWidth, height: pixelHeight,
                    bitsPerComponent: 8, bytesPerRow: 0,
                    space: PerformanceMenuBarImage.sRGBColorSpace,
                    bitmapInfo: CGBitmapInfo(
                        rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                    )
                )
            }
            guard let created else { return nil }
            if flipped {
                created.translateBy(x: 0, y: CGFloat(pixelHeight))
                created.scaleBy(x: scale, y: -scale)
            } else {
                created.scaleBy(x: scale, y: scale)
            }
            cachedKey = key
            cachedContext = created
            cg = created
        }

        cg.saveGState()
        draw(cg)
        cg.restoreGState()
        return cg.makeImage()
    }
}

/// 双缓冲 sRGB BGRA8888 IOSurface 池，直接赋给 CALayer.contents 实现零拷贝上传合成。仅限单线程顺序使用。
private final class IOSurfacePingPong {
    private let pixelWidth: Int
    private let pixelHeight: Int
    private let scale: CGFloat
    private let flipped: Bool
    private var surfaces: [IOSurface] = []
    private var nextIndex = 0

    init(size: NSSize, scale: CGFloat, flipped: Bool) {
        self.pixelWidth = max(1, Int((size.width * scale).rounded()))
        self.pixelHeight = max(1, Int((size.height * scale).rounded()))
        self.scale = scale
        self.flipped = flipped
    }

    func render(_ draw: (CGContext) -> Void) -> AnyObject? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        if surfaces.count < 2 {
            guard let created = makeSurface() else { return nil }
            surfaces.append(created)
        }
        let index = nextIndex % surfaces.count
        nextIndex = (index + 1) % 2
        let surface = surfaces[index]

        guard surface.lock(options: [], seed: nil) == KERN_SUCCESS else { return nil }
        defer { surface.unlock(options: [], seed: nil) }

        guard let cg = CGContext(
            data: surface.baseAddress,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: surface.bytesPerRow,
            space: PerformanceMenuBarImage.sRGBColorSpace,
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )
        ) else { return nil }

        cg.clear(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        if flipped {
            cg.translateBy(x: 0, y: CGFloat(pixelHeight))
            cg.scaleBy(x: scale, y: -scale)
        } else {
            cg.scaleBy(x: scale, y: scale)
        }
        cg.saveGState()
        draw(cg)
        cg.restoreGState()
        return surface
    }

    private func makeSurface() -> IOSurface? {
        let props: [IOSurfacePropertyKey: Any] = [
            .width: pixelWidth,
            .height: pixelHeight,
            .bytesPerElement: 4,
            .pixelFormat: Int(0x42475241), // 'BGRA'
        ]
        guard let surface = IOSurface(properties: props) else { return nil }
        IOSurfaceSetValue(surface, "IOSurfaceColorSpace" as CFString, CGColorSpace.sRGB)
        return surface
    }
}

/// 静动分层与按列局部增量渲染器：固定图标/标签只绘一次，变动列各自写入独立双缓冲 IOSurface。仅限单线程顺序使用。
final class PerformanceMenuBarLayerRenderer {
    private struct StaticSignature: Equatable {
        let visual: PerformanceConfig.VisualSignature
        let needsAttention: Bool
        let tint: PerformanceMenuBarImage.Tint
        let scale: Int
        let trioSlot: PerformanceMenuBarImage.MenuBarTrioSlot?
    }

    private enum SlotKind {
        case textValue(PerformanceMetric)
        case textNetwork
        case chartColumn(PerformanceMenuBarImage.Column)
    }

    private struct SlotEntry {
        let layout: PerformanceMenuBarImage.MenuBarSlotLayout
        let kind: SlotKind
        let surfacePool: IOSurfacePingPong
        let fallbackRenderer: PerformanceMenuBarRenderer
    }

    private var cachedSignature: StaticSignature?
    private var cachedSize = NSSize.zero
    private var cachedSlots: [SlotEntry] = []
    private var cachedTrioOriginX: CGFloat?
    private let staticRenderer = PerformanceMenuBarRenderer()

    func renderIncremental(
        snapshot: PerformanceSnapshot,
        history: PerformanceHistory = PerformanceHistory(),
        configuration: PerformanceConfig,
        needsAttention: Bool,
        tint: PerformanceMenuBarImage.Tint,
        scale: CGFloat,
        brandCG: CGImage?,
        emitStatic: Bool,
        trioSlot: PerformanceMenuBarImage.MenuBarTrioSlot? = nil,
        previousVisual: PerformanceMenuBarImage.VisualKey? = nil,
        previousTint: PerformanceMenuBarImage.Tint? = nil,
        previousSlotKeys: [PerformanceMenuBarImage.MenuBarSlotKey]? = nil
    ) -> PerformanceMenuBarImage.MenuBarIncrementalUpdate? {
        let safeScale = max(1, scale)
        let quantizedScale = max(1, Int(safeScale.rounded()))
        let metrics = configuration.metrics
        let effectiveAttention = configuration.hideBrandIcon ? false : needsAttention
        let signature = StaticSignature(
            visual: configuration.visualSignature,
            needsAttention: effectiveAttention,
            tint: tint,
            scale: quantizedScale,
            trioSlot: trioSlot
        )
        let visualKey = PerformanceMenuBarImage.visualKey(
            snapshot: snapshot,
            history: history,
            configuration: configuration,
            needsAttention: needsAttention,
            scale: safeScale,
            trioSlot: trioSlot
        )

        if signature != cachedSignature {
            rebuildPlan(
                configuration: configuration,
                metrics: metrics,
                scale: safeScale,
                trioSlot: trioSlot,
                signature: signature
            )
        }

        if metrics.isEmpty, brandCG == nil {
            return nil
        }

        let slotKeys = cachedSlots.map { entry in
            slotKey(for: entry.kind, snapshot: snapshot, history: history, configuration: configuration, scale: safeScale)
        }

        let staticChanged = emitStatic
            || previousVisual == nil
            || previousTint != tint
            || previousVisual?.visual != visualKey.visual
            || previousVisual?.needsAttention != visualKey.needsAttention
            || previousVisual?.scale != visualKey.scale
            || previousVisual?.trioSlot != visualKey.trioSlot
        let renderedStatic: PerformanceMenuBarImage.MenuBarStaticLayer?
        if staticChanged {
            let staticImage = renderStaticImage(
                metrics: metrics,
                configuration: configuration,
                tint: tint,
                scale: safeScale,
                brandCG: brandCG,
                trioSlot: trioSlot
            )
            renderedStatic = PerformanceMenuBarImage.MenuBarStaticLayer(
                size: cachedSize,
                scale: safeScale,
                cgImage: staticImage,
                slots: cachedSlots.map(\.layout),
                trioOriginX: cachedTrioOriginX
            )
        } else {
            renderedStatic = nil
        }

        var patches: [PerformanceMenuBarImage.MenuBarSlotPatch] = []
        patches.reserveCapacity(cachedSlots.count)
        let color = tint.cgColor

        for (index, entry) in cachedSlots.enumerated() {
            let currentKey = slotKeys[index]
            let unchanged = !staticChanged
                && previousSlotKeys != nil
                && previousSlotKeys!.indices.contains(index)
                && previousSlotKeys![index] == currentKey
            if unchanged { continue }

            if let contents = renderSlotContents(
                entry,
                snapshot: snapshot,
                history: history,
                configuration: configuration,
                tint: tint,
                color: color,
                scale: safeScale
            ) {
                patches.append(PerformanceMenuBarImage.MenuBarSlotPatch(
                    slotIndex: index,
                    contents: contents,
                    scale: safeScale
                ))
            }
        }

        if renderedStatic == nil && patches.isEmpty && previousVisual == visualKey && previousTint == tint {
            return nil
        }
        return PerformanceMenuBarImage.MenuBarIncrementalUpdate(
            visualKey: visualKey,
            tint: tint,
            staticLayer: renderedStatic,
            patches: patches,
            slotKeys: slotKeys
        )
    }

    private func rebuildPlan(
        configuration: PerformanceConfig,
        metrics: [PerformanceMetric],
        scale: CGFloat,
        trioSlot: PerformanceMenuBarImage.MenuBarTrioSlot?,
        signature: StaticSignature
    ) {
        cachedSignature = signature
        cachedSlots.removeAll(keepingCapacity: true)

        guard !metrics.isEmpty else {
            cachedSize = NSSize(width: 18, height: 18)
            cachedTrioOriginX = nil
            return
        }

        let showBrand = !configuration.hideBrandIcon
        let style = configuration.menuBarStyle

        if style == .text {
            let layout = PerformanceMenuBarImage.textLayout(
                metrics: metrics,
                showBrand: showBrand,
                trioSlot: trioSlot
            )
            cachedSize = NSSize(width: layout.totalWidth, height: 22)
            cachedTrioOriginX = layout.trioOriginX

            for entry in layout.items {
                guard case .metric(let metric) = entry.item else { continue }
                let colWidth = entry.width
                let frame: CGRect
                let kind: SlotKind
                if metric == .network {
                    frame = CGRect(x: entry.x, y: 0, width: colWidth, height: 22)
                    kind = .textNetwork
                } else {
                    frame = CGRect(x: entry.x, y: 0, width: colWidth, height: 12)
                    kind = .textValue(metric)
                }
                let slotLayout = PerformanceMenuBarImage.MenuBarSlotLayout(
                    id: "text.\(metric.rawValue)",
                    frame: frame,
                    flipped: false
                )
                cachedSlots.append(SlotEntry(
                    layout: slotLayout,
                    kind: kind,
                    surfacePool: IOSurfacePingPong(size: frame.size, scale: scale, flipped: false),
                    fallbackRenderer: PerformanceMenuBarRenderer()
                ))
            }
            return
        }

        let combined = configuration.canCombineProcessors && configuration.combineProcessors
        let layout = PerformanceMenuBarImage.chartLayout(
            metrics: metrics,
            style: style,
            combined: combined,
            showBrand: showBrand,
            trioSlot: trioSlot
        )
        cachedSize = NSSize(width: layout.totalWidth, height: 22)
        cachedTrioOriginX = layout.trioOriginX

        for entry in layout.columns {
            if case .trioPlaceholder = entry.column.content { continue }
            let frame = CGRect(x: entry.x, y: 0, width: entry.column.width, height: 22)
            let slotLayout = PerformanceMenuBarImage.MenuBarSlotLayout(
                id: "col.\(cachedSlots.count).\(style.rawValue)",
                frame: frame,
                flipped: true
            )
            cachedSlots.append(SlotEntry(
                layout: slotLayout,
                kind: .chartColumn(entry.column),
                surfacePool: IOSurfacePingPong(size: frame.size, scale: scale, flipped: true),
                fallbackRenderer: PerformanceMenuBarRenderer()
            ))
        }
    }

    private func renderStaticImage(
        metrics: [PerformanceMetric],
        configuration: PerformanceConfig,
        tint: PerformanceMenuBarImage.Tint,
        scale: CGFloat,
        brandCG: CGImage?,
        trioSlot: PerformanceMenuBarImage.MenuBarTrioSlot?
    ) -> CGImage? {
        let color = tint.cgColor
        guard !metrics.isEmpty else {
            guard let brandCG else { return nil }
            return staticRenderer.makeImage(
                size: cachedSize, scale: scale, isAlphaOnly: tint.isAlphaOnly, flipped: false
            ) { context in
                context.setFillColor(color)
                context.setStrokeColor(color)
                PerformanceMenuBarImage.drawMaskedBrand(brandCG, in: CGRect(x: 0, y: 0, width: 18, height: 18), context: context)
            }
        }

        let showBrand = !configuration.hideBrandIcon
        let style = configuration.menuBarStyle
        if style == .text {
            return staticRenderer.makeImage(
                size: cachedSize, scale: scale, isAlphaOnly: tint.isAlphaOnly, flipped: false
            ) { context in
                context.setFillColor(color)
                context.setStrokeColor(color)
                context.setAlpha(1)
                if showBrand, let brandCG {
                    PerformanceMenuBarImage.drawMaskedBrand(brandCG, in: CGRect(x: 0, y: 2, width: 18, height: 18), context: context)
                }
                PerformanceMenuBarImage.drawStaticTextColumnHeaders(
                    metrics: metrics,
                    showBrand: showBrand,
                    trioSlot: trioSlot,
                    in: context
                )
            }
        }

        guard showBrand, let brandCG else { return nil }
        return staticRenderer.makeImage(
            size: cachedSize, scale: scale, isAlphaOnly: tint.isAlphaOnly, flipped: true
        ) { context in
            context.setFillColor(color)
            context.setStrokeColor(color)
            context.setAlpha(1)
            context.saveGState()
            context.translateBy(x: 0, y: 20)
            context.scaleBy(x: 1, y: -1)
            PerformanceMenuBarImage.drawMaskedBrand(brandCG, in: CGRect(x: 0, y: 0, width: 18, height: 18), context: context)
            context.restoreGState()
        }
    }

    private func slotKey(
        for kind: SlotKind,
        snapshot: PerformanceSnapshot,
        history: PerformanceHistory,
        configuration: PerformanceConfig,
        scale: CGFloat
    ) -> PerformanceMenuBarImage.MenuBarSlotKey {
        let combined = configuration.canCombineProcessors && configuration.combineProcessors
        switch kind {
        case .textValue(let metric):
            return PerformanceMenuBarImage.MenuBarSlotKey(
                texts: [PerformanceMenuBarImage.menuBarText(metric, snapshot: snapshot)],
                iconLevels: [],
                trendPoints: []
            )
        case .textNetwork:
            let network = PerformanceMenuBarImage.menuBarNetwork(snapshot)
            return PerformanceMenuBarImage.MenuBarSlotKey(
                texts: [network?.compactUpload ?? "—", network?.compactDownload ?? "—"],
                iconLevels: [],
                trendPoints: []
            )
        case .chartColumn(let column):
            switch column.content {
            case .icon(.network):
                guard let network = PerformanceMenuBarImage.menuBarNetwork(snapshot) else {
                    return PerformanceMenuBarImage.MenuBarSlotKey(texts: [], iconLevels: [-1, -1], trendPoints: [])
                }
                return PerformanceMenuBarImage.MenuBarSlotKey(
                    texts: [],
                    iconLevels: [
                        PerformanceMenuBarImage.iconPixelLevel(
                            for: .network, value: NetworkUsage.gaugePercent(network.uploadBytesPerSecond),
                            combined: combined, scale: scale
                        ),
                        PerformanceMenuBarImage.iconPixelLevel(
                            for: .network, value: NetworkUsage.gaugePercent(network.downloadBytesPerSecond),
                            combined: combined, scale: scale
                        ),
                    ],
                    trendPoints: []
                )
            case .icon(let metric):
                return PerformanceMenuBarImage.MenuBarSlotKey(
                    texts: [],
                    iconLevels: [
                        PerformanceMenuBarImage.iconPixelLevel(
                            for: metric, value: snapshot.value(metric), combined: combined, scale: scale
                        ),
                    ],
                    trendPoints: []
                )
            case .processors where configuration.menuBarStyle == .icons:
                return PerformanceMenuBarImage.MenuBarSlotKey(
                    texts: [],
                    iconLevels: [
                        PerformanceMenuBarImage.iconPixelLevel(
                            for: .cpu, value: snapshot.value(.cpu), combined: combined, scale: scale
                        ),
                        PerformanceMenuBarImage.iconPixelLevel(
                            for: .gpu, value: snapshot.value(.gpu), combined: combined, scale: scale
                        ),
                    ],
                    trendPoints: []
                )
            case .processors:
                let cpuSamples = PerformanceMenuBarImage.series(for: .cpu, snapshot: snapshot, history: history)
                let gpuSamples = PerformanceMenuBarImage.series(for: .gpu, snapshot: snapshot, history: history)
                return PerformanceMenuBarImage.MenuBarSlotKey(
                    texts: [
                        PerformanceMenuBarImage.menuBarText(.cpu, snapshot: snapshot),
                        PerformanceMenuBarImage.menuBarText(.gpu, snapshot: snapshot),
                    ],
                    iconLevels: [],
                    trendPoints: [
                        PerformanceMenuBarImage.quantizedTrendPoints(cpuSamples, scale: 0...100, height: 19, scaleFactor: scale),
                        PerformanceMenuBarImage.quantizedTrendPoints(gpuSamples, scale: 0...100, height: 19, scaleFactor: scale),
                    ]
                )
            case .networkTrend:
                let net = PerformanceMenuBarImage.menuBarNetwork(snapshot)
                let (download, upload) = PerformanceMenuBarImage.networkSeries(snapshot: snapshot, history: history)
                let netScale = PerformanceMenuBarImage.networkTrendScale(download: download, upload: upload)
                return PerformanceMenuBarImage.MenuBarSlotKey(
                    texts: [net?.compactUpload ?? "—", net?.compactDownload ?? "—"],
                    iconLevels: [],
                    trendPoints: [
                        PerformanceMenuBarImage.quantizedTrendPoints(download, scale: netScale, height: 19, scaleFactor: scale),
                        PerformanceMenuBarImage.quantizedTrendPoints(upload, scale: netScale, height: 19, scaleFactor: scale),
                    ]
                )
            case .trend(let rows):
                return PerformanceMenuBarImage.MenuBarSlotKey(
                    texts: rows.map { PerformanceMenuBarImage.menuBarText($0, snapshot: snapshot) },
                    iconLevels: [],
                    trendPoints: rows.map { metric in
                        let samples = PerformanceMenuBarImage.series(for: metric, snapshot: snapshot, history: history)
                        return PerformanceMenuBarImage.quantizedTrendPoints(
                            samples, scale: PerformanceMenuBarImage.trendScale(samples), height: 8, scaleFactor: scale
                        )
                    }
                )
            case .trioPlaceholder:
                return PerformanceMenuBarImage.MenuBarSlotKey(texts: [], iconLevels: [], trendPoints: [])
            }
        }
    }

    private func renderSlotContents(
        _ entry: SlotEntry,
        snapshot: PerformanceSnapshot,
        history: PerformanceHistory,
        configuration: PerformanceConfig,
        tint: PerformanceMenuBarImage.Tint,
        color: CGColor,
        scale: CGFloat
    ) -> AnyObject? {
        let drawSlot: (CGContext) -> Void = { context in
            context.setFillColor(color)
            context.setStrokeColor(color)
            context.setAlpha(1)
            switch entry.kind {
            case .textValue(let metric):
                let value = PerformanceMenuBarImage.menuBarText(metric, snapshot: snapshot)
                PerformanceMenuBarImage.drawTextMetricValue(value, width: entry.layout.frame.width, in: context)
            case .textNetwork:
                let net = PerformanceMenuBarImage.menuBarNetwork(snapshot)
                PerformanceMenuBarImage.drawTextNetworkValues(
                    up: net?.compactUpload ?? "—",
                    down: net?.compactDownload ?? "—",
                    width: entry.layout.frame.width,
                    in: context
                )
            case .chartColumn(let column):
                PerformanceMenuBarImage.draw(
                    column, style: configuration.menuBarStyle, snapshot: snapshot, history: history, in: context
                )
            }
        }

        if !tint.isAlphaOnly, let surface = entry.surfacePool.render(drawSlot) {
            return surface
        }
        return entry.fallbackRenderer.makeImage(
            size: entry.layout.frame.size,
            scale: scale,
            isAlphaOnly: tint.isAlphaOnly,
            flipped: entry.layout.flipped,
            draw: drawSlot
        )
    }
}

enum PerformanceMenuBarImage {
    enum Tint: Equatable {
        case template
        case darkMenuBar
        case lightMenuBar

        var isAlphaOnly: Bool { self == .template }

        var cgColor: CGColor {
            switch self {
            case .template: PerformanceMenuBarImage.templateColor
            case .darkMenuBar: PerformanceMenuBarImage.darkMenuBarColor
            case .lightMenuBar: PerformanceMenuBarImage.lightMenuBarColor
            }
        }
    }

    struct MenuBarTrioSlot: Equatable, Sendable {
        let insertIndex: Int
        let width: CGFloat
        let spacing: CGFloat
    }

    /// 用于跳过像素完全一致的菜单栏重绘；不含采样时间戳和刷新间隔，按当前样式的实际绘制粒度去重。
    struct VisualKey: Equatable {
        let visual: PerformanceConfig.VisualSignature
        let needsAttention: Bool
        let scale: Int
        let trioSlot: MenuBarTrioSlot?
        let texts: [String]
        let iconLevels: [Int]
        let trendPoints: [[Int?]]
    }

    struct MenuBarSlotLayout: Equatable {
        let id: String
        let frame: CGRect
        let flipped: Bool
    }

    struct MenuBarStaticLayer {
        let size: NSSize
        let scale: CGFloat
        let cgImage: CGImage?
        let slots: [MenuBarSlotLayout]
        let trioOriginX: CGFloat?
    }

    struct MenuBarSlotKey: Equatable {
        let texts: [String]
        let iconLevels: [Int]
        let trendPoints: [[Int?]]
    }

    struct MenuBarSlotPatch {
        let slotIndex: Int
        let contents: AnyObject
        let scale: CGFloat
    }

    struct MenuBarIncrementalUpdate {
        let visualKey: VisualKey
        let tint: Tint
        let staticLayer: MenuBarStaticLayer?
        let patches: [MenuBarSlotPatch]
        let slotKeys: [MenuBarSlotKey]
    }

    fileprivate struct Column {
        enum Content {
            case icon(PerformanceMetric)
            case trend([PerformanceMetric])
            case processors
            case networkTrend
            case trioPlaceholder
        }

        let width: CGFloat
        let content: Content
    }

    fileprivate enum TextItem {
        case metric(PerformanceMetric)
        case trio(width: CGFloat)

        var isTrio: Bool {
            if case .trio = self { return true }
            return false
        }
    }

    /// 预烘焙经过 CoreText `tnum` 等宽数字塑形后的字形表，并用栈缓冲区零堆分配调用 CTFontDrawGlyphs。
    private struct GlyphTable: @unchecked Sendable {
        private static let prebakedCharacters = "0123456789%.°CBKMGT/s↑↓— CPUGRAMTEN"

        let font: CTFont
        let ascent: CGFloat
        let descent: CGFloat
        private let map: [UniChar: (glyph: CGGlyph, advance: CGFloat)]

        init(_ nsFont: NSFont) {
            let ct = nsFont as CTFont
            self.font = ct
            self.ascent = CTFontGetAscent(ct)
            self.descent = CTFontGetDescent(ct)
            var table: [UniChar: (CGGlyph, CGFloat)] = [:]
            table.reserveCapacity(Self.prebakedCharacters.utf16.count)
            for ch in Self.prebakedCharacters {
                let s = String(ch)
                guard s.utf16.count == 1, let codeUnit = s.utf16.first else { continue }
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: nsFont]))
                if let runs = CTLineGetGlyphRuns(line) as? [CTRun],
                   runs.count == 1,
                   CTRunGetGlyphCount(runs[0]) == 1 {
                    var glyph: CGGlyph = 0
                    var advance = CGSize.zero
                    CTRunGetGlyphs(runs[0], CFRange(location: 0, length: 1), &glyph)
                    CTRunGetAdvances(runs[0], CFRange(location: 0, length: 1), &advance)
                    if glyph != 0 {
                        table[codeUnit] = (glyph, advance.width)
                    }
                }
            }
            self.map = table
        }

        func measureWidth(_ text: String) -> CGFloat {
            var total: CGFloat = 0
            for unit in text.utf16 {
                guard let entry = map[unit] else {
                    let line = makeFallbackLine(text)
                    return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                }
                total += entry.advance
            }
            return total
        }

        func draw(_ text: String, at origin: CGPoint, flipped: Bool, in context: CGContext) {
            let count = text.utf16.count
            guard count > 0 else { return }
            withUnsafeTemporaryAllocation(of: CGGlyph.self, capacity: count) { glyphBuf in
                withUnsafeTemporaryAllocation(of: CGPoint.self, capacity: count) { posBuf in
                    var x = origin.x
                    var written = 0
                    for unit in text.utf16 {
                        guard let entry = map[unit] else {
                            drawFallback(text, at: origin, flipped: flipped, in: context)
                            return
                        }
                        glyphBuf[written] = entry.glyph
                        posBuf[written] = CGPoint(x: x, y: flipped ? 0 : origin.y)
                        x += entry.advance
                        written += 1
                    }
                    guard written > 0,
                          let glyphsPtr = glyphBuf.baseAddress,
                          let posPtr = posBuf.baseAddress else { return }
                    if flipped {
                        context.saveGState()
                        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                        context.translateBy(x: 0, y: origin.y)
                        CTFontDrawGlyphs(font, glyphsPtr, posPtr, written, context)
                        context.restoreGState()
                    } else {
                        context.textMatrix = .identity
                        CTFontDrawGlyphs(font, glyphsPtr, posPtr, written, context)
                    }
                }
            }
        }

        private func makeFallbackLine(_ text: String) -> CTLine {
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ]
            return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        }

        private func drawFallback(_ text: String, at origin: CGPoint, flipped: Bool, in context: CGContext) {
            let line = makeFallbackLine(text)
            context.saveGState()
            if flipped {
                context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                context.translateBy(x: 0, y: origin.y)
                context.textPosition = CGPoint(x: origin.x, y: 0)
            } else {
                context.textMatrix = .identity
                context.textPosition = origin
            }
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }

    private struct TextTables: @unchecked Sendable {
        let readoutLabel = GlyphTable(.systemFont(ofSize: 8, weight: .semibold))
        let readoutNumber = GlyphTable(.monospacedDigitSystemFont(ofSize: 10, weight: .semibold))
        let textLabel = GlyphTable(.systemFont(ofSize: 8, weight: .semibold))
        let textValue = GlyphTable(.monospacedDigitSystemFont(ofSize: 10, weight: .medium))
        let textNet = GlyphTable(.monospacedDigitSystemFont(ofSize: 8.5, weight: .medium))
    }

    static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let templateColor = CGColor(gray: 0, alpha: 1)
    private static let darkMenuBarColor = CGColor(colorSpace: sRGBColorSpace, components: [1, 1, 1, 1])
        ?? CGColor(red: 1, green: 1, blue: 1, alpha: 1)
    private static let lightMenuBarColor = CGColor(colorSpace: sRGBColorSpace, components: [0, 0, 0, 0.92])
        ?? CGColor(red: 0, green: 0, blue: 0, alpha: 0.92)
    private static let textTables = TextTables()
    fileprivate static let textGap: CGFloat = 1
    fileprivate static let networkArrowStride: CGFloat = 7.8
    fileprivate static let textLabelAlpha: CGFloat = 0.78
    fileprivate static let textLabelBaseline: CGFloat = 13.0
    fileprivate static let textValueBaseline: CGFloat = 3.5
    fileprivate static let textNetUpBaseline: CGFloat = 12.75
    fileprivate static let textNetDownBaseline: CGFloat = 3.25

    fileprivate static func chartGap(for style: PerformanceMenuBarStyle) -> CGFloat {
        style == .icons ? 2 : 3
    }

    /// 必须先在主线程触发字体字形表与品牌遮罩图的懒加载，后续即可在后台线程安全调用 `makeCGImage` 或 `PerformanceMenuBarLayerRenderer`。
    static func prepareForBackgroundRendering() {
        _ = textTables
        _ = BrandMark.menuBarCGImage(needsAttention: false)
        _ = BrandMark.menuBarCGImage(needsAttention: true)
    }

    fileprivate static func leadingOffset(showBrand: Bool) -> CGFloat {
        showBrand ? 19 : 0
    }

    fileprivate static func textColumnWidth(for metric: PerformanceMetric) -> CGFloat {
        switch metric {
        case .cpu, .gpu, .memory: 29
        case .temperature: 32
        case .network: 41
        }
    }

    fileprivate static func menuBarNetwork(_ snapshot: PerformanceSnapshot) -> NetworkUsage? {
        guard let network = snapshot.network,
              network.downloadBytesPerSecond.isFinite,
              network.uploadBytesPerSecond.isFinite else { return nil }
        return NetworkUsage(
            downloadBytesPerSecond: NetworkUsage.menuBarRate(network.downloadBytesPerSecond),
            uploadBytesPerSecond: NetworkUsage.menuBarRate(network.uploadBytesPerSecond)
        )
    }

    fileprivate static func menuBarText(_ metric: PerformanceMetric, snapshot: PerformanceSnapshot) -> String {
        if metric == .network {
            if let network = menuBarNetwork(snapshot) {
                return "↑\(network.compactUpload) ↓\(network.compactDownload)"
            }
            return "—"
        }
        return snapshot.text(metric, compact: true)
    }

    static func backingScale() -> CGFloat {
        max(2, NSScreen.screens.map(\.backingScaleFactor).max() ?? 2)
    }

    fileprivate static func textLayout(
        metrics: [PerformanceMetric],
        showBrand: Bool,
        trioSlot: MenuBarTrioSlot?
    ) -> (totalWidth: CGFloat, items: [(item: TextItem, x: CGFloat, width: CGFloat)], trioOriginX: CGFloat?) {
        let leading = leadingOffset(showBrand: showBrand)
        var rawItems: [TextItem] = metrics.map(TextItem.metric)
        if let trioSlot, trioSlot.width > 0 {
            let insertion = min(max(0, trioSlot.insertIndex), rawItems.count)
            rawItems.insert(.trio(width: trioSlot.width), at: insertion)
        }

        var x = leading
        var items: [(item: TextItem, x: CGFloat, width: CGFloat)] = []
        items.reserveCapacity(rawItems.count)
        var trioOriginX: CGFloat?

        for (index, item) in rawItems.enumerated() {
            if index > 0 {
                let previous = rawItems[index - 1]
                let gap = (previous.isTrio || item.isTrio) ? (trioSlot?.spacing ?? textGap) : textGap
                x += gap
            }
            let itemWidth: CGFloat
            switch item {
            case .metric(let metric):
                itemWidth = textColumnWidth(for: metric)
            case .trio(let width):
                itemWidth = width
                trioOriginX = x
            }
            items.append((item: item, x: x, width: itemWidth))
            x += itemWidth
        }
        return (totalWidth: max(leading, x), items: items, trioOriginX: trioOriginX)
    }

    fileprivate static func chartLayout(
        metrics: [PerformanceMetric],
        style: PerformanceMenuBarStyle,
        combined: Bool,
        showBrand: Bool,
        trioSlot: MenuBarTrioSlot?
    ) -> (totalWidth: CGFloat, columns: [(column: Column, x: CGFloat)], trioOriginX: CGFloat?) {
        let columns = chartColumns(for: metrics, style: style, combined: combined, trioSlot: trioSlot)
        let defaultGap = chartGap(for: style)
        let leading = leadingOffset(showBrand: showBrand)
        var x = leading
        var positioned: [(column: Column, x: CGFloat)] = []
        positioned.reserveCapacity(columns.count)
        var trioOriginX: CGFloat?

        for (index, column) in columns.enumerated() {
            let isTrio: Bool = if case .trioPlaceholder = column.content { true } else { false }
            if index > 0 {
                let prevIsTrio: Bool = if case .trioPlaceholder = columns[index - 1].content { true } else { false }
                let gap = (isTrio || prevIsTrio) ? (trioSlot?.spacing ?? defaultGap) : defaultGap
                x += gap
            }
            if isTrio {
                trioOriginX = x
            }
            positioned.append((column: column, x: x))
            x += column.width
        }
        return (totalWidth: max(leading, x), columns: positioned, trioOriginX: trioOriginX)
    }

    static func width(for configuration: PerformanceConfig, trioSlot: MenuBarTrioSlot? = nil) -> CGFloat {
        let metrics = configuration.metrics
        guard !metrics.isEmpty else {
            if let trioSlot, trioSlot.width > 0 {
                return trioSlot.width
            }
            return 18
        }
        let showBrand = !configuration.hideBrandIcon
        let style = configuration.menuBarStyle
        if style == .text {
            return textLayout(metrics: metrics, showBrand: showBrand, trioSlot: trioSlot).totalWidth
        }
        let combined = configuration.canCombineProcessors && configuration.combineProcessors
        return chartLayout(metrics: metrics, style: style, combined: combined, showBrand: showBrand, trioSlot: trioSlot).totalWidth
    }

    static func trioOriginX(for configuration: PerformanceConfig, trioSlot: MenuBarTrioSlot) -> CGFloat {
        let metrics = configuration.metrics
        guard !metrics.isEmpty else { return 0 }
        let showBrand = !configuration.hideBrandIcon
        let style = configuration.menuBarStyle
        if style == .text {
            return textLayout(metrics: metrics, showBrand: showBrand, trioSlot: trioSlot).trioOriginX ?? 0
        }
        let combined = configuration.canCombineProcessors && configuration.combineProcessors
        return chartLayout(metrics: metrics, style: style, combined: combined, showBrand: showBrand, trioSlot: trioSlot).trioOriginX ?? 0
    }

    static func metric(atX x: CGFloat, configuration: PerformanceConfig, trioSlot: MenuBarTrioSlot? = nil) -> PerformanceMetric? {
        metric(at: CGPoint(x: x, y: 16), inHeight: 22, configuration: configuration, trioSlot: trioSlot)
    }

    /// 根据状态栏内容坐标（未翻转，原点在左下角）定位点击对应的监控指标；点击左侧品牌图标、三合一插槽或超出范围返回 nil。
    static func metric(at point: CGPoint, inHeight height: CGFloat = 22, configuration: PerformanceConfig, trioSlot: MenuBarTrioSlot? = nil) -> PerformanceMetric? {
        let metrics = configuration.metrics
        guard configuration.isActive, !metrics.isEmpty else { return nil }
        let showBrand = !configuration.hideBrandIcon
        let leading = leadingOffset(showBrand: showBrand)
        let x = point.x
        guard x >= leading else { return nil }

        let style = configuration.menuBarStyle
        if style == .text {
            let layout = textLayout(metrics: metrics, showBrand: showBrand, trioSlot: trioSlot)
            let items = layout.items
            for (index, entry) in items.enumerated() {
                let start: CGFloat
                if index == 0 {
                    start = entry.item.isTrio ? entry.x : leading
                } else {
                    let prevIsTrio = items[index - 1].item.isTrio
                    start = (entry.item.isTrio || prevIsTrio) ? entry.x : entry.x - textGap * 0.5
                }
                let end: CGFloat
                if index + 1 < items.count {
                    let nextIsTrio = items[index + 1].item.isTrio
                    end = (entry.item.isTrio || nextIsTrio) ? entry.x + entry.width : entry.x + entry.width + textGap * 0.5
                } else {
                    end = entry.x + entry.width
                }
                if x >= start && x <= end {
                    if case .metric(let metric) = entry.item {
                        return metric
                    }
                    return nil
                }
            }
            return nil
        }

        let combined = configuration.canCombineProcessors && configuration.combineProcessors
        let layout = chartLayout(metrics: metrics, style: style, combined: combined, showBrand: showBrand, trioSlot: trioSlot)
        let columns = layout.columns
        let gap = chartGap(for: style)
        for (index, entry) in columns.enumerated() {
            let isTrio: Bool = if case .trioPlaceholder = entry.column.content { true } else { false }
            let start: CGFloat
            if index == 0 {
                start = isTrio ? entry.x : leading
            } else {
                let prevIsTrio: Bool = if case .trioPlaceholder = columns[index - 1].column.content { true } else { false }
                start = (isTrio || prevIsTrio) ? entry.x : entry.x - gap * 0.5
            }
            let end: CGFloat
            if index + 1 < columns.count {
                let nextIsTrio: Bool = if case .trioPlaceholder = columns[index + 1].column.content { true } else { false }
                end = (isTrio || nextIsTrio) ? entry.x + entry.column.width : entry.x + entry.column.width + gap * 0.5
            } else {
                end = entry.x + entry.column.width
            }
            if x >= start && x <= end {
                switch entry.column.content {
                case .icon(let metric):
                    return metric
                case .processors:
                    return .cpu
                case .networkTrend:
                    return .network
                case .trend(let rows):
                    if rows.count == 2 && point.y < height * 0.5 {
                        return rows[1]
                    }
                    return rows.first
                case .trioPlaceholder:
                    return nil
                }
            }
        }
        return nil
    }

    static func visualKey(
        snapshot: PerformanceSnapshot,
        history: PerformanceHistory = PerformanceHistory(),
        configuration: PerformanceConfig,
        needsAttention: Bool,
        scale: CGFloat = backingScale(),
        trioSlot: MenuBarTrioSlot? = nil
    ) -> VisualKey {
        let metrics = configuration.metrics
        let visual = configuration.visualSignature
        let effectiveAttention = configuration.hideBrandIcon ? false : needsAttention
        let quantizedScale = max(1, Int(scale.rounded()))
        guard !metrics.isEmpty else {
            return VisualKey(
                visual: visual, needsAttention: needsAttention,
                scale: quantizedScale, trioSlot: trioSlot, texts: [], iconLevels: [], trendPoints: []
            )
        }
        switch configuration.menuBarStyle {
        case .text:
            return VisualKey(
                visual: visual, needsAttention: effectiveAttention,
                scale: quantizedScale, trioSlot: trioSlot,
                texts: metrics.map { menuBarText($0, snapshot: snapshot) },
                iconLevels: [], trendPoints: []
            )
        case .icons:
            let combined = configuration.canCombineProcessors && configuration.combineProcessors
            let levels = metrics.flatMap { metric -> [Int] in
                if metric == .network {
                    guard let network = menuBarNetwork(snapshot) else { return [-1, -1] }
                    return [
                        iconPixelLevel(for: .network, value: NetworkUsage.gaugePercent(network.uploadBytesPerSecond),
                                       combined: combined, scale: CGFloat(quantizedScale)),
                        iconPixelLevel(for: .network, value: NetworkUsage.gaugePercent(network.downloadBytesPerSecond),
                                       combined: combined, scale: CGFloat(quantizedScale)),
                    ]
                }
                return [iconPixelLevel(for: metric, value: snapshot.value(metric), combined: combined, scale: CGFloat(quantizedScale))]
            }
            return VisualKey(
                visual: visual, needsAttention: effectiveAttention,
                scale: quantizedScale, trioSlot: trioSlot, texts: [], iconLevels: levels, trendPoints: []
            )
        case .trend:
            let combined = configuration.canCombineProcessors && configuration.combineProcessors
            let texts = metrics.map { menuBarText($0, snapshot: snapshot) }
            let (netDownload, netUpload) = networkSeries(snapshot: snapshot, history: history)
            let netScale = networkTrendScale(download: netDownload, upload: netUpload)
            let points = metrics.flatMap { metric -> [[Int?]] in
                if metric == .network {
                    return [
                        quantizedTrendPoints(netDownload, scale: netScale, height: 19, scaleFactor: CGFloat(quantizedScale)),
                        quantizedTrendPoints(netUpload, scale: netScale, height: 19, scaleFactor: CGFloat(quantizedScale)),
                    ]
                }
                let samples = series(for: metric, snapshot: snapshot, history: history)
                let isCombinedProcessor = combined && (metric == .cpu || metric == .gpu)
                let scaleRange = isCombinedProcessor ? 0...100 : trendScale(samples)
                let height: CGFloat = isCombinedProcessor ? 19 : 8
                return [quantizedTrendPoints(samples, scale: scaleRange, height: height, scaleFactor: CGFloat(quantizedScale))]
            }
            return VisualKey(
                visual: visual, needsAttention: effectiveAttention,
                scale: quantizedScale, trioSlot: trioSlot, texts: texts, iconLevels: [], trendPoints: points
            )
        }
    }

    fileprivate static func quantizedTrendPoints(
        _ samples: [Double?],
        scale scaleRange: ClosedRange<Double>,
        height: CGFloat,
        scaleFactor: CGFloat
    ) -> [Int?] {
        samples.map { value in
            guard let value, value.isFinite else { return nil }
            let bounded = min(scaleRange.upperBound, max(scaleRange.lowerBound, value))
            let fraction = CGFloat((bounded - scaleRange.lowerBound) / (scaleRange.upperBound - scaleRange.lowerBound))
            let y = (height - 2) * fraction
            return Int((y * scaleFactor).rounded())
        }
    }

    fileprivate static func iconPixelLevel(for metric: PerformanceMetric, value: Double?, combined: Bool, scale: CGFloat) -> Int {
        guard let value, value.isFinite else { return -1 }
        switch metric {
        case .temperature:
            let fraction = CGFloat(min(100, max(0, value))) / 100
            return Int((6 * fraction * scale).rounded())
        case .cpu, .gpu, .memory, .network:
            guard value > 0 else { return 0 }
            let dimension: CGFloat
            switch metric {
            case .cpu: dimension = 8
            case .gpu: dimension = combined ? 8 : 7
            case .memory: dimension = 11
            case .network: dimension = 10
            case .temperature: dimension = 6
            }
            return max(1, Int((dimension * CGFloat(min(100, value) / 100) * scale).rounded()))
        }
    }

    static func make(snapshot: PerformanceSnapshot, history: PerformanceHistory = PerformanceHistory(),
                     configuration: PerformanceConfig, needsAttention: Bool,
                     trioSlot: MenuBarTrioSlot? = nil) -> NSImage {
        let brand = BrandMark.menuBarImage(needsAttention: needsAttention)
        let metrics = configuration.metrics
        guard !metrics.isEmpty else { return brand }
        let brandCG = BrandMark.menuBarCGImage(needsAttention: needsAttention)
        if let rendered = makeCGImage(
            snapshot: snapshot,
            history: history,
            configuration: configuration,
            needsAttention: needsAttention,
            tint: .template,
            scale: backingScale(),
            brandCG: brandCG,
            trioSlot: trioSlot
        ) {
            let image = NSImage(cgImage: rendered.image, size: rendered.size)
            image.isTemplate = true
            return image
        }
        return brand
    }

    /// 线程安全的纯 CoreGraphics + CoreText 渲染入口，可在后台队列调用。
    static func makeCGImage(
        snapshot: PerformanceSnapshot,
        history: PerformanceHistory = PerformanceHistory(),
        configuration: PerformanceConfig,
        needsAttention: Bool,
        tint: Tint,
        scale: CGFloat,
        brandCG: CGImage?,
        renderer: PerformanceMenuBarRenderer? = nil,
        trioSlot: MenuBarTrioSlot? = nil
    ) -> (image: CGImage, size: NSSize)? {
        let metrics = configuration.metrics
        let safeScale = max(1, scale)
        let color = tint.cgColor
        let activeRenderer = renderer ?? PerformanceMenuBarRenderer()

        guard !metrics.isEmpty else {
            guard let brandCG else { return nil }
            let size = NSSize(width: 18, height: 18)
            let image = activeRenderer.makeImage(
                size: size, scale: safeScale, isAlphaOnly: tint.isAlphaOnly, flipped: false
            ) { context in
                context.setFillColor(color)
                context.setStrokeColor(color)
                drawMaskedBrand(brandCG, in: CGRect(x: 0, y: 0, width: 18, height: 18), context: context)
            }
            guard let image else { return nil }
            return (image, size)
        }

        let showBrand = !configuration.hideBrandIcon
        let style = configuration.menuBarStyle
        if style == .text {
            return makeTextCGImage(
                snapshot: snapshot, metrics: metrics, showBrand: showBrand,
                brandCG: brandCG, color: color, isAlphaOnly: tint.isAlphaOnly,
                scale: safeScale, renderer: activeRenderer, trioSlot: trioSlot
            )
        }

        let combined = configuration.canCombineProcessors && configuration.combineProcessors
        let layout = chartLayout(metrics: metrics, style: style, combined: combined, showBrand: showBrand, trioSlot: trioSlot)
        let size = NSSize(width: layout.totalWidth, height: 22)
        let image = activeRenderer.makeImage(
            size: size, scale: safeScale, isAlphaOnly: tint.isAlphaOnly, flipped: true
        ) { context in
            context.setStrokeColor(color)
            context.setFillColor(color)
            context.setAlpha(1)
            if showBrand, let brandCG {
                context.saveGState()
                context.translateBy(x: 0, y: 20)
                context.scaleBy(x: 1, y: -1)
                drawMaskedBrand(brandCG, in: CGRect(x: 0, y: 0, width: 18, height: 18), context: context)
                context.restoreGState()
            }

            for entry in layout.columns {
                if case .trioPlaceholder = entry.column.content { continue }
                context.saveGState()
                context.translateBy(x: entry.x, y: 0)
                draw(entry.column, style: style, snapshot: snapshot, history: history, in: context)
                context.restoreGState()
            }
        }
        guard let image else { return nil }
        return (image, size)
    }

    fileprivate static func drawMaskedBrand(_ brandCG: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.clip(to: rect, mask: brandCG)
        context.fill(rect)
        context.restoreGState()
    }

    fileprivate static func chartColumns(
        for metrics: [PerformanceMetric],
        style: PerformanceMenuBarStyle,
        combined: Bool,
        trioSlot: MenuBarTrioSlot? = nil
    ) -> [Column] {
        var columns: [Column] = []
        var addedProcessors = false
        var pendingRows: [PerformanceMetric] = []
        let targetInsertIndex: Int? = if let trioSlot, trioSlot.width > 0 {
            min(max(0, trioSlot.insertIndex), metrics.count)
        } else {
            nil
        }
        var insertedTrio = false

        func flushPending() {
            var index = 0
            while index < pendingRows.count {
                let end = min(index + 2, pendingRows.count)
                let rows = Array(pendingRows[index..<end])
                columns.append(Column(width: rows.contains(.temperature) ? 74 : 67, content: .trend(rows)))
                index = end
            }
            pendingRows.removeAll(keepingCapacity: true)
        }

        func appendTrioIfNeeded(at metricIndex: Int) {
            guard !insertedTrio, let targetInsertIndex, metricIndex == targetInsertIndex, let trioSlot else { return }
            insertedTrio = true
            if style == .trend { flushPending() }
            columns.append(Column(width: trioSlot.width, content: .trioPlaceholder))
        }

        for (index, metric) in metrics.enumerated() {
            appendTrioIfNeeded(at: index)
            if combined && (metric == .cpu || metric == .gpu) {
                if !addedProcessors {
                    addedProcessors = true
                    if style == .trend { flushPending() }
                    columns.append(Column(width: style == .icons ? PerformanceMenuBarGlyphs.width : 55, content: .processors))
                }
                continue
            }
            if style == .icons {
                columns.append(Column(width: PerformanceMenuBarGlyphs.width, content: .icon(metric)))
            } else if metric == .network {
                flushPending()
                columns.append(Column(width: 64, content: .networkTrend))
            } else {
                pendingRows.append(metric)
            }
        }
        appendTrioIfNeeded(at: metrics.count)
        if style == .trend {
            flushPending()
        }
        return columns
    }

    fileprivate static func draw(_ column: Column, style: PerformanceMenuBarStyle, snapshot: PerformanceSnapshot,
                                 history: PerformanceHistory, in context: CGContext) {
        switch column.content {
        case .icon(.network):
            context.translateBy(x: 0, y: 2)
            PerformanceMenuBarGlyphs.drawNetwork(menuBarNetwork(snapshot), in: context)
        case .icon(let metric):
            context.translateBy(x: 0, y: 2)
            PerformanceMenuBarGlyphs.draw(metric, value: snapshot.value(metric), in: context)
        case .processors where style == .icons:
            context.translateBy(x: 0, y: 2)
            PerformanceMenuBarGlyphs.drawProcessors(cpu: snapshot.cpu, gpu: snapshot.gpu, in: context)
        case .processors:
            drawProcessorTrend(width: column.width, snapshot: snapshot, history: history, in: context)
        case .networkTrend:
            drawNetworkTrend(width: column.width, snapshot: snapshot, history: history, in: context)
        case .trend(let metrics):
            for (index, metric) in metrics.enumerated() {
                let y: CGFloat = metrics.count == 2 ? CGFloat(index) * 11 + 0.5 : 6
                drawReadout(metric.barLabel, value: menuBarText(metric, snapshot: snapshot),
                            trailing: column.width - 17, y: y, in: context)
                let rect = CGRect(x: column.width - 15, y: y + 1, width: 15, height: 8)
                let samples = series(for: metric, snapshot: snapshot, history: history)
                drawBaseline(rect, in: context)
                drawLine(samples, scale: trendScale(samples), rect: rect, in: context)
            }
        case .trioPlaceholder:
            break
        }
    }

    private static func drawProcessorTrend(width: CGFloat, snapshot: PerformanceSnapshot,
                                           history: PerformanceHistory, in context: CGContext) {
        drawReadout("C", value: snapshot.text(.cpu, compact: true), trailing: width - 17, y: 0.5, in: context)
        drawReadout("G", value: snapshot.text(.gpu, compact: true), trailing: width - 17, y: 11.5, in: context)
        let rect = CGRect(x: width - 15, y: 1.5, width: 15, height: 19)
        drawBaseline(rect, in: context)
        drawLine(series(for: .gpu, snapshot: snapshot, history: history), scale: 0...100,
                 rect: rect, dashed: true, in: context)
        drawLine(series(for: .cpu, snapshot: snapshot, history: history), scale: 0...100, rect: rect, in: context)
    }

    private static func drawNetworkTrend(width: CGFloat, snapshot: PerformanceSnapshot,
                                         history: PerformanceHistory, in context: CGContext) {
        let net = menuBarNetwork(snapshot)
        drawReadout("↑", value: net?.compactUpload ?? "—", trailing: width - 17, y: 0.5, in: context)
        drawReadout("↓", value: net?.compactDownload ?? "—", trailing: width - 17, y: 11.5, in: context)
        let rect = CGRect(x: width - 15, y: 1.5, width: 15, height: 19)
        let (download, upload) = networkSeries(snapshot: snapshot, history: history)
        let scale = networkTrendScale(download: download, upload: upload)
        drawBaseline(rect, in: context)
        drawLine(upload, scale: scale, rect: rect, dashed: true, in: context)
        drawLine(download, scale: scale, rect: rect, in: context)
    }

    private static func drawReadout(_ name: String, value: String, trailing: CGFloat, y: CGFloat, in context: CGContext) {
        let baseline = y + 8.5
        let labelTable = textTables.readoutLabel
        let numberTable = textTables.readoutNumber
        labelTable.draw(name, at: CGPoint(x: 0, y: (baseline - 8) + labelTable.ascent), flipped: true, in: context)
        let numberWidth = numberTable.measureWidth(value)
        numberTable.draw(value, at: CGPoint(x: (trailing - numberWidth).rounded(), y: (baseline - 10) + numberTable.ascent),
                         flipped: true, in: context)
    }

    fileprivate static func series(for metric: PerformanceMetric, snapshot: PerformanceSnapshot,
                                   history: PerformanceHistory) -> [Double?] {
        let values = history.values(for: metric)
        return values.isEmpty ? [snapshot.value(metric)] : values
    }

    fileprivate static func networkSeries(snapshot: PerformanceSnapshot,
                                          history: PerformanceHistory) -> (download: [Double?], upload: [Double?]) {
        let raw = history.networkSeries()
        if raw.download.isEmpty && raw.upload.isEmpty {
            let net = menuBarNetwork(snapshot)
            return ([net?.downloadBytesPerSecond], [net?.uploadBytesPerSecond])
        }
        return (
            raw.download.map { $0.map(NetworkUsage.menuBarRate) },
            raw.upload.map { $0.map(NetworkUsage.menuBarRate) }
        )
    }

    fileprivate static func networkTrendScale(download: [Double?], upload: [Double?]) -> ClosedRange<Double> {
        let peak = (download + upload).compactMap { $0 }.filter(\.isFinite).max() ?? 0
        return 0...max(1024, peak)
    }

    fileprivate static func trendScale(_ samples: [Double?]) -> ClosedRange<Double> {
        let available = samples.compactMap { $0 }.filter(\.isFinite)
        guard let low = available.min(), let high = available.max() else { return 0...100 }
        let span = max(30, high - low)
        let floor = max(0, min(max(100, high) - span, (low + high - span) / 2))
        return floor...(floor + span)
    }

    private static func drawBaseline(_ rect: CGRect, in context: CGContext) {
        context.saveGState()
        context.setAlpha(0.22)
        context.fill(CGRect(x: rect.minX, y: rect.maxY - 0.5, width: rect.width, height: 0.5))
        context.restoreGState()
    }

    private static func drawLine(_ samples: [Double?], scale: ClosedRange<Double>, rect: CGRect,
                                 dashed: Bool = false, in context: CGContext) {
        let padding = PerformanceHistory.capacity - samples.count
        let spacing = (rect.width - 2) / CGFloat(PerformanceHistory.capacity - 1)
        let points: [CGPoint?] = samples.enumerated().map { index, value in
            guard let value, value.isFinite else { return nil }
            let bounded = min(scale.upperBound, max(scale.lowerBound, value))
            let fraction = CGFloat((bounded - scale.lowerBound) / (scale.upperBound - scale.lowerBound))
            return CGPoint(x: rect.minX + 1 + CGFloat(padding + index) * spacing,
                           y: rect.maxY - 1 - (rect.height - 2) * fraction)
        }

        context.saveGState()
        context.setAlpha(dashed ? 0.75 : 1)
        context.setLineWidth(1)
        context.setLineJoin(.round)
        context.setLineCap(dashed ? .butt : .round)
        if dashed { context.setLineDash(phase: 0, lengths: [1.5, 1]) }
        let path = CGMutablePath()
        for (index, point) in points.enumerated() {
            guard let point else { continue }
            let hasPrevious = index > 0 && points[index - 1] != nil
            let hasNext = index + 1 < points.count && points[index + 1] != nil
            if hasPrevious { path.addLine(to: point) } else { path.move(to: point) }
            if !hasPrevious && !hasNext || index == points.count - 1 {
                context.fillEllipse(in: CGRect(x: point.x - 0.65, y: point.y - 0.65, width: 1.3, height: 1.3))
            }
        }
        context.addPath(path)
        context.strokePath()
        context.restoreGState()
    }

    fileprivate static func drawStaticTextColumnHeaders(
        metrics: [PerformanceMetric],
        showBrand: Bool,
        trioSlot: MenuBarTrioSlot? = nil,
        in context: CGContext
    ) {
        let layout = textLayout(metrics: metrics, showBrand: showBrand, trioSlot: trioSlot)
        let labelTable = textTables.textLabel

        context.saveGState()
        context.setAlpha(textLabelAlpha)
        for entry in layout.items {
            guard case .metric(let metric) = entry.item, metric != .network else { continue }
            let label = metric.barLabel
            let labelX = entry.x + (entry.width - labelTable.measureWidth(label)) / 2
            labelTable.draw(label, at: CGPoint(x: labelX, y: textLabelBaseline), flipped: false, in: context)
        }
        context.restoreGState()
    }

    fileprivate static func drawTextMetricValue(_ text: String, width: CGFloat, in context: CGContext) {
        let valueTable = textTables.textValue
        let valueX = (width - valueTable.measureWidth(text)) / 2
        valueTable.draw(text, at: CGPoint(x: valueX, y: textValueBaseline), flipped: false, in: context)
    }

    fileprivate static func drawTextNetworkValues(up: String, down: String, width: CGFloat, in context: CGContext) {
        let netTable = textTables.textNet
        let upWidth = netTable.measureWidth(up)
        let downWidth = netTable.measureWidth(down)
        let maxValueWidth = max(upWidth, downWidth)
        let blockWidth = min(width, networkArrowStride + maxValueWidth)
        let arrowX = max(0, (width - blockWidth) / 2)
        let blockRight = arrowX + blockWidth
        let valueMinX = arrowX + networkArrowStride
        let upX = max(valueMinX, blockRight - upWidth)
        let downX = max(valueMinX, blockRight - downWidth)

        context.saveGState()
        context.setAlpha(textLabelAlpha)
        netTable.draw("↑", at: CGPoint(x: arrowX, y: textNetUpBaseline), flipped: false, in: context)
        netTable.draw("↓", at: CGPoint(x: arrowX, y: textNetDownBaseline), flipped: false, in: context)
        context.restoreGState()

        netTable.draw(up, at: CGPoint(x: upX, y: textNetUpBaseline), flipped: false, in: context)
        netTable.draw(down, at: CGPoint(x: downX, y: textNetDownBaseline), flipped: false, in: context)
    }

    /// 紧凑间距的文字样式（网速列双行显示上传/下载）。
    private static func makeTextCGImage(
        snapshot: PerformanceSnapshot,
        metrics: [PerformanceMetric],
        showBrand: Bool,
        brandCG: CGImage?,
        color: CGColor,
        isAlphaOnly: Bool,
        scale: CGFloat,
        renderer: PerformanceMenuBarRenderer,
        trioSlot: MenuBarTrioSlot? = nil
    ) -> (image: CGImage, size: NSSize)? {
        let layout = textLayout(metrics: metrics, showBrand: showBrand, trioSlot: trioSlot)
        let size = NSSize(width: layout.totalWidth, height: 22)
        let image = renderer.makeImage(
            size: size, scale: scale, isAlphaOnly: isAlphaOnly, flipped: false
        ) { context in
            context.setFillColor(color)
            context.setStrokeColor(color)
            context.setAlpha(1)
            if showBrand, let brandCG {
                drawMaskedBrand(brandCG, in: CGRect(x: 0, y: 2, width: 18, height: 18), context: context)
            }
            drawStaticTextColumnHeaders(metrics: metrics, showBrand: showBrand, trioSlot: trioSlot, in: context)

            for entry in layout.items {
                guard case .metric(let metric) = entry.item else { continue }
                let colWidth = entry.width
                if metric == .network {
                    let net = menuBarNetwork(snapshot)
                    context.saveGState()
                    context.translateBy(x: entry.x, y: 0)
                    drawTextNetworkValues(
                        up: net?.compactUpload ?? "—",
                        down: net?.compactDownload ?? "—",
                        width: colWidth,
                        in: context
                    )
                    context.restoreGState()
                } else {
                    context.saveGState()
                    context.translateBy(x: entry.x, y: 0)
                    drawTextMetricValue(menuBarText(metric, snapshot: snapshot), width: colWidth, in: context)
                    context.restoreGState()
                }
            }
        }
        guard let image else { return nil }
        return (image, size)
    }
}
