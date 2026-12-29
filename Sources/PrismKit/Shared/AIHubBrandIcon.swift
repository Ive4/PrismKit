// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

/// 「棱心聚光」品牌图标加载与 Retina 栅格化缓存。
@MainActor
enum AIHubBrandIcon {
    enum Variant: String {
        case color
        case mono
        case menuTemplate
    }

    private static var cache: [String: NSImage] = [:]

    private static func resourceNames(for variant: Variant, pointSize: CGFloat) -> [String] {
        switch variant {
        case .color:
            if pointSize <= 16 {
                return ["AIHubIcon-16", "AIHubIcon-24", "AIHubIcon-32", "AIHubIcon-48", "AIHubIcon"]
            } else if pointSize <= 24 {
                return ["AIHubIcon-24", "AIHubIcon-32", "AIHubIcon-48", "AIHubIcon"]
            } else if pointSize <= 32 {
                return ["AIHubIcon-32", "AIHubIcon-48", "AIHubIcon"]
            } else if pointSize <= 48 {
                return ["AIHubIcon-48", "AIHubIcon"]
            }
            return ["AIHubIcon", "AIHubIcon-48"]
        case .mono:
            return ["AIHubIcon-Mono"]
        case .menuTemplate:
            return ["AIHubIcon-Template"]
        }
    }

    private static let devResourcesDir: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Shared
        .deletingLastPathComponent() // PrismKit
        .deletingLastPathComponent() // Sources
        .deletingLastPathComponent() // repo root
        .appendingPathComponent("Resources", isDirectory: true)

    static func appKitImage(_ variant: Variant, pointSize: CGFloat) -> NSImage? {
        let key = "\(variant.rawValue)-\(Int((pointSize * 10).rounded()))"
        if let cached = cache[key] { return cached }

        var sourceURL: URL?
        for name in resourceNames(for: variant, pointSize: pointSize) {
            if let url = Bundle.main.url(forResource: name, withExtension: "svg") {
                sourceURL = url
                break
            }
            let devURL = devResourcesDir.appendingPathComponent("\(name).svg")
            if FileManager.default.fileExists(atPath: devURL.path) {
                sourceURL = devURL
                break
            }
        }
        guard let url = sourceURL, let src = NSImage(contentsOf: url) else {
            return nil
        }

        let px = max(1, Int(ceil(pointSize * 3)))
        guard let bmp = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        bmp.size = NSSize(width: pointSize, height: pointSize)

        NSGraphicsContext.saveGraphicsState()
        let ctx = NSGraphicsContext(bitmapImageRep: bmp)
        ctx?.imageInterpolation = .high
        NSGraphicsContext.current = ctx
        src.draw(
            in: NSRect(x: 0, y: 0, width: pointSize, height: pointSize),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()

        let out = NSImage(size: NSSize(width: pointSize, height: pointSize))
        out.addRepresentation(bmp)
        out.isTemplate = (variant != .color)
        cache[key] = out
        return out
    }

    static func menuBarImage(pointSize: CGFloat = 17) -> NSImage {
        if let img = appKitImage(.menuTemplate, pointSize: pointSize) {
            return img
        }
        return NSImage(systemSymbolName: "hexagon", accessibilityDescription: nil) ?? NSImage()
    }
}

/// SwiftUI 无状态图标视图；单测环境无 bundle 资源时回退到 SF Symbol。
struct AIHubBrandIconView: View {
    let variant: AIHubBrandIcon.Variant
    let size: CGFloat
    var fallbackSymbol: String = "hexagon"

    var body: some View {
        if let img = AIHubBrandIcon.appKitImage(variant, pointSize: size) {
            if variant == .color {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
            } else {
                Image(nsImage: img)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
            }
        } else {
            Image(systemName: fallbackSymbol)
                .font(.system(size: size * 0.72, weight: .medium))
                .frame(width: size, height: size)
        }
    }
}
