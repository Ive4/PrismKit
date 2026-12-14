// SPDX-License-Identifier: MIT

import AppKit

/// 菜单栏里的 PrismKit 标志，保留折光 P 的三角形留白和斜切笔画。
/// 做成模板图，系统会按菜单栏的深浅自动着色。
enum BrandMark {
    private static let normalMenuBarCGImage = makeMenuBarCGImage(needsAttention: false)
    private static let attentionMenuBarCGImage = makeMenuBarCGImage(needsAttention: true)
    private static let normalMenuBarImage = makeMenuBarImage(cgImage: normalMenuBarCGImage, needsAttention: false)
    private static let attentionMenuBarImage = makeMenuBarImage(cgImage: attentionMenuBarCGImage, needsAttention: true)

    /// 18×18 点，使用 36×36 像素的 Retina 模板图。
    static func menuBarImage(needsAttention: Bool) -> NSImage {
        needsAttention ? attentionMenuBarImage : normalMenuBarImage
    }

    static func menuBarCGImage(needsAttention: Bool) -> CGImage? {
        needsAttention ? attentionMenuBarCGImage : normalMenuBarCGImage
    }

    private static func drawMenuBar(needsAttention: Bool) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(NSColor.black.cgColor)

        if needsAttention {
            // 授权提示圆点与 P 之间留出 1.5 点间隔。
            let dot = CGRect(x: 12, y: 12, width: 6, height: 6)
            context.fillEllipse(in: dot)
            context.addRect(CGRect(x: 0, y: 0, width: 18, height: 18))
            context.addEllipse(in: dot.insetBy(dx: -1.5, dy: -1.5))
            context.clip(using: .evenOdd)
        }

        // 使用向下的 y 轴。竖笔画两边对齐整点，保留色带斜切的末端。
        context.move(to: CGPoint(x: 3, y: 16.1))
        context.addLine(to: CGPoint(x: 3, y: 5))
        context.addCurve(to: CGPoint(x: 6.7, y: 1.5),
                         control1: CGPoint(x: 3, y: 2.85), control2: CGPoint(x: 4.5, y: 1.5))
        context.addArc(center: CGPoint(x: 10.3, y: 6.7), radius: 5.2,
                       startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
        context.addLine(to: CGPoint(x: 7, y: 11.9))
        context.addLine(to: CGPoint(x: 7, y: 14))
        context.addQuadCurve(to: CGPoint(x: 6.6, y: 14.65), control: CGPoint(x: 7, y: 14.4))
        context.addLine(to: CGPoint(x: 3.6, y: 16.45))
        context.addQuadCurve(to: CGPoint(x: 3, y: 16.1), control: CGPoint(x: 3, y: 16.81))
        context.closePath()

        // 三角形留空，让系统菜单栏的背景透出来。
        context.move(to: CGPoint(x: 7, y: 4.02))
        context.addLine(to: CGPoint(x: 7, y: 9.96))
        context.addLine(to: CGPoint(x: 12.2, y: 7))
        context.closePath()
        context.fillPath(using: .evenOdd)
    }

    private static func makeMenuBarCGImage(needsAttention: Bool) -> CGImage? {
        let scale: CGFloat = 2
        let pixelWidth = Int(18 * scale)
        let pixelHeight = Int(18 * scale)
        guard let cg = CGContext(
            data: nil, width: pixelWidth, height: pixelHeight,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        cg.translateBy(x: 0, y: CGFloat(pixelHeight))
        cg.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        drawMenuBar(needsAttention: needsAttention)
        NSGraphicsContext.restoreGraphicsState()
        return cg.makeImage()
    }

    private static func makeMenuBarImage(cgImage: CGImage?, needsAttention: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image: NSImage
        if let cgImage {
            image = NSImage(cgImage: cgImage, size: size)
        } else {
            image = NSImage(size: size, flipped: true) { _ in
                drawMenuBar(needsAttention: needsAttention)
                return true
            }
        }
        image.isTemplate = true
        image.accessibilityDescription = L("PrismKit")
        return image
    }
}
