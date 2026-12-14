// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation

enum CaptureBeautifierPreset: String, CaseIterable, Identifiable {
    case macOS
    case sunset
    case ocean
    case graphite
    case paper
    case adaptive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .macOS: L("macOS 渐变")
        case .sunset: L("日落暖调")
        case .ocean: L("深海蓝绿")
        case .graphite: L("深邃石墨")
        case .paper: L("浅灰纸感")
        case .adaptive: L("自适应取色")
        }
    }

    var gradientSRGB: [(CGFloat, CGFloat, CGFloat)] {
        switch self {
        case .macOS:
            [(0.31, 0.49, 0.98), (0.58, 0.36, 0.92), (0.88, 0.38, 0.66)]
        case .sunset:
            [(1.00, 0.56, 0.32), (0.95, 0.34, 0.42), (0.76, 0.22, 0.52)]
        case .ocean:
            [(0.07, 0.64, 0.78), (0.10, 0.46, 0.75), (0.14, 0.24, 0.60)]
        case .graphite:
            [(0.22, 0.23, 0.27), (0.14, 0.15, 0.18), (0.08, 0.09, 0.11)]
        case .paper:
            [(0.96, 0.95, 0.93), (0.92, 0.91, 0.89), (0.88, 0.87, 0.85)]
        case .adaptive:
            [(0.28, 0.44, 0.78), (0.44, 0.38, 0.70)]
        }
    }
}

enum CaptureBeautifierAspect: String, CaseIterable, Identifiable {
    case auto
    case ratio16x9
    case ratio4x3
    case square

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: L("自适应")
        case .ratio16x9: "16:9"
        case .ratio4x3: "4:3"
        case .square: L("正方形 1:1")
        }
    }

    var ratio: CGFloat? {
        switch self {
        case .auto: nil
        case .ratio16x9: 16.0 / 9.0
        case .ratio4x3: 4.0 / 3.0
        case .square: 1.0
        }
    }
}

enum CaptureBeautifier {
    static let maxDimension: CGFloat = 6000

    static func render(
        _ image: CGImage,
        preset: CaptureBeautifierPreset,
        aspect: CaptureBeautifierAspect = .auto,
        paddingRatio: CGFloat = 0.08,
        cornerRadius: CGFloat = 14
    ) -> CGImage? {
        guard image.width > 0, image.height > 0 else { return nil }
        let clampedPad = max(0, min(0.4, paddingRatio))
        let srcW = CGFloat(image.width)
        let srcH = CGFloat(image.height)
        let pad = clampedPad > 0 ? max(4, (max(srcW, srcH) * clampedPad).rounded()) : 0

        let minOutW = srcW + 2 * pad
        let minOutH = srcH + 2 * pad
        var outW = minOutW
        var outH = minOutH
        if let targetRatio = aspect.ratio, targetRatio > 0 {
            if minOutW / minOutH < targetRatio {
                outH = minOutH
                outW = (outH * targetRatio).rounded()
            } else {
                outW = minOutW
                outH = (outW / targetRatio).rounded()
            }
        }

        let longest = max(outW, outH)
        let scaleFactor: CGFloat = longest > maxDimension ? (maxDimension / longest) : 1.0
        outW = max(1, (outW * scaleFactor).rounded())
        outH = max(1, (outH * scaleFactor).rounded())
        let drawW = max(1, (srcW * scaleFactor).rounded())
        let drawH = max(1, (srcH * scaleFactor).rounded())

        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let fallbackSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? srgb
        let colorSpace = image.colorSpace.flatMap { space -> CGColorSpace? in
            guard space.model == .rgb, space.supportsOutput, !CGColorSpaceUsesExtendedRange(space) else { return nil }
            return space
        } ?? fallbackSpace
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let widthInt = Int(outW)
        let heightInt = Int(outH)
        guard let context = CGContext(
            data: nil, width: widthInt, height: heightInt,
            bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo
        ) ?? CGContext(
            data: nil, width: widthInt, height: heightInt,
            bitsPerComponent: 8, bytesPerRow: 0, space: fallbackSpace, bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        let canvasRect = CGRect(x: 0, y: 0, width: outW, height: outH)
        let gradientColors = resolvedColors(for: preset, image: image, targetSpace: srgb)
        let locations: [CGFloat] = gradientColors.count == 3 ? [0.0, 0.5, 1.0] : [0.0, 1.0]
        if let gradient = CGGradient(colorsSpace: srgb, colors: gradientColors as CFArray, locations: locations) {
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: outH),
                end: CGPoint(x: outW, y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        } else {
            context.setFillColor(gradientColors.first ?? CGColor(srgbRed: 0.25, green: 0.35, blue: 0.75, alpha: 1))
            context.fill(canvasRect)
        }

        let imageRect = CGRect(
            x: ((outW - drawW) / 2).rounded(),
            y: ((outH - drawH) / 2).rounded(),
            width: drawW,
            height: drawH
        )
        let effectiveRadius = max(0, min(cornerRadius * scaleFactor, min(drawW, drawH) * 0.25))
        let roundedPath = CGPath(roundedRect: imageRect, cornerWidth: effectiveRadius, cornerHeight: effectiveRadius, transform: nil)

        // 只在圆角区域外投影，避免透明底或异形截图内部透出黑底。
        let shadowScale = max(0.5, min(2.5, min(outW, outH) / 800))
        let layers: [(offsetY: CGFloat, blur: CGFloat, alpha: CGFloat)] = [
            (-18 * shadowScale, 42 * shadowScale, 0.26),
            (-5 * shadowScale, 14 * shadowScale, 0.14),
        ]
        for layer in layers {
            context.saveGState()
            context.addRect(canvasRect.insetBy(dx: -layer.blur * 2, dy: -layer.blur * 2))
            context.addPath(roundedPath)
            context.clip(using: .evenOdd)
            context.setShadow(
                offset: CGSize(width: 0, height: layer.offsetY),
                blur: layer.blur,
                color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: layer.alpha)
            )
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            context.addPath(roundedPath)
            context.fillPath()
            context.restoreGState()
        }

        context.saveGState()
        context.addPath(roundedPath)
        context.clip()
        context.interpolationQuality = .high
        context.draw(image, in: imageRect)
        context.restoreGState()

        context.saveGState()
        context.addPath(roundedPath)
        context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.18))
        context.setLineWidth(max(1, scaleFactor))
        context.strokePath()
        context.restoreGState()

        return context.makeImage()
    }

    private static func resolvedColors(for preset: CaptureBeautifierPreset, image: CGImage, targetSpace: CGColorSpace) -> [CGColor] {
        if preset == .adaptive, let sampled = adaptiveColors(from: image) {
            return sampled.map { CGColor(colorSpace: targetSpace, components: [$0.0, $0.1, $0.2, 1])! }
        }
        return preset.gradientSRGB.map { CGColor(colorSpace: targetSpace, components: [$0.0, $0.1, $0.2, 1])! }
    }

    private static func adaptiveColors(from image: CGImage) -> [(CGFloat, CGFloat, CGFloat)]? {
        let side = 16
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let format = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil, width: side, height: side,
            bitsPerComponent: 8, bytesPerRow: side * 4, space: srgb, bitmapInfo: format
        ), let data = ctx.data else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))

        let bytes = data.assumingMemoryBound(to: UInt8.self)
        func averageColor(_ coords: [(Int, Int)]) -> (CGFloat, CGFloat, CGFloat) {
            var r: CGFloat = 0
            var g: CGFloat = 0
            var b: CGFloat = 0
            for (x, y) in coords {
                let idx = (y * side + x) * 4
                r += CGFloat(bytes[idx]) / 255
                g += CGFloat(bytes[idx + 1]) / 255
                b += CGFloat(bytes[idx + 2]) / 255
            }
            let count = max(1, CGFloat(coords.count))
            return (r / count, g / count, b / count)
        }

        var topLeft: [(Int, Int)] = []
        var bottomRight: [(Int, Int)] = []
        for i in 0..<side {
            if i < side / 2 {
                topLeft.append((i, 0))
                topLeft.append((0, i))
            } else {
                bottomRight.append((i, side - 1))
                bottomRight.append((side - 1, i))
            }
        }
        let c1 = enhanceAdaptiveStop(averageColor(topLeft), shift: -0.06)
        let c2 = enhanceAdaptiveStop(averageColor(bottomRight), shift: 0.08)
        return [c1, c2]
    }

    /// 适度拉开背景明度与饱和度，避免自适应纯白/纯黑画面和内容融在一起。
    private static func enhanceAdaptiveStop(_ rgb: (CGFloat, CGFloat, CGFloat), shift: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        let luminance = 0.2126 * rgb.0 + 0.7152 * rgb.1 + 0.0722 * rgb.2
        let boost: CGFloat = luminance > 0.85 ? -0.14 : (luminance < 0.12 ? 0.14 : shift)
        let avg = (rgb.0 + rgb.1 + rgb.2) / 3
        func adjust(_ channel: CGFloat) -> CGFloat {
            let saturated = avg + (channel - avg) * 1.25
            return min(0.94, max(0.08, saturated + boost))
        }
        return (adjust(rgb.0), adjust(rgb.1), adjust(rgb.2))
    }
}
