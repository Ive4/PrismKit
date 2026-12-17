// SPDX-License-Identifier: MIT

import AppKit
import CoreGraphics
import CoreText
import Foundation

/// OCR 识别出的单段/单行区域（Vision 归一化坐标系，左下原点）。
struct TextBlockRect: Equatable, Sendable {
    let text: String
    let normalizedRect: CGRect
}

/// 翻译完成后的图文覆盖块。
struct TranslatedTextBlock: Equatable, Sendable {
    let sourceText: String
    let translatedText: String
    let normalizedRect: CGRect
}

enum CaptureTranslationError: LocalizedError, Equatable {
    case noTextDetected
    case translationFailed(sourceText: String, detail: String)

    var errorDescription: String? {
        switch self {
        case .noTextDetected:
            L("选区里没有识别到文字")
        case .translationFailed(_, let detail):
            detail
        }
    }
}

/// 将 Vision 按行识别的结果按视觉排版聚合为自然段落，降低翻译碎片化与 API 调用次数。
enum CaptureTranslationLayout {
    static func mergeLines(_ blocks: [RecognizedTextBlock]) -> [TextBlockRect] {
        let items: [TextBlockRect] = blocks.compactMap { block in
            let trimmed = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, block.rect.count == 4 else { return nil }
            let rect = CGRect(
                x: min(max(0, block.rect[0]), 1),
                y: min(max(0, block.rect[1]), 1),
                width: max(0, block.rect[2]),
                height: max(0, block.rect[3])
            ).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard rect.width > 0.001, rect.height > 0.001 else { return nil }
            return TextBlockRect(text: trimmed, normalizedRect: rect)
        }
        guard !items.isEmpty else { return [] }

        // 按视觉自上而下（normalizedRect.maxY 降序），同一行按从左到右排序
        let sorted = items.sorted { lhs, rhs in
            let lhsTop = lhs.normalizedRect.maxY
            let rhsTop = rhs.normalizedRect.maxY
            let sameRowThreshold = min(lhs.normalizedRect.height, rhs.normalizedRect.height) * 0.45
            if abs(lhsTop - rhsTop) > sameRowThreshold {
                return lhsTop > rhsTop
            }
            return lhs.normalizedRect.minX < rhs.normalizedRect.minX
        }

        var paragraphs: [TextBlockRect] = []
        for item in sorted {
            if let last = paragraphs.last, shouldMerge(previous: last, next: item) {
                let joined = joinText(last.text, item.text)
                let combinedRect = last.normalizedRect.union(item.normalizedRect)
                paragraphs[paragraphs.count - 1] = TextBlockRect(text: joined, normalizedRect: combinedRect)
            } else {
                paragraphs.append(item)
            }
        }
        return paragraphs
    }

    private static func shouldMerge(previous: TextBlockRect, next: TextBlockRect) -> Bool {
        let a = previous.normalizedRect
        let b = next.normalizedRect
        let minHeight = min(a.height, b.height)
        let maxHeight = max(a.height, b.height)
        guard minHeight > 0 else { return false }
        let ratio = maxHeight / minHeight
        guard ratio <= 1.75 else { return false }

        // 水平方向：有水平重叠，或左边界接近
        let overlapWidth = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        let horizontalNear = overlapWidth > -0.02 || abs(a.minX - b.minX) <= 0.08
        guard horizontalNear else { return false }

        // 垂直方向：同一行（中心接近）或紧邻下一行（间距 <= 0.85 倍行高）
        let verticalGap = a.minY - b.maxY
        if abs(a.midY - b.midY) <= maxHeight * 0.45 {
            return true
        }
        return verticalGap >= -maxHeight * 0.35 && verticalGap <= maxHeight * 0.85
    }

    private static func joinText(_ first: String, _ second: String) -> String {
        guard let lastScalar = first.unicodeScalars.last,
              let firstScalar = second.unicodeScalars.first else {
            return first + second
        }
        if isCJK(lastScalar) && isCJK(firstScalar) {
            return first + second
        }
        return first + " " + second
    }

    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0x3040...0x30FF).contains(v)
            || (0xAC00...0xD7AF).contains(v)
    }
}

/// 将翻译文本以自适应背景色和高对比度排版覆盖渲染回原截图，生成“译文覆盖贴图”。
enum CaptureTranslationRenderer {
    static func renderOverlay(baseImage: CGImage, blocks: [TranslatedTextBlock]) -> CGImage? {
        let width = baseImage.width
        let height = baseImage.height
        guard width > 0, height > 0 else { return nil }

        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(baseImage, in: fullRect)

        guard let pixelData = context.data?.assumingMemoryBound(to: UInt8.self) else {
            return context.makeImage()
        }

        for block in blocks {
            let trimmed = block.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let rawBox = CGRect(
                x: block.normalizedRect.minX * CGFloat(width),
                y: block.normalizedRect.minY * CGFloat(height),
                width: block.normalizedRect.width * CGFloat(width),
                height: block.normalizedRect.height * CGFloat(height)
            )
            let padX = min(6, max(2, rawBox.height * 0.12))
            let padY = min(5, max(2, rawBox.height * 0.1))
            let box = rawBox.insetBy(dx: -padX, dy: -padY).intersection(fullRect).integral
            guard box.width >= 8, box.height >= 8 else { continue }

            let bg = samplePerimeterColor(
                pixelData: pixelData,
                imageWidth: width,
                imageHeight: height,
                rect: box
            )
            let luminance = 0.299 * bg.r + 0.587 * bg.g + 0.114 * bg.b
            let textColor: CGColor = luminance >= 0.52
                ? CGColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1)
                : CGColor(red: 0.97, green: 0.97, blue: 0.99, alpha: 1)
            let fillColor = CGColor(red: bg.r, green: bg.g, blue: bg.b, alpha: 0.96)
            let borderColor: CGColor = luminance >= 0.52
                ? CGColor(red: 0, green: 0, blue: 0, alpha: 0.08)
                : CGColor(red: 1, green: 1, blue: 1, alpha: 0.12)

            let radius = min(8, min(box.width, box.height) * 0.2)
            let path = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.saveGState()
            context.addPath(path)
            context.setFillColor(fillColor)
            context.fillPath()
            context.addPath(path)
            context.setStrokeColor(borderColor)
            context.setLineWidth(1)
            context.strokePath()
            context.restoreGState()

            let insetBox = box.insetBy(dx: min(6, box.width * 0.08), dy: min(4, box.height * 0.08))
            guard insetBox.width >= 4, insetBox.height >= 4 else { continue }
            drawText(trimmed, in: insetBox, color: textColor, context: context)
        }

        return context.makeImage()
    }

    private struct RGB {
        let r: CGFloat
        let g: CGFloat
        let b: CGFloat
    }

    private static func samplePerimeterColor(
        pixelData: UnsafePointer<UInt8>,
        imageWidth: Int,
        imageHeight: Int,
        rect: CGRect
    ) -> RGB {
        // CGContext 数据缓冲顶部对应 y=0（而 CGContext 绘图坐标系左下为原点）
        let left = max(0, min(imageWidth - 1, Int(rect.minX)))
        let right = max(left, min(imageWidth - 1, Int(rect.maxX) - 1))
        let cgBottom = max(0, min(imageHeight - 1, Int(rect.minY)))
        let cgTop = max(cgBottom, min(imageHeight - 1, Int(rect.maxY) - 1))
        let rowTop = imageHeight - 1 - cgTop
        let rowBottom = imageHeight - 1 - cgBottom

        var sumR: CGFloat = 0
        var sumG: CGFloat = 0
        var sumB: CGFloat = 0
        var count: CGFloat = 0

        func sampleAt(px: Int, py: Int) {
            let x = max(0, min(imageWidth - 1, px))
            let y = max(0, min(imageHeight - 1, py))
            let offset = (y * imageWidth + x) * 4
            let a = max(CGFloat(pixelData[offset + 3]) / 255.0, 0.001)
            let r = min(1, CGFloat(pixelData[offset]) / 255.0 / a)
            let g = min(1, CGFloat(pixelData[offset + 1]) / 255.0 / a)
            let b = min(1, CGFloat(pixelData[offset + 2]) / 255.0 / a)
            sumR += r
            sumG += g
            sumB += b
            count += 1
        }

        let xStep = max(1, (right - left) / 6)
        for x in stride(from: left, through: right, by: xStep) {
            sampleAt(px: x, py: rowTop)
            sampleAt(px: x, py: rowBottom)
        }
        let yStep = max(1, (rowBottom - rowTop) / 4)
        for y in stride(from: rowTop, through: rowBottom, by: yStep) {
            sampleAt(px: left, py: y)
            sampleAt(px: right, py: y)
        }
        guard count > 0 else { return RGB(r: 0.96, g: 0.96, b: 0.97) }
        return RGB(r: sumR / count, g: sumG / count, b: sumB / count)
    }

    private static func drawText(_ text: String, in rect: CGRect, color: CGColor, context: CGContext) {
        let maxFont = min(max(12, rect.height * 0.85), 64)
        let minFont: CGFloat = 9
        var lo = minFont
        var hi = maxFont
        var bestFontSize = minFont

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = rect.height < 42 ? .center : .left

        func makeFramesetter(fontSize: CGFloat) -> CTFramesetter {
            let font = CTFontCreateWithName("PingFangSC-Medium" as CFString, fontSize, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
                NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): color,
                .paragraphStyle: paragraph,
            ]
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            return CTFramesetterCreateWithAttributedString(attrStr)
        }

        for _ in 0..<10 {
            let mid = (lo + hi) * 0.5
            let framesetter = makeFramesetter(fontSize: mid)
            var fitRange = CFRange(location: 0, length: 0)
            let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter,
                CFRange(location: 0, length: text.utf16.count),
                nil,
                CGSize(width: rect.width, height: CGFloat.greatestFiniteMagnitude),
                &fitRange
            )
            if suggested.height <= rect.height && suggested.width <= rect.width + 1 {
                bestFontSize = mid
                lo = mid
            } else {
                hi = mid
            }
        }

        let framesetter = makeFramesetter(fontSize: bestFontSize)
        var fitRange = CFRange(location: 0, length: 0)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: text.utf16.count),
            nil,
            CGSize(width: rect.width, height: rect.height),
            &fitRange
        )
        let verticalOffset = max(0, (rect.height - suggested.height) * 0.5)
        let drawRect = CGRect(
            x: rect.minX,
            y: rect.minY,
            width: rect.width,
            height: max(1, rect.height - verticalOffset)
        )
        let path = CGPath(rect: drawRect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        context.saveGState()
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
        context.restoreGState()
    }
}

/// 截图 OCR 分块识别 + 批量并发翻译 + 译文贴图合成协调器。
enum CaptureTranslationCoordinator {
    struct Output {
        let sourceText: String
        let translatedText: String
        let blocks: [TranslatedTextBlock]
        let overlayImage: CGImage?
    }

    static func translateImage(
        _ image: CGImage,
        config: TranslationConfig,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async throws -> Output {
        let rawBlocks = await Task.detached(priority: .userInitiated) {
            ContentExtractor.recognizeTextBlocksInSubprocess(in: image, isCancelled: isCancelled)
        }.value
        if isCancelled() || Task.isCancelled {
            throw CancellationError()
        }
        var merged = CaptureTranslationLayout.mergeLines(rawBlocks)
        guard !merged.isEmpty else {
            throw CaptureTranslationError.noTextDetected
        }
        if merged.count > 12 {
            merged = collapseToMaxBuckets(merged, limit: 12)
        }

        let sourceJoined = merged.map(\.text).joined(separator: "\n")
        do {
            let translatedBlocks = try await translateBlocks(merged, config: config, isCancelled: isCancelled)
            let translatedJoined = translatedBlocks.map(\.translatedText).joined(separator: "\n")
            let overlay = await Task.detached(priority: .userInitiated) {
                CaptureTranslationRenderer.renderOverlay(baseImage: image, blocks: translatedBlocks)
            }.value
            return Output(
                sourceText: sourceJoined,
                translatedText: translatedJoined,
                blocks: translatedBlocks,
                overlayImage: overlay
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CaptureTranslationError.translationFailed(
                sourceText: sourceJoined,
                detail: error.localizedDescription
            )
        }
    }

    private static func collapseToMaxBuckets(_ items: [TextBlockRect], limit: Int) -> [TextBlockRect] {
        guard items.count > limit, limit > 0 else { return items }
        var result: [TextBlockRect] = []
        let chunkSize = Int(ceil(Double(items.count) / Double(limit)))
        var idx = 0
        while idx < items.count {
            let end = min(items.count, idx + chunkSize)
            let slice = items[idx..<end]
            let text = slice.map(\.text).joined(separator: "\n")
            let rect = slice.dropFirst().reduce(slice.first!.normalizedRect) { $0.union($1.normalizedRect) }
            result.append(TextBlockRect(text: text, normalizedRect: rect))
            idx = end
        }
        return result
    }

    private static func translateBlocks(
        _ blocks: [TextBlockRect],
        config: TranslationConfig,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> [TranslatedTextBlock] {
        // 以整体原文判定一次目标语种，避免短英文块和长块方向不一致
        let combined = blocks.map(\.text).joined(separator: "\n")
        let target = TranslationLanguage.resolveTarget(
            for: combined,
            preferred: config.defaultTargetLanguage,
            secondary: config.secondaryTargetLanguage
        )
        var results = Array<TranslatedTextBlock?>(repeating: nil, count: blocks.count)
        let maxConcurrency = config.provider.maxConcurrentBlocks
        var nextIndex = 0

        try await withThrowingTaskGroup(of: (Int, TranslatedTextBlock).self) { group in
            func enqueueNext() {
                guard nextIndex < blocks.count, !isCancelled() else { return }
                let idx = nextIndex
                let block = blocks[idx]
                nextIndex += 1
                group.addTask {
                    let res = try await TranslationService.shared.translate(
                        text: block.text,
                        source: .auto,
                        target: target,
                        config: config
                    )
                    return (idx, TranslatedTextBlock(
                        sourceText: block.text,
                        translatedText: res.translatedText,
                        normalizedRect: block.normalizedRect
                    ))
                }
            }

            for _ in 0..<min(maxConcurrency, blocks.count) {
                enqueueNext()
            }
            while let (idx, translated) = try await group.next() {
                if isCancelled() || Task.isCancelled {
                    group.cancelAll()
                    throw CancellationError()
                }
                results[idx] = translated
                enqueueNext()
            }
        }

        return results.compactMap { $0 }
    }
}
